import Foundation

public enum FilmColorPipeline: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard = "standard"
    case appleNatural = "apple_natural"
    case appleAutoEnhance = "apple_auto_enhance"
    case appleNeutralMono = "apple_neutral_mono"
    case ricohPositive = "ricoh_positive_isp"
    case ricohNegative = "ricoh_negative_isp"
    case ricohHiBW = "ricoh_silver_bw"
    case fujiClassicChrome = "fuji_classic_chrome"
    case fujiClassicNeg = "fuji_classic_neg"
    case kodakPortraRA4 = "kodak_c41_ra4"
    case kodakKodachromeK14 = "kodak_k14_reversal"

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        if raw == "apple_rich_contrast" {
            self = .appleNatural
            return
        }
        guard let decoded = FilmColorPipeline(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown FilmColorPipeline: \(raw)"
            )
        }
        self = decoded
    }

    public var asciiIdentifier: String {
        switch self {
        case .standard:            return "Standard-DisplayP3-OKLab"
        case .appleNatural:        return "Apple-CoreImage-Natural"
        case .appleAutoEnhance:    return "Apple-CoreImage-AutoEnhance"
        case .appleNeutralMono:    return "Apple-CoreImage-NeutralMono"
        case .ricohPositive:       return "Ricoh-GR-Positive-ISP"
        case .ricohNegative:       return "Ricoh-GR-Negative-ISP"
        case .ricohHiBW:           return "Ricoh-Silver-Halide-BW"
        case .fujiClassicChrome:   return "Fuji-X-ClassicChrome"
        case .fujiClassicNeg:      return "Fuji-X-ClassicNeg-2DTwist"
        case .kodakPortraRA4:      return "Kodak-C41-DIR-RA4-Print"
        case .kodakKodachromeK14:  return "Kodak-K14-BeerLambert-Slide"
        }
    }

    public var localizedName: String {
        switch self {
        case .standard:            return CoreL10n.tr("pipeline.standard.name")
        case .appleNatural:        return CoreL10n.tr("pipeline.apple_natural.name")
        case .appleAutoEnhance:    return CoreL10n.tr("pipeline.apple_auto_enhance.name")
        case .appleNeutralMono:    return CoreL10n.tr("pipeline.apple_neutral_mono.name")
        case .ricohPositive:       return CoreL10n.tr("pipeline.ricoh_positive.name")
        case .ricohNegative:       return CoreL10n.tr("pipeline.ricoh_negative.name")
        case .ricohHiBW:           return CoreL10n.tr("pipeline.ricoh_hibw.name")
        case .fujiClassicChrome:   return CoreL10n.tr("pipeline.fuji_classic_chrome.name")
        case .fujiClassicNeg:      return CoreL10n.tr("pipeline.fuji_classic_neg.name")
        case .kodakPortraRA4:      return CoreL10n.tr("pipeline.kodak_portra_ra4.name")
        case .kodakKodachromeK14:  return CoreL10n.tr("pipeline.kodak_kodachrome_k14.name")
        }
    }

    public var shortBadge: String {
        switch self {
        case .standard:            return CoreL10n.tr("pipeline.standard.badge")
        case .appleNatural:        return CoreL10n.tr("pipeline.apple_natural.badge")
        case .appleAutoEnhance:    return CoreL10n.tr("pipeline.apple_auto_enhance.badge")
        case .appleNeutralMono:    return CoreL10n.tr("pipeline.apple_neutral_mono.badge")
        case .ricohPositive:       return CoreL10n.tr("pipeline.ricoh_positive.badge")
        case .ricohNegative:       return CoreL10n.tr("pipeline.ricoh_negative.badge")
        case .ricohHiBW:           return CoreL10n.tr("pipeline.ricoh_hibw.badge")
        case .fujiClassicChrome:   return CoreL10n.tr("pipeline.fuji_classic_chrome.badge")
        case .fujiClassicNeg:      return CoreL10n.tr("pipeline.fuji_classic_neg.badge")
        case .kodakPortraRA4:      return CoreL10n.tr("pipeline.kodak_portra_ra4.badge")
        case .kodakKodachromeK14:  return CoreL10n.tr("pipeline.kodak_kodachrome_k14.badge")
        }
    }

    public var technicalSummary: String {
        switch self {
        case .standard:            return CoreL10n.tr("pipeline.standard.desc")
        case .appleNatural:        return CoreL10n.tr("pipeline.apple_natural.desc")
        case .appleAutoEnhance:    return CoreL10n.tr("pipeline.apple_auto_enhance.desc")
        case .appleNeutralMono:    return CoreL10n.tr("pipeline.apple_neutral_mono.desc")
        case .ricohPositive:       return CoreL10n.tr("pipeline.ricoh_positive.desc")
        case .ricohNegative:       return CoreL10n.tr("pipeline.ricoh_negative.desc")
        case .ricohHiBW:           return CoreL10n.tr("pipeline.ricoh_hibw.desc")
        case .fujiClassicChrome:   return CoreL10n.tr("pipeline.fuji_classic_chrome.desc")
        case .fujiClassicNeg:      return CoreL10n.tr("pipeline.fuji_classic_neg.desc")
        case .kodakPortraRA4:      return CoreL10n.tr("pipeline.kodak_portra_ra4.desc")
        case .kodakKodachromeK14:  return CoreL10n.tr("pipeline.kodak_kodachrome_k14.desc")
        }
    }

    public var isAppleNative: Bool {
        switch self {
        case .appleNatural, .appleAutoEnhance, .appleNeutralMono:
            return true
        case .standard, .ricohPositive, .ricohNegative, .ricohHiBW,
             .fujiClassicChrome, .fujiClassicNeg, .kodakPortraRA4, .kodakKodachromeK14:
            return false
        }
    }

    public var hasIntrinsicSpatialOptics: Bool {
        self != .standard && !isAppleNative
    }

    public var isInherentMonochrome: Bool {
        self == .ricohHiBW || self == .appleNeutralMono
    }

    public var prefersSceneReferredRAW: Bool {
        switch self {
        case .kodakPortraRA4, .kodakKodachromeK14, .fujiClassicNeg:
            return true
        case .standard, .appleNatural, .appleAutoEnhance, .appleNeutralMono,
             .ricohPositive, .ricohNegative, .ricohHiBW, .fujiClassicChrome:
            return false
        }
    }
}
