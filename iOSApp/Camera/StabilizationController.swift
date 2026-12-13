#if os(iOS)
import Foundation
import AVFoundation
import CaloCore

public enum StabilizationController {
    public struct DeviceCapabilities: Sendable {
        public let supportsProRAW: Bool
        public let supportsBayerRAW: Bool
        public let proRAWPixelFormat: OSType?
        public let bayerRAWPixelFormat: OSType?
        public let standard12MPDimensions: CMVideoDimensions?
        public let full48MPDimensions: CMVideoDimensions?
        public let supportsHardware2xNative: Bool

        public var supports48MPSensor: Bool {
            full48MPDimensions != nil
        }
    }

    public static func inspectCapabilities(
        photoOutput: AVCapturePhotoOutput,
        device: AVCaptureDevice? = nil
    ) -> DeviceCapabilities {
        let bayer = photoOutput.availableRawPhotoPixelFormatTypes.first {
            AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
        }
        let proRaw: OSType? = photoOutput.isAppleProRAWEnabled
            ? photoOutput.availableRawPhotoPixelFormatTypes.first {
                AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
            }
            : nil

        let supportedDims = device?.activeFormat.supportedMaxPhotoDimensions ?? []
        let fourByThree = supportedDims
            .filter { dim in
                dim.width > 0 && dim.height > 0
                    && abs(Double(dim.width) / Double(dim.height) - 4.0 / 3.0) < 0.06
            }
            .sorted {
                Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height)
            }

        let standard12MP = fourByThree.last { Int64($0.width) * Int64($0.height) <= 16_000_000 }
            ?? fourByThree.first
            ?? supportedDims.first

        let full48MP = fourByThree.last { Int64($0.width) * Int64($0.height) >= 40_000_000 }

        let nativeZooms = device?.activeFormat.secondaryNativeResolutionZoomFactors ?? []
        let supportsHardware2x = nativeZooms.contains { abs($0 - 2.0) < 0.05 }

        return DeviceCapabilities(
            supportsProRAW: photoOutput.isAppleProRAWSupported && proRaw != nil,
            supportsBayerRAW: bayer != nil,
            proRAWPixelFormat: proRaw,
            bayerRAWPixelFormat: bayer,
            standard12MPDimensions: standard12MP,
            full48MPDimensions: full48MP,
            supportsHardware2xNative: supportsHardware2x
        )
    }

    @discardableResult
    public static func applyViewfinderStabilization(
        config: CapturePipelineConfig,
        to videoOutput: AVCaptureVideoDataOutput,
        photoOutput: AVCapturePhotoOutput,
        device: AVCaptureDevice?,
        lastOISStatus: String,
        activeZoomStrategy: String? = nil,
        lastCapturedDimensions: String = "--",
        supportsMetalFX: Bool = false,
        locationStatus: String? = nil,
        lastCapturedHDR: String = "--"
    ) -> CaptureRuntimeTelemetry {
        var activeVFDesc = L10n.tr("stab.vf_off")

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
                activeVFDesc = L10n.tr("stab.unsupported_format")
            }
        }

        let caps = inspectCapabilities(photoOutput: photoOutput, device: device)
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
            ? L10n.fmt("stab.max_mp_fmt", Double(Int64(dims.width) * Int64(dims.height)) / 1_000_000.0, dims.width, dims.height)
            : "--"

        return CaptureRuntimeTelemetry(
            supportsProRAW: caps.supportsProRAW,
            supportsBayerRAW: caps.supportsBayerRAW,
            supports48MPSensor: caps.supports48MPSensor,
            supportsHardware2xNative: caps.supportsHardware2xNative,
            supportsMetalFXSuperRes: supportsMetalFX,
            activeColorSpaceDescription: colorDesc,
            activePhotoResolutionDescription: resDesc,
            activeZoomStrategyDescription: activeZoomStrategy ?? CaptureRuntimeTelemetry().activeZoomStrategyDescription,
            lastCapturedDimensionsDescription: lastCapturedDimensions,
            lastPhotoOISStatusDescription: lastOISStatus,
            activeViewfinderStabilizationDescription: activeVFDesc,
            locationStatusDescription: locationStatus ?? L10n.tr("loc.locating"),
            activeHDRDescription: config.hdrMode.displayTitle,
            lastCapturedHDRDescription: lastCapturedHDR
        )
    }

    public struct ResolvedCaptureRequest {
        public let settings: AVCapturePhotoSettings
        public let expectsRAW: Bool
        public let expectsProRAW: Bool
        public let effectiveQualityMode: PhotoQualityMode
    }

    public static func requestedQualityMode(
        for config: CapturePipelineConfig,
        recipe: FilmRecipe?
    ) -> PhotoQualityMode {
        if config.formatMode == .bayerRAW {
            return .speed
        }
        if let recipe, recipe.pipeline.isAppleNative {
            return .quality
        }
        return config.qualityMode
    }

    public static func makePhotoCaptureSettings(
        config: CapturePipelineConfig,
        photoOutput: AVCapturePhotoOutput,
        device: AVCaptureDevice? = nil,
        flashMode: AVCaptureDevice.FlashMode,
        zoomPlan: ZoomSuperSamplingPlan? = nil,
        recipe: FilmRecipe? = nil
    ) -> ResolvedCaptureRequest {
        let processedFormat: [String: Any] = photoOutput.availablePhotoCodecTypes.contains(.hevc)
            ? [AVVideoCodecKey: AVVideoCodecType.hevc]
            : [AVVideoCodecKey: AVVideoCodecType.jpeg]

        let caps = inspectCapabilities(photoOutput: photoOutput, device: device)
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

        case .heif, .jpeg:
            settings = AVCapturePhotoSettings(format: processedFormat)
            expectsRAW = false
            expectsProRAW = false
        }

        let outputMax = photoOutput.maxPhotoDimensions
        if outputMax.width > 0 && outputMax.height > 0 {
            let desiredDim: CMVideoDimensions? = {
                if expectsRAW && !expectsProRAW {
                    return caps.standard12MPDimensions
                }
                if zoomPlan?.captureTier == .full48MP, let dim48 = caps.full48MPDimensions {
                    return dim48
                }
                return caps.standard12MPDimensions ?? outputMax
            }()

            if let candidate = desiredDim,
               candidate.width > 0, candidate.height > 0,
               candidate.width <= outputMax.width,
               candidate.height <= outputMax.height {
                settings.maxPhotoDimensions = candidate
            } else if !expectsRAW || expectsProRAW {
                settings.maxPhotoDimensions = outputMax
            }
        }

        if !expectsRAW || expectsProRAW {
            var desired: AVCapturePhotoOutput.QualityPrioritization
            switch config.qualityMode {
            case .speed: desired = .speed
            case .balanced: desired = .balanced
            case .quality: desired = .quality
            }
            if let recipe, recipe.pipeline.isAppleNative {
                desired = .quality
            }
            if (zoomPlan?.captureTier == .full48MP || config.hdrMode.isEnabled) && desired == .speed {
                desired = .balanced
            }
            settings.photoQualityPrioritization = clampPrioritization(
                desired,
                maxAllowed: photoOutput.maxPhotoQualityPrioritization
            )
        } else {
            settings.photoQualityPrioritization = .speed
        }

        let effectiveQualityMode: PhotoQualityMode = {
            switch settings.photoQualityPrioritization {
            case .speed: return .speed
            case .balanced: return .balanced
            case .quality: return .quality
            @unknown default: return config.qualityMode
            }
        }()

        if photoOutput.supportedFlashModes.contains(flashMode) {
            settings.flashMode = flashMode
        }

        return ResolvedCaptureRequest(
            settings: settings,
            expectsRAW: expectsRAW,
            expectsProRAW: expectsProRAW,
            effectiveQualityMode: effectiveQualityMode
        )
    }

    public static func describeLensStabilizationStatus(_ status: AVCaptureDevice.LensStabilizationStatus) -> String {
        switch status {
        case .active:
            return L10n.tr("stab.ois_active")
        case .off:
            return L10n.tr("stab.ois_off")
        case .outOfRange:
            return L10n.tr("stab.ois_out_of_range")
        case .unavailable:
            return L10n.tr("stab.ois_unavailable")
        case .unsupported:
            return L10n.tr("stab.ois_auto")
        @unknown default:
            return L10n.tr("stab.ois_auto")
        }
    }

    public static func describeVideoStabilizationMode(_ mode: AVCaptureVideoStabilizationMode) -> String {
        switch mode {
        case .off: return L10n.tr("stab.vf_off")
        case .standard: return L10n.tr("stab.vf_standard")
        case .cinematic: return L10n.tr("stab.vf_cinematic")
        case .cinematicExtended: return L10n.tr("stab.vf_cinematic_ext")
        case .previewOptimized: return L10n.tr("stab.vf_preview")
        case .auto: return L10n.tr("stab.vf_auto")
        @unknown default: return L10n.tr("stab.vf_on")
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
