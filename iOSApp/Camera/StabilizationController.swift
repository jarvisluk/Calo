#if os(iOS)
import Foundation
import AVFoundation
import GRFilmCore

/// 遵循 Apple AVFoundation 标准行为的拍照设置与防抖控制器：
/// - 静态拍照始终走标准 `AVCapturePhotoSettings`（由系统硬件光学防抖 OIS 自动保障，绝不滥用 Bracket 破坏现代 ISP 与画质）
/// - 严格区分 `HEIF` / `Apple ProRAW` / `Bayer RAW`，绝不因切换其他开关在格式间暗中横跳
/// - 如实将 `photoQualityPrioritization` 映射为计算摄影质量档位，将 `preferredVideoStabilizationMode` 限定为取景器视频流防抖
public enum StabilizationController {

    public struct DeviceCapabilities: Sendable {
        public let supportsProRAW: Bool
        public let supportsBayerRAW: Bool
        public let proRAWPixelFormat: OSType?
        public let bayerRAWPixelFormat: OSType?
    }

    public static func inspectCapabilities(photoOutput: AVCapturePhotoOutput) -> DeviceCapabilities {
        let bayer = photoOutput.availableRawPhotoPixelFormatTypes.first {
            AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
        }
        let proRaw: OSType? = photoOutput.isAppleProRAWEnabled
            ? photoOutput.availableRawPhotoPixelFormatTypes.first {
                AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
            }
            : nil
        return DeviceCapabilities(
            supportsProRAW: photoOutput.isAppleProRAWSupported && proRaw != nil,
            supportsBayerRAW: bayer != nil,
            proRAWPixelFormat: proRaw,
            bayerRAWPixelFormat: bayer
        )
    }

    @discardableResult
    public static func applyViewfinderStabilization(
        config: CapturePipelineConfig,
        to videoOutput: AVCaptureVideoDataOutput,
        photoOutput: AVCapturePhotoOutput,
        device: AVCaptureDevice?,
        lastOISStatus: String
    ) -> CaptureRuntimeTelemetry {
        var activeVFDesc = "关闭（1:1 取景）"

        if let connection = videoOutput.connection(with: .video) {
            if connection.isVideoStabilizationSupported {
                switch config.viewfinderStabilization {
                case .off:
                    connection.preferredVideoStabilizationMode = .off
                case .standard:
                    connection.preferredVideoStabilizationMode = .standard
                }
                activeVFDesc = describeVideoStabilizationMode(connection.activeVideoStabilizationMode)
            } else {
                activeVFDesc = "当前格式不支持"
            }
        }

        let caps = inspectCapabilities(photoOutput: photoOutput)
        let colorDesc: String = {
            guard let space = device?.activeColorSpace else { return "Display P3" }
            switch space {
            case .P3_D65: return "Display P3"
            case .sRGB: return "sRGB"
            case .HLG_BT2020: return "HLG BT.2020"
            @unknown default: return "Wide Color"
            }
        }()

        let dims = photoOutput.maxPhotoDimensions
        let resDesc = (dims.width > 0 && dims.height > 0)
            ? String(format: "%.0f MP (%dx%d)", Double(dims.width * dims.height) / 1_000_000.0, dims.width, dims.height)
            : "--"

        return CaptureRuntimeTelemetry(
            supportsProRAW: caps.supportsProRAW,
            supportsBayerRAW: caps.supportsBayerRAW,
            activeColorSpaceDescription: colorDesc,
            activePhotoResolutionDescription: resDesc,
            lastPhotoOISStatusDescription: lastOISStatus,
            activeViewfinderStabilizationDescription: activeVFDesc
        )
    }

    public struct ResolvedCaptureRequest {
        public let settings: AVCapturePhotoSettings
        public let expectsRAW: Bool
        public let expectsProRAW: Bool
    }

    public static func makePhotoCaptureSettings(
        config: CapturePipelineConfig,
        photoOutput: AVCapturePhotoOutput,
        flashMode: AVCaptureDevice.FlashMode
    ) -> ResolvedCaptureRequest {
        let processedFormat: [String: Any] = photoOutput.availablePhotoCodecTypes.contains(.hevc)
            ? [AVVideoCodecKey: AVVideoCodecType.hevc]
            : [AVVideoCodecKey: AVVideoCodecType.jpeg]

        let caps = inspectCapabilities(photoOutput: photoOutput)
        let settings: AVCapturePhotoSettings
        let expectsRAW: Bool
        let expectsProRAW: Bool

        switch config.formatMode {
        case .proRAW:
            if let proRawFormat = caps.proRAWPixelFormat {
                settings = AVCapturePhotoSettings(rawPixelFormatType: proRawFormat, processedFormat: processedFormat)
                expectsRAW = true
                expectsProRAW = true
            } else {
                settings = AVCapturePhotoSettings(format: processedFormat)
                expectsRAW = false
                expectsProRAW = false
            }

        case .bayerRAW:
            if let bayerFormat = caps.bayerRAWPixelFormat {
                settings = AVCapturePhotoSettings(rawPixelFormatType: bayerFormat, processedFormat: processedFormat)
                expectsRAW = true
                expectsProRAW = false
            } else {
                settings = AVCapturePhotoSettings(format: processedFormat)
                expectsRAW = false
                expectsProRAW = false
            }

        case .heif:
            settings = AVCapturePhotoSettings(format: processedFormat)
            expectsRAW = false
            expectsProRAW = false
        }

        // iOS 16+ 标准高分辨率配置：与 photoOutput.maxPhotoDimensions 对齐
        if photoOutput.maxPhotoDimensions.width > 0 && photoOutput.maxPhotoDimensions.height > 0 {
            if expectsRAW && !expectsProRAW {
                // 纯 Bayer RAW 使用主传感器原生 12MP RAW 维度，避免超出 RAW 支持的最大尺寸触发异常
                let maxSupported = photoOutput.maxPhotoDimensions
                if maxSupported.width <= 4032 && maxSupported.height <= 4032 {
                    settings.maxPhotoDimensions = maxSupported
                }
            } else {
                settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
            }
        }

        // 严格遵循 AVFoundation 约束：纯 Bayer RAW 仅支持 .speed；HEIF 与 ProRAW 支持全部优先级
        if !expectsRAW || expectsProRAW {
            let desired: AVCapturePhotoOutput.QualityPrioritization
            switch config.qualityMode {
            case .speed: desired = .speed
            case .balanced: desired = .balanced
            case .quality: desired = .quality
            }
            settings.photoQualityPrioritization = clampPrioritization(
                desired,
                maxAllowed: photoOutput.maxPhotoQualityPrioritization
            )
        } else {
            settings.photoQualityPrioritization = .speed
        }

        if photoOutput.supportedFlashModes.contains(flashMode) {
            settings.flashMode = flashMode
        }

        return ResolvedCaptureRequest(
            settings: settings,
            expectsRAW: expectsRAW,
            expectsProRAW: expectsProRAW
        )
    }

    public static func describeLensStabilizationStatus(_ status: AVCaptureDevice.LensStabilizationStatus) -> String {
        switch status {
        case .active:
            return "硬件 OIS 已生效"
        case .off:
            return "硬件 OIS 关闭"
        case .outOfRange:
            return "超出防抖行程"
        case .unavailable:
            return "暂不可用"
        case .unsupported:
            return "硬件自动托管"
        @unknown default:
            return "硬件自动托管"
        }
    }

    public static func describeVideoStabilizationMode(_ mode: AVCaptureVideoStabilizationMode) -> String {
        switch mode {
        case .off: return "关闭（1:1 取景）"
        case .standard: return "标准防抖"
        case .cinematic: return "影院级"
        case .cinematicExtended: return "影院级扩展"
        case .previewOptimized: return "取景优化"
        case .auto: return "自动"
        @unknown default: return "开启"
        }
    }

    private static func clampPrioritization(
        _ desired: AVCapturePhotoOutput.QualityPrioritization,
        maxAllowed: AVCapturePhotoOutput.QualityPrioritization
    ) -> AVCapturePhotoOutput.QualityPrioritization {
        func rank(_ p: AVCapturePhotoOutput.QualityPrioritization) -> Int {
            switch p {
            case .speed: return 1
            case .balanced: return 2
            case .quality: return 3
            @unknown default: return 1
            }
        }
        return rank(desired) <= rank(maxAllowed) ? desired : maxAllowed
    }
}
#endif
