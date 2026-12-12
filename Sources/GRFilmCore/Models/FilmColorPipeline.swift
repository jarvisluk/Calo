import Foundation

/// 胶片与相机色彩科学渲染管线类型（每个流派对应真正独立的数学色彩模型与空间光学阶段）
public enum FilmColorPipeline: String, Codable, CaseIterable, Identifiable, Sendable {
    /// 标准 Display P3 线性光 + OKLab 感知均匀管线（用于「原色」与现代数码基准调色）
    case standard = "standard"
    /// 理光 GR 正片 ISP 管线：Pre-ISP LB/CC → 亮度域三次多项式曲线 + 亮度归一化 RGB 重建 → 非对称低中调钟形饱和 → 3×3 交叉矩阵 + GR 锐利微反差
    case ricohPositive = "ricoh_positive_isp"
    /// 理光 GR 负片 ISP 管线：Pre-ISP 暖调偏移 → 宽容度暗部提拉与柔和高光肩部 + D_min 哑光相纸底座 → 柔和色度软限幅 + 柔和亮部空气感
    case ricohNegative = "ricoh_negative_isp"
    /// 理光高反差黑白 / 森山银盐迫冲管线：线性光学色镜卷积 → 迫冲银盐陡峭对数 H&D 密度特征曲线 + 银盐锐利边缘与纯无色高光光晕
    case ricohHiBW = "ricoh_silver_bw"
    /// 富士 Classic Chrome 纪实反转管线：线性 F-Gamut 色度矩阵 → 解耦 H-Tone/S-Tone 样条 → 红轴选择性色度压缩 + Color Chrome FX Blue
    case fujiClassicChrome = "fuji_classic_chrome"
    /// 富士 Classic Neg. 经典负片管线：线性色度矩阵 → 高反差 H/S-Tone → 明度×色相二维非线性扭转（暗部绿→冷翠青、中调红→暖铜橙、亮部肤色通透）
    case fujiClassicNeg = "fuji_classic_neg"
    /// 柯达 C-41 负片乳剂 + RA-4 相纸印相物理管线：log10 三层非对称 H&D 密度曲线 → CMY 密度域 DIR 层间抑制矩阵 → RA-4 Endura 相纸二次反演 + 双核片基光晕/染料云颗粒
    case kodakPortraRA4 = "kodak_c41_ra4"
    /// 柯达 K-14 外耦反转片管线：log10 陡峭直正反转 H&D 曲线 → 外耦减色 CMY Beer-Lambert 光密度透射 (10^-AD) + 碳黑防光晕高锐度幻灯片质感
    case kodakKodachromeK14 = "kodak_k14_reversal"

    public var id: String { rawValue }

    /// 写入 EXIF UserComment 与 `.cube` 头部注释的纯 ASCII 管线标识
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

    /// 本地化管线名称（供调色台引擎选择器与照片详情页展示）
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

    /// 简短管线技术标签（供预设列表行与调色台顶部胶囊展示）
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

    /// 管线核心算法摘要（帮助用户直观理解不同流派在管线结构上的区别）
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

    /// 该管线是否自带固有空间光学阶段（如 GR 微反差锐度、森山银盐边缘、Portra 极高光片基散射、K-14 反转片高解析微锐）
    public var hasIntrinsicSpatialOptics: Bool {
        self != .standard
    }

    /// 该管线是否本质上为黑白银盐流派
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
