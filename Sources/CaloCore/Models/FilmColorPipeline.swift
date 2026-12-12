import Foundation

public enum FilmColorPipeline: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard = "standard"
    case ricohPositive = "ricoh_positive_isp"
    case ricohNegative = "ricoh_negative_isp"
    case ricohHiBW = "ricoh_silver_bw"
    case fujiClassicChrome = "fuji_classic_chrome"
    case fujiClassicNeg = "fuji_classic_neg"
    case kodakPortraRA4 = "kodak_c41_ra4"
    case kodakKodachromeK14 = "kodak_k14_reversal"

    public var id: String { rawValue }

    public var asciiIdentifier: String {
        switch self {
        case .standard:            return "Standard-DisplayP3-OKLab"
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
        case .ricohPositive:       return CoreL10n.tr("pipeline.ricoh_positive.desc")
        case .ricohNegative:       return CoreL10n.tr("pipeline.ricoh_negative.desc")
        case .ricohHiBW:           return CoreL10n.tr("pipeline.ricoh_hibw.desc")
        case .fujiClassicChrome:   return CoreL10n.tr("pipeline.fuji_classic_chrome.desc")
        case .fujiClassicNeg:      return CoreL10n.tr("pipeline.fuji_classic_neg.desc")
        case .kodakPortraRA4:      return CoreL10n.tr("pipeline.kodak_portra_ra4.desc")
        case .kodakKodachromeK14:  return CoreL10n.tr("pipeline.kodak_kodachrome_k14.desc")
        }
    }

    public var hasIntrinsicSpatialOptics: Bool {
        self != .standard
    }

    public var isInherentMonochrome: Bool {
        self == .ricohHiBW
    }

    public var prefersSceneReferredRAW: Bool {
        switch self {
        case .kodakPortraRA4, .kodakKodachromeK14, .fujiClassicNeg:
            return true
        case .standard, .ricohPositive, .ricohNegative, .ricohHiBW, .fujiClassicChrome:
            return false
        }
    }
}
