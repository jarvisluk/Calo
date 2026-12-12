import Foundation
import CoreGraphics

public enum CaptureFormatMode: String, Codable, CaseIterable, Sendable {
    case heif = "HEIF"
    case jpeg = "JPG"
    case proRAW = "ProRAW"
    case bayerRAW = "RAW"

    public var isRAW: Bool {
        self == .proRAW || self == .bayerRAW
    }

    public var shortBadge: String {
        switch self {
        case .heif: return "HEIF"
        case .jpeg: return "JPG"
        case .proRAW: return "ProRAW"
        case .bayerRAW: return "RAW"
        }
    }

    public var displayTitle: String {
        switch self {
        case .heif: return CoreL10n.tr("format.heif")
        case .jpeg: return CoreL10n.tr("format.jpeg")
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

public enum PhotoQualityMode: String, Codable, CaseIterable, Sendable {
    case speed = "SPEED"
    case balanced = "BALANCED"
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

public enum SuperSamplingOutputMode: String, Codable, CaseIterable, Sendable {
    case supersampled12MP = "SUPERSAMPLED_12MP"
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

public enum PhotoHDRMode: String, Codable, CaseIterable, Sendable {
    case off = "OFF"
    case standard = "STANDARD"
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

    public var maxHeadroom: Float {
        switch self {
        case .off: return 1.0
        case .standard: return 2.2
        case .vivid: return 3.5
        }
    }

    public var gainStrength: Float {
        switch self {
        case .off: return 0.0
        case .standard: return 0.85
        case .vivid: return 1.0
        }
    }

    public var syntheticHeadroom: Float {
        switch self {
        case .off: return 1.0
        case .standard: return 1.65
        case .vivid: return 2.25
        }
    }

    public var rawEDRAmount: Float {
        switch self {
        case .off: return 0.0
        case .standard: return 1.0
        case .vivid: return 1.6
        }
    }
}

public enum ZoomCaptureTier: String, Equatable, Sendable {
    case standard12MP
    case full48MP
}

public enum ZoomPostProcessMode: Equatable, Sendable {
    case none
    case cropOnly(factor: CGFloat)
    case cropAndSupersample(factor: CGFloat, targetLongEdge: CGFloat, allowMetalFXFallback: Bool)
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

public struct ZoomSuperSamplingPlan: Equatable, Sendable {
    public static let lowLight48MPISOThreshold: Float = 2400.0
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

    public var effectiveExportFormat: PhotoExportFormat {
        switch formatMode {
        case .heif: return .heic
        case .jpeg: return .jpeg
        case .proRAW, .bayerRAW: return exportFormat
        }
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
