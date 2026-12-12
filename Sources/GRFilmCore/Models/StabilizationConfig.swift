import Foundation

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
        case .heif: return "HEIF 广色域直出（推荐）"
        case .proRAW: return "Apple ProRAW（12-bit 线性）"
        case .bayerRAW: return "纯 Bayer RAW（原始底片）"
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
        case .speed: return "高速单帧（低延迟）"
        case .balanced: return "均衡画质（推荐）"
        case .quality: return "最高画质（多帧融合）"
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
        case .off: return "关闭（1:1 零裁切取景）"
        case .standard: return "取景画面防抖（轻度裁切）"
        }
    }
}

/// 相机采集与防抖配置（遵循 Apple AVFoundation 标准行为，绝不滥用 Bracket 破坏正常画质）
public struct CapturePipelineConfig: Codable, Equatable, Sendable {
    public var formatMode: CaptureFormatMode
    public var qualityMode: PhotoQualityMode
    public var viewfinderStabilization: ViewfinderStabilizationMode

    public init(
        formatMode: CaptureFormatMode = .heif,
        qualityMode: PhotoQualityMode = .balanced,
        viewfinderStabilization: ViewfinderStabilizationMode = .off
    ) {
        self.formatMode = formatMode
        self.qualityMode = qualityMode
        self.viewfinderStabilization = viewfinderStabilization
    }
}

/// 硬件能力与采集运行态遥测（如实反馈当前机型支持情况与最近一次成片的硬件 OIS 状态）
public struct CaptureRuntimeTelemetry: Equatable, Sendable {
    public var supportsProRAW: Bool
    public var supportsBayerRAW: Bool
    public var activeColorSpaceDescription: String
    public var activePhotoResolutionDescription: String
    public var lastPhotoOISStatusDescription: String
    public var activeViewfinderStabilizationDescription: String

    public init(
        supportsProRAW: Bool = false,
        supportsBayerRAW: Bool = false,
        activeColorSpaceDescription: String = "Display P3",
        activePhotoResolutionDescription: String = "--",
        lastPhotoOISStatusDescription: String = "硬件 OIS 自动管理",
        activeViewfinderStabilizationDescription: String = "关闭（1:1 取景）"
    ) {
        self.supportsProRAW = supportsProRAW
        self.supportsBayerRAW = supportsBayerRAW
        self.activeColorSpaceDescription = activeColorSpaceDescription
        self.activePhotoResolutionDescription = activePhotoResolutionDescription
        self.lastPhotoOISStatusDescription = lastPhotoOISStatusDescription
        self.activeViewfinderStabilizationDescription = activeViewfinderStabilizationDescription
    }
}
