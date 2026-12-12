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

    /// 默认无预设：纯净 Display P3 传感器标准原色（不施加任何风格模板）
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

    /// 理光 GR 正片 (POSI)：通透深邃反差、清爽干净白场、青蓝天空 + 暖黄绿树叶 + 理光中间调高密度饱和
    public static var ricohPositive: FilmPreset {
        FilmPreset(
            id: ricohPositiveID,
            name: "GR Positive",
            subtitle: CoreL10n.tr("preset.ricoh_positive.subtitle"),
            inspiration: .ricohGR,
            isBuiltIn: true,
            recipe: FilmRecipe(
            exposureEV: -0.08,
            wbTemperatureShift: 0.03,
            wbTintShift: -0.01,
            colorMatrix: ColorMatrix3x3(
                rRow: SIMD3<Float>(1.03, -0.02, -0.01),
                gRow: SIMD3<Float>(0.01,  0.99,  0.00),
                bRow: SIMD3<Float>(-0.02, 0.06,  0.96)
            ),
            redHueShift: -0.08,
            greenHueShift: 0.22,
            blueHueShift: 0.26,
            dirCouplerPurity: 0.20,
            colorChromeDensity: 0.34,
            contrast: 0.34,
            blackFloorLift: -0.008,
            highlightRollOff: 0.18,
            shadowToe: 0.16,
            baseSaturation: 0.96,
            midtoneSaturationBoost: 0.26,
            shadowTint: SIMD3<Float>(-0.012, 0.006, 0.015),
            highlightTint: SIMD3<Float>(0.012, 0.006, -0.008),
            splitBalance: 0.48
        )
        )
    }

    /// 理光 GR 负片 (Negative)：克制柔和反差、干净微柔黑位 (D_min≈0.02)、暖调日常耐看直出
    public static var ricohNegative: FilmPreset {
        FilmPreset(
            id: ricohNegativeID,
            name: "GR Negative",
            subtitle: CoreL10n.tr("preset.ricoh_negative.subtitle"),
            inspiration: .ricohGR,
            isBuiltIn: true,
            recipe: FilmRecipe(
            exposureEV: 0.06,
            wbTemperatureShift: 0.07,
            wbTintShift: 0.01,
            colorMatrix: ColorMatrix3x3(
                rRow: SIMD3<Float>(1.01, 0.01, -0.02),
                gRow: SIMD3<Float>(0.01, 0.98,  0.01),
                bRow: SIMD3<Float>(0.00, 0.05,  0.95)
            ),
            redHueShift: 0.12,
            greenHueShift: 0.08,
            blueHueShift: 0.16,
            dirCouplerPurity: 0.10,
            colorChromeDensity: 0.14,
            contrast: -0.06,
            blackFloorLift: 0.018,
            highlightRollOff: 0.28,
            shadowToe: -0.06,
            baseSaturation: 0.90,
            midtoneSaturationBoost: 0.10,
            shadowTint: SIMD3<Float>(0.002, 0.005, 0.009),
            highlightTint: SIMD3<Float>(0.014, 0.008, -0.007),
            splitBalance: 0.52
        )
        )
    }

    /// 理光高反差黑白 (Hi-BW)：线性红橙光学滤镜压暗天空，扎实暗部反差与纯净高光阶调
    public static var ricohMoriyamaBW: FilmPreset {
        FilmPreset(
            id: ricohMoriyamaBWID,
            name: "GR Hi-BW",
            subtitle: CoreL10n.tr("preset.ricoh_hibw.subtitle"),
            inspiration: .ricohGR,
            isBuiltIn: true,
            recipe: FilmRecipe(
            exposureEV: -0.05,
            contrast: 0.58,
            blackFloorLift: -0.014,
            highlightRollOff: 0.12,
            shadowToe: 0.20,
            baseSaturation: 0.0,
            isMonochrome: true,
            monoChannelWeights: SIMD3<Float>(0.54, 0.34, 0.12)
        )
        )
    }

    /// 富士 Classic Chrome：纪实杂志感，收敛红色饱和度、深邃明度层次与青灰天空
    public static var fujiClassicChrome: FilmPreset {
        FilmPreset(
            id: fujiClassicChromeID,
            name: "Classic Chrome",
            subtitle: CoreL10n.tr("preset.fuji_classic_chrome.subtitle"),
            inspiration: .fujifilm,
            isBuiltIn: true,
            recipe: FilmRecipe(
            exposureEV: -0.04,
            wbTemperatureShift: -0.02,
            wbTintShift: -0.02,
            colorMatrix: ColorMatrix3x3(
                rRow: SIMD3<Float>(0.89, 0.08, 0.03),
                gRow: SIMD3<Float>(0.03, 0.95, 0.02),
                bRow: SIMD3<Float>(-0.01, 0.09, 0.92)
            ),
            redHueShift: 0.10,
            greenHueShift: -0.14,
            blueHueShift: 0.28,
            dirCouplerPurity: 0.06,
            colorChromeDensity: 0.48,
            contrast: 0.26,
            blackFloorLift: 0.0,
            highlightRollOff: 0.22,
            shadowToe: 0.16,
            baseSaturation: 0.82,
            midtoneSaturationBoost: 0.08,
            shadowTint: SIMD3<Float>(-0.010, 0.007, 0.012),
            highlightTint: SIMD3<Float>(0.010, 0.007, -0.005),
            splitBalance: 0.46
        )
        )
    }

    /// 富士 Classic Neg.：街头冷暖碰撞，暖铜红中间调与冷翠青暗部对比，肤色通透不蜡黄
    public static var fujiClassicNeg: FilmPreset {
        FilmPreset(
            id: fujiClassicNegID,
            name: "Classic Neg.",
            subtitle: CoreL10n.tr("preset.fuji_classic_neg.subtitle"),
            inspiration: .fujifilm,
            isBuiltIn: true,
            recipe: FilmRecipe(
            exposureEV: -0.02,
            wbTemperatureShift: 0.04,
            wbTintShift: 0.02,
            colorMatrix: ColorMatrix3x3(
                rRow: SIMD3<Float>(1.03, 0.00, -0.03),
                gRow: SIMD3<Float>(0.02, 0.95,  0.03),
                bRow: SIMD3<Float>(-0.02, 0.08,  0.94)
            ),
            redHueShift: 0.30,
            greenHueShift: -0.28,
            blueHueShift: 0.22,
            dirCouplerPurity: 0.20,
            colorChromeDensity: 0.40,
            contrast: 0.40,
            blackFloorLift: 0.008,
            highlightRollOff: 0.20,
            shadowToe: 0.16,
            baseSaturation: 0.92,
            midtoneSaturationBoost: 0.20,
            shadowTint: SIMD3<Float>(-0.022, 0.016, 0.014),
            highlightTint: SIMD3<Float>(0.020, 0.008, -0.012),
            splitBalance: 0.50
        )
        )
    }

    /// 柯达 Portra 400：通透温润人像负片，平滑高光肩部、自然红润肤色与清爽蓝天
    public static var kodakPortra400: FilmPreset {
        FilmPreset(
            id: kodakPortra400ID,
            name: "Portra 400",
            subtitle: CoreL10n.tr("preset.kodak_portra400.subtitle"),
            inspiration: .kodak,
            isBuiltIn: true,
            recipe: FilmRecipe(
            exposureEV: 0.06,
            wbTemperatureShift: 0.07,
            wbTintShift: 0.01,
            colorMatrix: ColorMatrix3x3(
                rRow: SIMD3<Float>(1.02, 0.01, -0.03),
                gRow: SIMD3<Float>(0.01, 0.98,  0.01),
                bRow: SIMD3<Float>(-0.01, 0.04, 0.97)
            ),
            redHueShift: 0.12,
            greenHueShift: 0.10,
            blueHueShift: 0.14,
            dirCouplerPurity: 0.16,
            colorChromeDensity: 0.14,
            contrast: 0.08,
            blackFloorLift: 0.008,
            highlightRollOff: 0.28,
            shadowToe: -0.05,
            baseSaturation: 0.94,
            midtoneSaturationBoost: 0.12,
            shadowTint: SIMD3<Float>(-0.004, 0.003, 0.007),
            highlightTint: SIMD3<Float>(0.014, 0.009, -0.006),
            splitBalance: 0.54
        )
        )
    }

    /// 柯达 Kodachrome 64：经典高密度反转片，扎实暗部与浓郁暖金红蓝表现
    public static var kodakKodachrome64: FilmPreset {
        FilmPreset(
            id: kodakKodachrome64ID,
            name: "Kodachrome 64",
            subtitle: CoreL10n.tr("preset.kodak_kodachrome64.subtitle"),
            inspiration: .kodak,
            isBuiltIn: true,
            recipe: FilmRecipe(
            exposureEV: -0.06,
            wbTemperatureShift: 0.09,
            wbTintShift: 0.01,
            colorMatrix: ColorMatrix3x3(
                rRow: SIMD3<Float>(1.04, -0.02, -0.02),
                gRow: SIMD3<Float>(0.02,  0.98,  0.00),
                bRow: SIMD3<Float>(-0.02, 0.06,  0.96)
            ),
            redHueShift: 0.10,
            greenHueShift: 0.08,
            blueHueShift: 0.14,
            dirCouplerPurity: 0.24,
            colorChromeDensity: 0.40,
            contrast: 0.38,
            blackFloorLift: -0.006,
            highlightRollOff: 0.18,
            shadowToe: 0.16,
            baseSaturation: 0.98,
            midtoneSaturationBoost: 0.20,
            shadowTint: SIMD3<Float>(-0.006, 0.003, 0.010),
            highlightTint: SIMD3<Float>(0.016, 0.008, -0.010),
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
