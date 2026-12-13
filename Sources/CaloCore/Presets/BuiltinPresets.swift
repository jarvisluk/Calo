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
    public static let appleNaturalID = UUID(uuidString: "10000000-0000-0000-0000-000000000008")!
    public static let appleAutoEnhanceID = UUID(uuidString: "10000000-0000-0000-0000-000000000009")!
    public static let appleRichContrastID = UUID(uuidString: "10000000-0000-0000-0000-00000000000A")!
    public static let appleNeutralMonoID = UUID(uuidString: "10000000-0000-0000-0000-00000000000B")!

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

    public static var appleNatural: FilmPreset {
        FilmPreset(
            id: appleNaturalID,
            name: "Apple Natural",
            subtitle: CoreL10n.tr("preset.apple_natural.subtitle"),
            inspiration: .apple,
            isBuiltIn: true,
            recipe: FilmRecipe(pipeline: .appleNatural, appleFusionStrength: 0.60)
        )
    }

    public static var appleAutoEnhance: FilmPreset {
        FilmPreset(
            id: appleAutoEnhanceID,
            name: "Apple Auto",
            subtitle: CoreL10n.tr("preset.apple_auto_enhance.subtitle"),
            inspiration: .apple,
            isBuiltIn: true,
            recipe: FilmRecipe(pipeline: .appleAutoEnhance, appleFusionStrength: 0.70)
        )
    }

    public static var appleRichContrast: FilmPreset {
        FilmPreset(
            id: appleRichContrastID,
            name: "Apple Contrast",
            subtitle: CoreL10n.tr("preset.apple_rich_contrast.subtitle"),
            inspiration: .apple,
            isBuiltIn: true,
            recipe: FilmRecipe(pipeline: .appleRichContrast, appleFusionStrength: 0.65)
        )
    }

    public static var appleNeutralMono: FilmPreset {
        FilmPreset(
            id: appleNeutralMonoID,
            name: "Apple Mono",
            subtitle: CoreL10n.tr("preset.apple_neutral_mono.subtitle"),
            inspiration: .apple,
            isBuiltIn: true,
            recipe: FilmRecipe(
                pipeline: .appleNeutralMono,
                baseSaturation: 0.0,
                isMonochrome: true,
                monoChannelWeights: SIMD3<Float>(0.22897456, 0.69173852, 0.07928691),
                appleFusionStrength: 0.60
            )
        )
    }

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

    public static var applePresets: [FilmPreset] {
        [
            appleNatural,
            appleAutoEnhance,
            appleRichContrast,
            appleNeutralMono
        ]
    }

    public static var filmPresets: [FilmPreset] {
        applePresets + [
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
