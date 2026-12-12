import Foundation
import simd

public enum BuiltinPresets {
    public static let neutralID = UUID(uuidString: "10000000-0000-0000-0000-000000000000")!
    public static let ricohPositiveID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
    public static let ricohNegativeID = UUID(uuidString: "10000000-0000-0000-0000-000000000002")!
    public static let ricohMoriyamaBWID = UUID(uuidString: "10000000-0000-0000-0000-000000000003")!
    public static let fujiClassicChromeID = UUID(uuidString: "10000000-0000-0000-0000-000000000004")!
    public static let fujiClassicNegID = UUID(uuidString: "10000000-0000-0000-0000-000000000005")!
    public static let kodakPortra400ID = UUID(uuidString: "10000000-0000-0000-0000-000000000006")!
    public static let kodakKodachrome64ID = UUID(uuidString: "10000000-0000-0000-0000-000000000007")!

    /// 默认无预设：纯净 Display P3 传感器标准原色（直通跳过 LUT，零插值损耗）
    public static var neutral: FilmPreset {
        FilmPreset(
            id: neutralID,
            name: CoreL10n.tr("preset.neutral.name"),
            subtitle: CoreL10n.tr("preset.neutral.subtitle"),
            inspiration: .customUser,
            isBuiltIn: true,
            recipe: .neutral
        )
    }

    /// 理光 GR 正片 (POSI)：实测 GR3-P-V3 17 节点亮度曲线 + 亮度归一化 RGB 重建 + 11 节点实测亮度耦合饱和度包络 + 28mm 微反差
    public static var ricohPositive: FilmPreset {
        FilmPreset(
            id: ricohPositiveID,
            name: "GR Positive",
            subtitle: CoreL10n.tr("preset.ricoh_positive.subtitle"),
            inspiration: .ricohGR,
            isBuiltIn: true,
            recipe: FilmRecipe(
                pipeline: .ricohPositive,
                exposureEV: -0.04,
                wbTemperatureShift: 0.03,
                wbTintShift: -0.01,
                colorMatrix: ColorMatrix3x3(
                    rRow: SIMD3<Float>(1.03, -0.02, -0.01),
                    gRow: SIMD3<Float>(0.01,  0.99,  0.00),
                    bRow: SIMD3<Float>(-0.02, 0.06,  0.96)
                ),
                redHueShift: -0.06,
                greenHueShift: 0.20,
                blueHueShift: 0.22,
                dirCouplerPurity: 0.12,
                colorChromeDensity: 0.22,
                contrast: 0.12,
                blackFloorLift: -0.006,
                highlightRollOff: 0.10,
                shadowToe: 0.06,
                baseSaturation: 0.96,
                midtoneSaturationBoost: 0.08,
                shadowTint: SIMD3<Float>(-0.010, 0.005, 0.013),
                highlightTint: SIMD3<Float>(0.012, 0.006, -0.008),
                splitBalance: 0.48
            )
        )
    }

    /// 理光 GR 负片 (Negative)：实测 GR3-N-V3 17 节点宽容度亮度表 + 11 节点递减式哑光饱和包络 + D_min 柔黑底座
    public static var ricohNegative: FilmPreset {
        FilmPreset(
            id: ricohNegativeID,
            name: "GR Negative",
            subtitle: CoreL10n.tr("preset.ricoh_negative.subtitle"),
            inspiration: .ricohGR,
            isBuiltIn: true,
            recipe: FilmRecipe(
                pipeline: .ricohNegative,
                exposureEV: 0.02,
                wbTemperatureShift: 0.06,
                wbTintShift: 0.01,
                colorMatrix: ColorMatrix3x3(
                    rRow: SIMD3<Float>(1.01, 0.01, -0.02),
                    gRow: SIMD3<Float>(0.01, 0.98,  0.01),
                    bRow: SIMD3<Float>(0.00, 0.05,  0.95)
                ),
                redHueShift: 0.10,
                greenHueShift: 0.06,
                blueHueShift: 0.14,
                dirCouplerPurity: 0.06,
                colorChromeDensity: 0.10,
                contrast: -0.02,
                blackFloorLift: 0.018,
                highlightRollOff: 0.14,
                shadowToe: -0.02,
                baseSaturation: 1.04,
                midtoneSaturationBoost: 0.04,
                shadowTint: SIMD3<Float>(0.002, 0.005, 0.009),
                highlightTint: SIMD3<Float>(0.014, 0.008, -0.007),
                splitBalance: 0.52
            )
        )
    }

    /// 理光高反差黑白 (Hi-BW)：实测 DPReview GR III `richtone-mono` ColorChecker 灰阶曲线 + 线性红橙光学色镜 + 银盐锐度
    public static var ricohMoriyamaBW: FilmPreset {
        FilmPreset(
            id: ricohMoriyamaBWID,
            name: "GR Hi-BW",
            subtitle: CoreL10n.tr("preset.ricoh_hibw.subtitle"),
            inspiration: .ricohGR,
            isBuiltIn: true,
            recipe: FilmRecipe(
                pipeline: .ricohHiBW,
                exposureEV: 0.0,
                contrast: 0.04,
                blackFloorLift: -0.006,
                highlightRollOff: 0.04,
                shadowToe: 0.0,
                baseSaturation: 0.0,
                isMonochrome: true,
                monoChannelWeights: SIMD3<Float>(0.54, 0.34, 0.12)
            )
        )
    }

    /// 富士 Classic Chrome：实测提取的 X-E2 固件 Curve #38 + 相对 3×3 矩阵 + 2×2 YCbCr 色度矩阵 + Color Chrome FX Blue
    public static var fujiClassicChrome: FilmPreset {
        FilmPreset(
            id: fujiClassicChromeID,
            name: "Classic Chrome",
            subtitle: CoreL10n.tr("preset.fuji_classic_chrome.subtitle"),
            inspiration: .fujifilm,
            isBuiltIn: true,
            recipe: FilmRecipe(
                pipeline: .fujiClassicChrome,
                exposureEV: -0.02,
                wbTemperatureShift: -0.02,
                wbTintShift: -0.01,
                colorMatrix: ColorMatrix3x3(
                    rRow: SIMD3<Float>(0.96, 0.03, 0.01),
                    gRow: SIMD3<Float>(0.01, 0.98, 0.01),
                    bRow: SIMD3<Float>(-0.01, 0.05, 0.96)
                ),
                redHueShift: 0.06,
                greenHueShift: -0.10,
                blueHueShift: 0.18,
                dirCouplerPurity: 0.04,
                colorChromeDensity: 0.24,
                contrast: 0.10,
                blackFloorLift: 0.0,
                highlightRollOff: 0.10,
                shadowToe: 0.06,
                baseSaturation: 0.96,
                midtoneSaturationBoost: 0.04,
                shadowTint: SIMD3<Float>(-0.008, 0.005, 0.010),
                highlightTint: SIMD3<Float>(0.008, 0.005, -0.004),
                splitBalance: 0.46
            )
        )
    }

    /// 富士 Classic Neg.：实测 Superia X-TRA 400 (AF3-070E) + Crystal Archive Type II RA-4 物理印相 + 二维明度×色相扭转
    public static var fujiClassicNeg: FilmPreset {
        FilmPreset(
            id: fujiClassicNegID,
            name: "Classic Neg.",
            subtitle: CoreL10n.tr("preset.fuji_classic_neg.subtitle"),
            inspiration: .fujifilm,
            isBuiltIn: true,
            recipe: FilmRecipe(
                pipeline: .fujiClassicNeg,
                exposureEV: 0.0,
                wbTemperatureShift: 0.03,
                wbTintShift: 0.01,
                colorMatrix: ColorMatrix3x3(
                    rRow: SIMD3<Float>(1.02, 0.00, -0.02),
                    gRow: SIMD3<Float>(0.01, 0.97,  0.02),
                    bRow: SIMD3<Float>(-0.01, 0.05,  0.96)
                ),
                redHueShift: 0.12,
                greenHueShift: -0.12,
                blueHueShift: 0.14,
                dirCouplerPurity: 0.12,
                colorChromeDensity: 0.22,
                contrast: 0.08,
                blackFloorLift: 0.006,
                highlightRollOff: 0.08,
                shadowToe: 0.04,
                baseSaturation: 0.94,
                midtoneSaturationBoost: 0.10,
                shadowTint: SIMD3<Float>(-0.016, 0.012, 0.010),
                highlightTint: SIMD3<Float>(0.014, 0.006, -0.009),
                splitBalance: 0.50
            )
        )
    }

    /// 柯达 Portra 400：实测 Kodak E-4050 三通道 H&D 负片乳剂 + 密度域 DIR + Kodak Portra Endura E-4021 RA-4 物理印相
    public static var kodakPortra400: FilmPreset {
        FilmPreset(
            id: kodakPortra400ID,
            name: "Portra 400",
            subtitle: CoreL10n.tr("preset.kodak_portra400.subtitle"),
            inspiration: .kodak,
            isBuiltIn: true,
            recipe: FilmRecipe(
                pipeline: .kodakPortraRA4,
                exposureEV: 0.02,
                wbTemperatureShift: 0.04,
                wbTintShift: 0.01,
                colorMatrix: ColorMatrix3x3(
                    rRow: SIMD3<Float>(1.01, 0.01, -0.02),
                    gRow: SIMD3<Float>(0.01, 0.98,  0.01),
                    bRow: SIMD3<Float>(-0.01, 0.03, 0.98)
                ),
                redHueShift: 0.06,
                greenHueShift: 0.05,
                blueHueShift: 0.08,
                dirCouplerPurity: 0.14,
                colorChromeDensity: 0.08,
                contrast: -0.04,
                blackFloorLift: 0.008,
                highlightRollOff: 0.08,
                shadowToe: -0.04,
                baseSaturation: 0.94,
                midtoneSaturationBoost: 0.06,
                shadowTint: SIMD3<Float>(-0.003, 0.002, 0.005),
                highlightTint: SIMD3<Float>(0.010, 0.006, -0.005),
                splitBalance: 0.54
            )
        )
    }

    /// 柯达 Kodachrome 64：实测 Kodak E-88 直正反转片 H&D 曲线 + 实测 K-14 外耦 CMY 染料 Beer-Lambert 光学透射
    public static var kodakKodachrome64: FilmPreset {
        FilmPreset(
            id: kodakKodachrome64ID,
            name: "Kodachrome 64",
            subtitle: CoreL10n.tr("preset.kodak_kodachrome64.subtitle"),
            inspiration: .kodak,
            isBuiltIn: true,
            recipe: FilmRecipe(
                pipeline: .kodakKodachromeK14,
                exposureEV: -0.02,
                wbTemperatureShift: 0.05,
                wbTintShift: 0.01,
                colorMatrix: ColorMatrix3x3(
                    rRow: SIMD3<Float>(1.02, -0.01, -0.01),
                    gRow: SIMD3<Float>(0.01,  0.99,  0.00),
                    bRow: SIMD3<Float>(-0.01, 0.04,  0.97)
                ),
                redHueShift: 0.06,
                greenHueShift: 0.04,
                blueHueShift: 0.08,
                dirCouplerPurity: 0.12,
                colorChromeDensity: 0.18,
                contrast: 0.06,
                blackFloorLift: -0.004,
                highlightRollOff: 0.08,
                shadowToe: 0.04,
                baseSaturation: 0.96,
                midtoneSaturationBoost: 0.08,
                shadowTint: SIMD3<Float>(-0.005, 0.002, 0.008),
                highlightTint: SIMD3<Float>(0.011, 0.005, -0.007),
                splitBalance: 0.48
            )
        )
    }

    /// 全部内置胶片风格预设（不含默认「原色」）
    public static var filmPresets: [FilmPreset] {
        [
            ricohPositive,
            ricohNegative,
            ricohMoriyamaBW,
            fujiClassicChrome,
            fujiClassicNeg,
            kodakPortra400,
            kodakKodachrome64
        ]
    }

    public static var all: [FilmPreset] { [neutral] + filmPresets }
}
