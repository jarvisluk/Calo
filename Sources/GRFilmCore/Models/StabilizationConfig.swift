import Foundation
import CoreGraphics

/// 静态拍照采集格式模式（严格区分 HEIF、Apple ProRAW 与纯 Bayer RAW，绝不暗中跨格式跳变）
public enum CaptureFormatMode: String, Codable, CaseIterable, Sendable {
    /// Display P3 广色域 HEIF（默认：充分利用 Apple 硬件光学防抖 + Smart HDR / Deep Fusion，所见即所得）
    case heif = "HEIF"
    /// Apple ProRAW 12-bit 线性 DNG（仅在支持 ProRAW 的机型可用，保留宽容度同时去过度锐化）
    case proRAW = "ProRAW"
    /// 纯传感器 Bayer RAW 12-bit DNG（最小化 ISP 介入，适合追求原始传感器质感）
    case bayerRAW = "RAW"

    public var shortBadge: String {
        switch self {
        case .heif: return "HEIF"
        case .proRAW: return "ProRAW"
        case .bayerRAW: return "RAW"
        }
    }

    public var displayTitle: String {
        switch self {
        case .heif: return CoreL10n.tr("format.heif")
        case .proRAW: return CoreL10n.tr("format.proraw")
        case .bayerRAW: return CoreL10n.tr("format.bayer_raw")
        }
    }
}

public enum RAWDevelopMode: String, Codable, CaseIterable, Sendable {
    case cleanFilmic = "CLEAN_FILMIC"
    case pureLinear = "PURE_LINEAR"

    public var displayTitle: String {
        switch self {
        case .cleanFilmic: return CoreL10n.tr("raw_develop.clean_filmic")
        case .pureLinear: return CoreL10n.tr("raw_develop.pure_linear")
        }
    }

    public var shortBadge: String {
        switch self {
        case .cleanFilmic: return "Filmic"
        case .pureLinear: return "Linear"
        }
    }

    public var asciiIdentifier: String {
        switch self {
        case .cleanFilmic: return "Clean-Filmic"
        case .pureLinear: return "Pure-Linear"
        }
    }
}

/// 静态抓拍计算摄影优先级（如实对应 AVFoundation `photoQualityPrioritization`）
public enum PhotoQualityMode: String, Codable, CaseIterable, Sendable {
    /// 单帧高速优先（延迟最低，最少多帧合成涂抹，适合抓拍）
    case speed = "SPEED"
    /// 速度与画质均衡（默认推荐）
    case balanced = "BALANCED"
    /// 最高画质多帧融合（暗光更纯净，快门后处理略慢）
    case quality = "QUALITY"

    public var displayTitle: String {
        switch self {
        case .speed: return CoreL10n.tr("quality.speed")
        case .balanced: return CoreL10n.tr("quality.balanced")
        case .quality: return CoreL10n.tr("quality.quality")
        }
    }

    public var shortBadge: String {
        switch self {
        case .speed: return "FAST"
        case .balanced: return "BAL"
        case .quality: return "HQ"
        }
    }
}

/// 取景器电子防抖档位（仅作用于实时视频预览流，默认关闭以保证取景视野与成片 1:1 零裁切一致）
public enum ViewfinderStabilizationMode: String, Codable, CaseIterable, Sendable {
    case off = "OFF"
    case standard = "STANDARD"

    public var displayTitle: String {
        switch self {
        case .off: return CoreL10n.tr("vf_stab.off")
        case .standard: return CoreL10n.tr("vf_stab.standard")
        }
    }
}

/// 变焦超分采样成片输出策略（主要控制 48MP 机型在 1.5× 时的最终输出分辨率）
public enum SuperSamplingOutputMode: String, Codable, CaseIterable, Sendable {
    /// 48MP 中心 1.5× 裁切（21.7MP）后在线性光空间下 Lanczos 超采样降采至标准 12MP（画质扎实、体积小、各焦段尺寸一致）
    case supersampled12MP = "SUPERSAMPLED_12MP"
    /// 48MP 中心 1.5× 裁切后直接保留 21.7MP（5376×4032）原生像素直出
    case highResCrop = "HIGH_RES_CROP"

    public var displayTitle: String {
        switch self {
        case .supersampled12MP: return CoreL10n.tr("supersample.12mp")
        case .highResCrop: return CoreL10n.tr("supersample.crop")
        }
    }

    public var shortBadge: String {
        displayTitle
    }
}

/// 照片 HDR（ISO 21496-1 / Apple 自适应增益图）拍摄与直出模式
public enum PhotoHDRMode: String, Codable, CaseIterable, Sendable {
    /// 关闭 HDR，输出标准动态范围 (SDR) Display P3 成片
    case off = "OFF"
    /// 标准 HDR：自然胶片高光肩部 + 自适应增益图（默认推荐，兼容 iOS 相册与 SDR 设备回退）
    case standard = "STANDARD"
    /// 鲜明 HDR：保留更宽广的 XDR 高光动态范围余量
    case vivid = "VIVID"

    public var isEnabled: Bool {
        self != .off
    }

    public var shortBadge: String {
        switch self {
        case .off: return "SDR"
        case .standard: return "HDR"
        case .vivid: return "HDR+"
        }
    }

    public var displayTitle: String {
        switch self {
        case .off: return CoreL10n.tr("hdr.off")
        case .standard: return CoreL10n.tr("hdr.standard")
        case .vivid: return CoreL10n.tr("hdr.vivid")
        }
    }

    /// 光学 HDR 重建允许的线性峰值余量上限
    public var maxHeadroom: Float {
        switch self {
        case .off: return 1.0
        case .standard: return 2.2
        case .vivid: return 3.5
        }
    }

    /// 传感器真实高光增益注入强度
    public var gainStrength: Float {
        switch self {
        case .off: return 0.0
        case .standard: return 0.85
        case .vivid: return 1.0
        }
    }

    /// 无原生增益图底片（如普通 SDR JPEG/HEIF）下的高光立体感扩展余量
    public var syntheticHeadroom: Float {
        switch self {
        case .off: return 1.0
        case .standard: return 1.65
        case .vivid: return 2.25
        }
    }

    /// CIRAWFilter 线性扩展动态范围系数
    public var rawEDRAmount: Float {
        switch self {
        case .off: return 0.0
        case .standard: return 1.0
        case .vivid: return 1.6
        }
    }
}

/// 传感器采集分辨率档位
public enum ZoomCaptureTier: String, Equatable, Sendable {
    case standard12MP
    case full48MP
}

/// 冲印阶段中心裁切与超分采样后处理策略
public enum ZoomPostProcessMode: Equatable, Sendable {
    /// 已由硬件变焦完成构图（1× 或硬件原生 2× 或关闭超采时的标准变焦）
    case none
    /// 仅做精确中心裁切，保留裁切后原生像素尺寸
    case cropOnly(factor: CGFloat)
    /// 48MP 中心裁切后在线性光下用 Lanczos 超采样降采至目标长边（如系统回退 12MP 则平滑超分回 12MP）
    case cropAndSupersample(factor: CGFloat, targetLongEdge: CGFloat, allowMetalFXFallback: Bool)
    /// 12MP 传感器底片中心裁切后用 MetalFX 或线性光 Lanczos 超分放大回原始尺寸
    case cropAndUpscale(factor: CGFloat, useMetalFX: Bool)

    public var cropFactor: CGFloat {
        switch self {
        case .none:
            return 1.0
        case .cropOnly(let factor),
             .cropAndSupersample(let factor, _, _),
             .cropAndUpscale(let factor, _):
            return factor
        }
    }
}

/// 变焦与超分采样决策计划（纯值类型、与 AVFoundation 解耦，供实时取景、静态拍照与单测共享单一事实来源）
public struct ZoomSuperSamplingPlan: Equatable, Sendable {
    /// 48MP 模式暗光回退 ISO 门限（超过时自动改走 12MP 四合一多帧融合以控制噪点）
    public static let lowLight48MPISOThreshold: Float = 2400.0
    /// 标准 12MP 4:3 长边像素
    public static let standard12MPLongEdge: CGFloat = 4032.0

    public let requestedZoomFactor: CGFloat
    public let hardwareZoomFactor: CGFloat
    public let softwareCropFactor: CGFloat
    public let captureTier: ZoomCaptureTier
    public let postProcess: ZoomPostProcessMode
    public let strategyDescription: String

    public init(
        requestedZoomFactor: CGFloat,
        hardwareZoomFactor: CGFloat,
        softwareCropFactor: CGFloat,
        captureTier: ZoomCaptureTier,
        postProcess: ZoomPostProcessMode,
        strategyDescription: String
    ) {
        self.requestedZoomFactor = requestedZoomFactor
        self.hardwareZoomFactor = hardwareZoomFactor
        self.softwareCropFactor = softwareCropFactor
        self.captureTier = captureTier
        self.postProcess = postProcess
        self.strategyDescription = strategyDescription
    }

    public static func formatZoomLabel(_ factor: CGFloat) -> String {
        let rounded = (factor * 10.0).rounded() / 10.0
        if abs(rounded - rounded.rounded()) < 0.01 {
            return String(format: "%.0f×", rounded)
        }
        return String(format: "%.1f×", rounded)
    }

    /// 将开启软件裁切取景时的归一化点击坐标 `(vx, vy) ∈ [0,1]²` 映射为后置竖屏传感器的 `devicePoint`
    public static func mapViewfinderPointToDevicePoint(
        _ normalizedViewPoint: CGPoint,
        softwareCropFactor: CGFloat
    ) -> CGPoint {
        let zoom = max(1.0, softwareCropFactor)
        let fullViewX = 0.5 + (normalizedViewPoint.x - 0.5) / zoom
        let fullViewY = 0.5 + (normalizedViewPoint.y - 0.5) / zoom
        return CGPoint(
            x: min(1.0, max(0.0, fullViewY)),
            y: min(1.0, max(0.0, 1.0 - fullViewX))
        )
    }

    public static func resolve(
        requestedZoomFactor: CGFloat,
        superSamplingEnabled: Bool,
        outputMode: SuperSamplingOutputMode,
        formatMode: CaptureFormatMode,
        qualityMode: PhotoQualityMode,
        supports48MP: Bool,
        supportsHardware2xNative: Bool,
        supportsMetalFX: Bool,
        currentISO: Float = 0
    ) -> ZoomSuperSamplingPlan {
        let zoom = max(1.0, requestedZoomFactor)
        let label = formatZoomLabel(zoom)

        // 1. 1× 广角原生：始终走标准 12MP 管线
        if zoom <= 1.02 {
            return ZoomSuperSamplingPlan(
                requestedZoomFactor: 1.0,
                hardwareZoomFactor: 1.0,
                softwareCropFactor: 1.0,
                captureTier: .standard12MP,
                postProcess: .none,
                strategyDescription: CoreL10n.tr("zoom.native_1x")
            )
        }

        // 2. 纯 Bayer RAW：AVFoundation 严格要求 videoZoomFactor == 1.0，必须走虚拟取景 + 冲印裁切防止崩溃
        if formatMode == .bayerRAW {
            if superSamplingEnabled {
                return ZoomSuperSamplingPlan(
                    requestedZoomFactor: zoom,
                    hardwareZoomFactor: 1.0,
                    softwareCropFactor: zoom,
                    captureTier: .standard12MP,
                    postProcess: .cropAndUpscale(factor: zoom, useMetalFX: supportsMetalFX),
                    strategyDescription: CoreL10n.fmt(
                        supportsMetalFX ? "zoom.bayer_metalfx" : "zoom.bayer_linear",
                        label
                    )
                )
            } else {
                return ZoomSuperSamplingPlan(
                    requestedZoomFactor: zoom,
                    hardwareZoomFactor: 1.0,
                    softwareCropFactor: zoom,
                    captureTier: .standard12MP,
                    postProcess: .cropOnly(factor: zoom),
                    strategyDescription: CoreL10n.fmt("zoom.bayer_crop", label)
                )
            }
        }

        // 3. 用户关闭超分采样开关：直接走硬件变焦 + 标准 12MP
        if !superSamplingEnabled {
            return ZoomSuperSamplingPlan(
                requestedZoomFactor: zoom,
                hardwareZoomFactor: zoom,
                softwareCropFactor: 1.0,
                captureTier: .standard12MP,
                postProcess: .none,
                strategyDescription: CoreL10n.fmt("zoom.standard", label)
            )
        }

        let canUse48MPNow = supports48MP
            && qualityMode != .speed
            && (currentISO <= 0 || currentISO <= lowLight48MPISOThreshold)

        // 4. 2× 及以上档位：优先命中硬件 Secondary Native 2× 传感器点对点 12MP 读出
        if zoom >= 1.95 {
            if supportsHardware2xNative && abs(zoom - 2.0) < 0.05 {
                return ZoomSuperSamplingPlan(
                    requestedZoomFactor: zoom,
                    hardwareZoomFactor: 2.0,
                    softwareCropFactor: 1.0,
                    captureTier: .standard12MP,
                    postProcess: .none,
                    strategyDescription: CoreL10n.tr("zoom.native_2x")
                )
            }

            if supports48MP {
                if canUse48MPNow {
                    return ZoomSuperSamplingPlan(
                        requestedZoomFactor: zoom,
                        hardwareZoomFactor: 1.0,
                        softwareCropFactor: zoom,
                        captureTier: .full48MP,
                        postProcess: .cropAndSupersample(
                            factor: zoom,
                            targetLongEdge: standard12MPLongEdge,
                            allowMetalFXFallback: supportsMetalFX
                        ),
                        strategyDescription: abs(zoom - 2.0) < 0.05
                            ? CoreL10n.tr("zoom.48mp_2x_crop")
                            : CoreL10n.fmt("zoom.48mp_center", label)
                    )
                } else {
                    return ZoomSuperSamplingPlan(
                        requestedZoomFactor: zoom,
                        hardwareZoomFactor: 1.0,
                        softwareCropFactor: zoom,
                        captureTier: .standard12MP,
                        postProcess: .cropAndUpscale(factor: zoom, useMetalFX: supportsMetalFX),
                        strategyDescription: CoreL10n.fmt(
                            supportsMetalFX ? "zoom.lowlight_metalfx" : "zoom.lowlight_linear",
                            label
                        )
                    )
                }
            }

            return ZoomSuperSamplingPlan(
                requestedZoomFactor: zoom,
                hardwareZoomFactor: 1.0,
                softwareCropFactor: zoom,
                captureTier: .standard12MP,
                postProcess: .cropAndUpscale(factor: zoom, useMetalFX: supportsMetalFX),
                strategyDescription: CoreL10n.fmt(
                    supportsMetalFX ? "zoom.metalfx" : "zoom.linear",
                    label
                )
            )
        }

        // 5. 1.5× 中焦主力超采样档位：硬件锁定 1.0×，避免 AVFoundation 非原生焦段静默降级
        if supports48MP {
            if canUse48MPNow {
                switch outputMode {
                case .supersampled12MP:
                    return ZoomSuperSamplingPlan(
                        requestedZoomFactor: zoom,
                        hardwareZoomFactor: 1.0,
                        softwareCropFactor: zoom,
                        captureTier: .full48MP,
                        postProcess: .cropAndSupersample(
                            factor: zoom,
                            targetLongEdge: standard12MPLongEdge,
                            allowMetalFXFallback: supportsMetalFX
                        ),
                        strategyDescription: CoreL10n.fmt("zoom.48mp_12mp", label)
                    )
                case .highResCrop:
                    return ZoomSuperSamplingPlan(
                        requestedZoomFactor: zoom,
                        hardwareZoomFactor: 1.0,
                        softwareCropFactor: zoom,
                        captureTier: .full48MP,
                        postProcess: .cropOnly(factor: zoom),
                        strategyDescription: CoreL10n.fmt("zoom.48mp_highres", label)
                    )
                }
            } else {
                return ZoomSuperSamplingPlan(
                    requestedZoomFactor: zoom,
                    hardwareZoomFactor: 1.0,
                    softwareCropFactor: zoom,
                    captureTier: .standard12MP,
                    postProcess: .cropAndUpscale(factor: zoom, useMetalFX: supportsMetalFX),
                    strategyDescription: CoreL10n.fmt(
                        supportsMetalFX ? "zoom.lowlight_metalfx" : "zoom.lowlight_linear",
                        label
                    )
                )
            }
        }

        return ZoomSuperSamplingPlan(
            requestedZoomFactor: zoom,
            hardwareZoomFactor: 1.0,
            softwareCropFactor: zoom,
            captureTier: .standard12MP,
            postProcess: .cropAndUpscale(factor: zoom, useMetalFX: supportsMetalFX),
            strategyDescription: CoreL10n.fmt(
                supportsMetalFX ? "zoom.metalfx" : "zoom.linear",
                label
            )
        )
    }
}

/// 成片导出封装格式（HEIC 高效省空间；JPG 通用兼容全平台；两种格式均完整支持 Display P3、EXIF/GPS 与自适应 HDR 增益图）
public enum PhotoExportFormat: String, Codable, CaseIterable, Sendable {
    case heic = "HEIC"
    case jpeg = "JPEG"

    public var fileExtension: String {
        switch self {
        case .heic: return "heic"
        case .jpeg: return "jpg"
        }
    }

    public var shortBadge: String {
        switch self {
        case .heic: return "HEIC"
        case .jpeg: return "JPG"
        }
    }

    public var displayTitle: String {
        switch self {
        case .heic: return CoreL10n.tr("export_format.heic")
        case .jpeg: return CoreL10n.tr("export_format.jpeg")
        }
    }
}

/// 相机采集与防抖配置（遵循 Apple AVFoundation 标准行为，绝不滥用 Bracket 破坏正常画质）
public struct CapturePipelineConfig: Codable, Equatable, Sendable {
    public var formatMode: CaptureFormatMode
    public var exportFormat: PhotoExportFormat
    public var qualityMode: PhotoQualityMode
    public var viewfinderStabilization: ViewfinderStabilizationMode
    public var superSamplingZoomEnabled: Bool
    public var superSamplingOutputMode: SuperSamplingOutputMode
    public var embedLocationMetadata: Bool
    public var hdrMode: PhotoHDRMode
    public var showHistogram: Bool
    public var histogramMode: HistogramDisplayMode
    public var rawDevelopMode: RAWDevelopMode

    public init(
        formatMode: CaptureFormatMode = .heif,
        exportFormat: PhotoExportFormat = .heic,
        qualityMode: PhotoQualityMode = .balanced,
        viewfinderStabilization: ViewfinderStabilizationMode = .off,
        superSamplingZoomEnabled: Bool = true,
        superSamplingOutputMode: SuperSamplingOutputMode = .supersampled12MP,
        embedLocationMetadata: Bool = true,
        hdrMode: PhotoHDRMode = .standard,
        showHistogram: Bool = true,
        histogramMode: HistogramDisplayMode = .rgbOverlay,
        rawDevelopMode: RAWDevelopMode = .cleanFilmic
    ) {
        self.formatMode = formatMode
        self.exportFormat = exportFormat
        self.qualityMode = qualityMode
        self.viewfinderStabilization = viewfinderStabilization
        self.superSamplingZoomEnabled = superSamplingZoomEnabled
        self.superSamplingOutputMode = superSamplingOutputMode
        self.embedLocationMetadata = embedLocationMetadata
        self.hdrMode = hdrMode
        self.showHistogram = showHistogram
        self.histogramMode = histogramMode
        self.rawDevelopMode = rawDevelopMode
    }

    private enum CodingKeys: String, CodingKey {
        case formatMode
        case exportFormat
        case qualityMode
        case viewfinderStabilization
        case superSamplingZoomEnabled
        case superSamplingOutputMode
        case embedLocationMetadata
        case hdrMode
        case showHistogram
        case histogramMode
        case rawDevelopMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        formatMode = try c.decodeIfPresent(CaptureFormatMode.self, forKey: .formatMode) ?? .heif
        exportFormat = try c.decodeIfPresent(PhotoExportFormat.self, forKey: .exportFormat) ?? .heic
        qualityMode = try c.decodeIfPresent(PhotoQualityMode.self, forKey: .qualityMode) ?? .balanced
        viewfinderStabilization = try c.decodeIfPresent(ViewfinderStabilizationMode.self, forKey: .viewfinderStabilization) ?? .off
        superSamplingZoomEnabled = try c.decodeIfPresent(Bool.self, forKey: .superSamplingZoomEnabled) ?? true
        superSamplingOutputMode = try c.decodeIfPresent(SuperSamplingOutputMode.self, forKey: .superSamplingOutputMode) ?? .supersampled12MP
        embedLocationMetadata = try c.decodeIfPresent(Bool.self, forKey: .embedLocationMetadata) ?? true
        hdrMode = try c.decodeIfPresent(PhotoHDRMode.self, forKey: .hdrMode) ?? .standard
        showHistogram = try c.decodeIfPresent(Bool.self, forKey: .showHistogram) ?? true
        histogramMode = try c.decodeIfPresent(HistogramDisplayMode.self, forKey: .histogramMode) ?? .rgbOverlay
        rawDevelopMode = try c.decodeIfPresent(RAWDevelopMode.self, forKey: .rawDevelopMode) ?? .cleanFilmic
    }
}

/// 硬件能力与采集运行态遥测（如实反馈当前机型支持情况与最近一次成片的硬件 OIS、超采样与定位状态）
public struct CaptureRuntimeTelemetry: Equatable, Sendable {
    public var supportsProRAW: Bool
    public var supportsBayerRAW: Bool
    public var supports48MPSensor: Bool
    public var supportsHardware2xNative: Bool
    public var supportsMetalFXSuperRes: Bool
    public var activeColorSpaceDescription: String
    public var activePhotoResolutionDescription: String
    public var activeZoomStrategyDescription: String
    public var lastCapturedDimensionsDescription: String
    public var lastPhotoOISStatusDescription: String
    public var activeViewfinderStabilizationDescription: String
    public var locationStatusDescription: String
    public var activeHDRDescription: String
    public var lastCapturedHDRDescription: String

    public init(
        supportsProRAW: Bool = false,
        supportsBayerRAW: Bool = false,
        supports48MPSensor: Bool = false,
        supportsHardware2xNative: Bool = false,
        supportsMetalFXSuperRes: Bool = false,
        activeColorSpaceDescription: String = "Display P3",
        activePhotoResolutionDescription: String = "--",
        activeZoomStrategyDescription: String? = nil,
        lastCapturedDimensionsDescription: String = "--",
        lastPhotoOISStatusDescription: String? = nil,
        activeViewfinderStabilizationDescription: String? = nil,
        locationStatusDescription: String? = nil,
        activeHDRDescription: String? = nil,
        lastCapturedHDRDescription: String = "--"
    ) {
        self.supportsProRAW = supportsProRAW
        self.supportsBayerRAW = supportsBayerRAW
        self.supports48MPSensor = supports48MPSensor
        self.supportsHardware2xNative = supportsHardware2xNative
        self.supportsMetalFXSuperRes = supportsMetalFXSuperRes
        self.activeColorSpaceDescription = activeColorSpaceDescription
        self.activePhotoResolutionDescription = activePhotoResolutionDescription
        self.activeZoomStrategyDescription = activeZoomStrategyDescription ?? CoreL10n.tr("zoom.native_1x")
        self.lastCapturedDimensionsDescription = lastCapturedDimensionsDescription
        self.lastPhotoOISStatusDescription = lastPhotoOISStatusDescription ?? CoreL10n.tr("telemetry.ois_auto")
        self.activeViewfinderStabilizationDescription = activeViewfinderStabilizationDescription ?? CoreL10n.tr("vf_stab.off")
        self.locationStatusDescription = locationStatusDescription ?? CoreL10n.tr("telemetry.locating")
        self.activeHDRDescription = activeHDRDescription ?? PhotoHDRMode.standard.displayTitle
        self.lastCapturedHDRDescription = lastCapturedHDRDescription
    }
}
