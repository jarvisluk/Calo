import Foundation
import simd

public enum LUTColorSpace: String, Codable, Sendable {
    case displayP3
    case sRGB
}

public enum CubeLUTGenerator {
    public static let defaultDimension: Int = 33
    public static let previewDimension: Int = 17

    private static let srgbLumaWeights = SIMD3<Float>(0.21263901, 0.71516868, 0.07219232)
    private static let p3LumaWeights   = SIMD3<Float>(0.22897456, 0.69173852, 0.07928691)

    private static let m1SRGB_R = SIMD3<Float>(0.4122214708, 0.5363325363, 0.0514459929)
    private static let m1SRGB_G = SIMD3<Float>(0.2119034982, 0.6806995451, 0.1073969566)
    private static let m1SRGB_B = SIMD3<Float>(0.0883024619, 0.2817188376, 0.6299787005)

    private static let m1SRGBInv_R = SIMD3<Float>( 4.0767416621, -3.3077115913,  0.2309699292)
    private static let m1SRGBInv_G = SIMD3<Float>(-1.2684380046,  2.6097574011, -0.3413193965)
    private static let m1SRGBInv_B = SIMD3<Float>(-0.0041960863, -0.7034186147,  1.7076147010)

    private static let m1P3_R = SIMD3<Float>(0.4813798544, 0.4621183697, 0.0565017758)
    private static let m1P3_G = SIMD3<Float>(0.2288319449, 0.6532168128, 0.1179512422)
    private static let m1P3_B = SIMD3<Float>(0.0839457557, 0.2241652689, 0.6918889754)

    private static let m1P3Inv_R = SIMD3<Float>( 3.1277689867, -2.2571357955,  0.1293668086)
    private static let m1P3Inv_G = SIMD3<Float>(-1.0910090474,  2.4133317583, -0.3223227107)
    private static let m1P3Inv_B = SIMD3<Float>(-0.0260108132, -0.5080413257,  1.5340521389)

    private static let m2_L = SIMD3<Float>(0.2104542553,  0.7936177850, -0.0040720468)
    private static let m2_a = SIMD3<Float>(1.9779984951, -2.4285922050,  0.4505937099)
    private static let m2_b = SIMD3<Float>(0.0259040371,  0.7827717662, -0.8086757660)

    private static let m2Inv_l = SIMD3<Float>(1.0,  0.3963377774,  0.2158037573)
    private static let m2Inv_m = SIMD3<Float>(1.0, -0.1055613458, -0.0638541728)
    private static let m2Inv_s = SIMD3<Float>(1.0, -0.0894841775, -1.2914855480)

    internal static let redHueCenter: Float   =  0.5054
    internal static let greenHueCenter: Float =  2.5420
    internal static let blueHueCenter: Float  = -1.6746
    private static let hueLobeHalfWidth: Float = 1.32

    internal static let skinHueCenter: Float   = 0.9163
    private static let skinHueHalfWidth: Float = 0.3665

    @inline(__always)
    internal static func decodeTransferScalar(_ v: Float) -> Float {
        let x = max(0.0, v)
        return x <= 0.04045 ? (x / 12.92) : powf((x + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    internal static func encodeTransferScalar(_ v: Float) -> Float {
        let x = max(0.0, min(1.0, v))
        return x <= 0.0031308 ? (12.92 * x) : (1.055 * powf(x, 1.0 / 2.4) - 0.055)
    }

    @inline(__always)
    public static func srgbToLinear(_ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(decodeTransferScalar(c.x), decodeTransferScalar(c.y), decodeTransferScalar(c.z))
    }

    @inline(__always)
    public static func linearToSRGB(_ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(encodeTransferScalar(c.x), encodeTransferScalar(c.y), encodeTransferScalar(c.z))
    }

    @inline(__always)
    internal static func linearToOKLab(_ rgb: SIMD3<Float>, space: LUTColorSpace) -> SIMD3<Float> {
        let l: Float
        let m: Float
        let s: Float
        switch space {
        case .displayP3:
            l = max(0.0, simd_dot(m1P3_R, rgb))
            m = max(0.0, simd_dot(m1P3_G, rgb))
            s = max(0.0, simd_dot(m1P3_B, rgb))
        case .sRGB:
            l = max(0.0, simd_dot(m1SRGB_R, rgb))
            m = max(0.0, simd_dot(m1SRGB_G, rgb))
            s = max(0.0, simd_dot(m1SRGB_B, rgb))
        }
        let lmsCbrt = SIMD3<Float>(cbrtf(l), cbrtf(m), cbrtf(s))
        return SIMD3<Float>(
            simd_dot(m2_L, lmsCbrt),
            simd_dot(m2_a, lmsCbrt),
            simd_dot(m2_b, lmsCbrt)
        )
    }

    @inline(__always)
    internal static func oklabToLinear(_ lab: SIMD3<Float>, space: LUTColorSpace) -> SIMD3<Float> {
        let l_ = simd_dot(m2Inv_l, lab)
        let m_ = simd_dot(m2Inv_m, lab)
        let s_ = simd_dot(m2Inv_s, lab)
        let lms = SIMD3<Float>(l_ * l_ * l_, m_ * m_ * m_, s_ * s_ * s_)
        switch space {
        case .displayP3:
            return SIMD3<Float>(
                simd_dot(m1P3Inv_R, lms),
                simd_dot(m1P3Inv_G, lms),
                simd_dot(m1P3Inv_B, lms)
            )
        case .sRGB:
            return SIMD3<Float>(
                simd_dot(m1SRGBInv_R, lms),
                simd_dot(m1SRGBInv_G, lms),
                simd_dot(m1SRGBInv_B, lms)
            )
        }
    }

    @inline(__always)
    internal static func oklabToGamutMappedLinear(_ lab: SIMD3<Float>, space: LUTColorSpace) -> SIMD3<Float> {
        let clampedL = min(1.0, max(0.0, lab.x))
        let candidate = SIMD3<Float>(clampedL, lab.y, lab.z)
        let direct = oklabToLinear(candidate, space: space)
        let minDirect = min(direct.x, min(direct.y, direct.z))
        let maxDirect = max(direct.x, max(direct.y, direct.z))
        if minDirect >= 0.0 && maxDirect <= 1.0 {
            return direct
        }

        var lo: Float = 0.0
        var hi: Float = 1.0
        var best = SIMD3<Float>(repeating: clampedL * clampedL * clampedL)
        for _ in 0..<10 {
            let mid = (lo + hi) * 0.5
            let trial = oklabToLinear(SIMD3<Float>(clampedL, lab.y * mid, lab.z * mid), space: space)
            let mn = min(trial.x, min(trial.y, trial.z))
            let mx = max(trial.x, max(trial.y, trial.z))
            if mn >= -1e-5 && mx <= 1.0 + 1e-5 {
                lo = mid
                best = trial
            } else {
                hi = mid
            }
        }
        return simd_clamp(best, .zero, SIMD3<Float>(repeating: 1.0))
    }

    internal struct CompiledRecipe {
        let pipeline: FilmColorPipeline
        let space: LUTColorSpace
        let lumaWeights: SIMD3<Float>
        let exposureGain: Float
        let wbGain: SIMD3<Float>
        let hasWB: Bool
        let matrix: ColorMatrix3x3
        let hasMatrix: Bool
        let redHueShift: Float
        let greenHueShift: Float
        let blueHueShift: Float
        let hasHueShift: Bool
        let dirCouplerPurity: Float
        let colorChromeDensity: Float
        let highlightRollOff: Float
        let contrast: Float
        let shadowToe: Float
        let whitePoint: Float
        let blackFloorLift: Float
        let baseSaturation: Float
        let midtoneSaturationBoost: Float
        let shadowTintAB: SIMD2<Float>
        let highlightTintAB: SIMD2<Float>
        let splitBalance: Float
        let hasSplitTone: Bool
        let isMonochrome: Bool
        let monoWeights: SIMD3<Float>
        let appleFusionStrength: Float

        init(recipe: FilmRecipe, space: LUTColorSpace) {
            self.pipeline = recipe.pipeline
            self.space = space
            let lw = (space == .displayP3) ? p3LumaWeights : srgbLumaWeights
            self.lumaWeights = lw
            self.exposureGain = exp2(min(2.0, max(-2.0, recipe.exposureEV)))

            let hasWB = abs(recipe.wbTemperatureShift) > 1e-4 || abs(recipe.wbTintShift) > 1e-4
            self.hasWB = hasWB
            if hasWB {
                let t = min(1.0, max(-1.0, recipe.wbTemperatureShift))
                let g = min(1.0, max(-1.0, recipe.wbTintShift))
                let raw = SIMD3<Float>(
                    exp2(t * 0.26 + g * 0.08),
                    exp2(-g * 0.14),
                    exp2(-t * 0.26 + g * 0.08)
                )
                let norm = max(1e-4, simd_dot(raw, lw))
                self.wbGain = raw / norm
            } else {
                self.wbGain = SIMD3<Float>(repeating: 1.0)
            }

            let normM = recipe.colorMatrix.rowNormalized
            self.matrix = normM
            self.hasMatrix = (normM != .identity)

            self.redHueShift = min(1.0, max(-1.0, recipe.redHueShift))
            self.greenHueShift = min(1.0, max(-1.0, recipe.greenHueShift))
            self.blueHueShift = min(1.0, max(-1.0, recipe.blueHueShift))
            self.hasHueShift = abs(redHueShift) > 1e-4 || abs(greenHueShift) > 1e-4 || abs(blueHueShift) > 1e-4

            self.dirCouplerPurity = min(1.0, max(0.0, recipe.dirCouplerPurity))
            self.colorChromeDensity = min(1.0, max(0.0, recipe.colorChromeDensity))
            self.highlightRollOff = min(1.0, max(-0.85, recipe.highlightRollOff))
            self.contrast = min(0.95, max(-0.80, recipe.contrast))
            self.shadowToe = min(0.60, max(-0.60, recipe.shadowToe))
            self.whitePoint = min(0.25, max(-0.25, recipe.whitePoint))
            self.blackFloorLift = min(0.12, max(-0.12, recipe.blackFloorLift))
            self.baseSaturation = min(1.60, max(0.0, recipe.baseSaturation))
            self.midtoneSaturationBoost = min(0.85, max(-0.50, recipe.midtoneSaturationBoost))

            func rgbTintToOKLabAB(_ tint: SIMD3<Float>) -> SIMD2<Float> {
                guard simd_length(tint) > 1e-5 else { return .zero }
                let baseMid = SIMD3<Float>(repeating: 0.5)
                let shifted = simd_clamp(baseMid + tint, .zero, SIMD3<Float>(repeating: 1.0))
                let labBase = CubeLUTGenerator.linearToOKLab(CubeLUTGenerator.srgbToLinear(baseMid), space: space)
                let labShift = CubeLUTGenerator.linearToOKLab(CubeLUTGenerator.srgbToLinear(shifted), space: space)
                return SIMD2<Float>(labShift.y - labBase.y, labShift.z - labBase.z)
            }

            self.shadowTintAB = rgbTintToOKLabAB(recipe.shadowTint)
            self.highlightTintAB = rgbTintToOKLabAB(recipe.highlightTint)
            self.splitBalance = min(0.85, max(0.15, recipe.splitBalance))
            self.hasSplitTone = simd_length(shadowTintAB) > 1e-5 || simd_length(highlightTintAB) > 1e-5

            self.isMonochrome = recipe.isMonochrome || recipe.pipeline.isInherentMonochrome
            let wSum = max(1e-4, recipe.monoChannelWeights.x + recipe.monoChannelWeights.y + recipe.monoChannelWeights.z)
            self.monoWeights = simd_max(.zero, recipe.monoChannelWeights) / wSum
            self.appleFusionStrength = min(1.0, max(0.0, recipe.appleFusionStrength))
        }
    }

    @inline(__always)
    internal static func applyExposureAndWB(_ input: SIMD3<Float>, compiled c: CompiledRecipe) -> SIMD3<Float> {
        var linear = input
        if abs(c.exposureGain - 1.0) > 1e-4 {
            linear *= c.exposureGain
        }
        if c.hasWB {
            linear *= c.wbGain
        }
        return linear
    }

    @inline(__always)
    internal static func applyColorMatrix(_ linear: SIMD3<Float>, compiled c: CompiledRecipe) -> SIMD3<Float> {
        guard c.hasMatrix else { return linear }
        let mapped = c.matrix.applyNormalized(to: linear)
        let minCh = min(mapped.x, min(mapped.y, mapped.z))
        if minCh < 0.0 {
            let y = max(0.0, simd_dot(mapped, c.lumaWeights))
            if y > 1e-6 {
                let blend = y / (y - minCh)
                return SIMD3<Float>(repeating: y) + (mapped - SIMD3<Float>(repeating: y)) * blend
            } else {
                return .zero
            }
        }
        return mapped
    }

    @inline(__always)
    internal static func applyLinearHighlightProtection(
        _ input: SIMD3<Float>,
        compiled c: CompiledRecipe,
        threshold t0: Float = 0.55
    ) -> SIMD3<Float> {
        var linear = input
        let maxLin = max(linear.x, max(linear.y, linear.z))
        if c.highlightRollOff > 1e-4 && maxLin > t0 {
            let u = maxLin - t0
            let k = c.highlightRollOff * 1.45
            let compressedMax = t0 + u / (1.0 + k * u)
            linear *= (compressedMax / maxLin)

            let desat = smoothstep(t0 + 0.20, t0 + 0.80, maxLin) * c.highlightRollOff * 0.28
            let lumaHi = simd_dot(linear, c.lumaWeights)
            linear = linear + (SIMD3<Float>(repeating: lumaHi) - linear) * desat
        }

        let postMax = max(linear.x, max(linear.y, linear.z))
        if (c.exposureGain > 1.0001 || c.hasWB) && postMax > 0.94 {
            let head: Float = 0.06
            let u = (postMax - 0.94) / head
            let softMax = 0.94 + head * (u / sqrtf(1.0 + u * u))
            linear *= (softMax / postMax)
        } else if postMax > 1.0 {
            linear *= (1.0 / postMax)
        }
        return linear
    }

    @inline(__always)
    internal static func evaluateMonochromeLinear(_ linear: SIMD3<Float>, compiled c: CompiledRecipe) -> SIMD3<Float> {
        let linMono = min(1.0, max(0.0, simd_dot(linear, c.monoWeights)))
        let percL = encodeTransferScalar(linMono)
        let mapped = applyMonotonicToneCurve(
            percL,
            contrast: c.contrast,
            shadowToe: c.shadowToe,
            highlightAdjust: -c.highlightRollOff,
            whitePoint: c.whitePoint,
            blackFloorLift: c.blackFloorLift
        )
        return SIMD3<Float>(repeating: mapped)
    }

    @inline(__always)
    internal static func skinToneProtectionWeight(hue h: Float, chroma: Float, L: Float? = nil) -> Float {
        guard chroma > 0.015 else { return 0.0 }
        var diff = h - skinHueCenter
        let twoPi: Float = 2.0 * .pi
        while diff > .pi { diff -= twoPi }
        while diff < -.pi { diff += twoPi }
        let absDiff = abs(diff)
        guard absDiff < skinHueHalfWidth else { return 0.0 }
        let c = cosf((absDiff / skinHueHalfWidth) * (.pi * 0.5))
        let hueW = c * c
        let chromaW = smoothstep(0.015, 0.045, chroma) * (1.0 - smoothstep(0.125, 0.185, chroma))
        guard chromaW > 1e-4 else { return 0.0 }
        if let L {
            let lumaW = smoothstep(0.22, 0.42, L)
            return hueW * chromaW * lumaW
        }
        return hueW * chromaW
    }

    @inline(__always)
    internal static func applyPrimaryHueShifts(
        a: Float,
        b: Float,
        chroma: Float,
        compiled c: CompiledRecipe
    ) -> (Float, Float) {
        guard c.hasHueShift && chroma > 1e-5 else { return (a, b) }
        let h = atan2f(b, a)
        let wR = raisedCosineHueWeight(h, center: redHueCenter)
        let wG = raisedCosineHueWeight(h, center: greenHueCenter)
        let wB = raisedCosineHueWeight(h, center: blueHueCenter)
        let skinDamp = 1.0 - 0.62 * skinToneProtectionWeight(hue: h, chroma: chroma)
        let deltaH = (c.redHueShift * wR - c.greenHueShift * wG - c.blueHueShift * wB) * 0.34 * skinDamp
        guard abs(deltaH) > 1e-5 else { return (a, b) }
        let cosD = cosf(deltaH)
        let sinD = sinf(deltaH)
        return (a * cosD - b * sinD, a * sinD + b * cosD)
    }

    @inline(__always)
    internal static func applyDIRPurity(
        a: Float,
        b: Float,
        chroma: Float,
        compiled c: CompiledRecipe
    ) -> (Float, Float, Float) {
        guard c.dirCouplerPurity > 1e-4 && chroma > 1e-5 else { return (a, b, chroma) }
        let boost = 1.0 + c.dirCouplerPurity * 0.38 * expf(-chroma * 5.0)
        return (a * boost, b * boost, chroma * boost)
    }

    @inline(__always)
    internal static func applyColorChromeDensity(
        L: Float,
        a: Float,
        b: Float,
        chroma: Float,
        compiled c: CompiledRecipe
    ) -> Float {
        guard c.colorChromeDensity > 1e-4 && chroma > 0.03 else { return L }
        let h = atan2f(b, a)
        let rbEmphasis = max(raisedCosineHueWeight(h, center: redHueCenter),
                             raisedCosineHueWeight(h, center: blueHueCenter))
        let chromaWeight = smoothstep(0.04, 0.24, chroma)
        let skinDamp = 1.0 - 0.78 * skinToneProtectionWeight(hue: h, chroma: chroma, L: L)
        let darken = 1.0 - c.colorChromeDensity * 0.18 * chromaWeight * (0.60 + 0.40 * rbEmphasis) * skinDamp
        return L * max(0.74, darken)
    }

    @inline(__always)
    internal static func applySplitToning(
        a: Float,
        b: Float,
        mappedPercL: Float,
        compiled c: CompiledRecipe
    ) -> (Float, Float) {
        guard c.hasSplitTone else { return (a, b) }
        let shadowWeight = (1.0 - smoothstep(0.0, c.splitBalance, mappedPercL)) * smoothstep(0.04, 0.22, mappedPercL)
        let highlightWeight = smoothstep(c.splitBalance, 1.0, mappedPercL) * (1.0 - smoothstep(0.86, 1.0, mappedPercL))
        return (
            a + c.shadowTintAB.x * shadowWeight + c.highlightTintAB.x * highlightWeight,
            b + c.shadowTintAB.y * shadowWeight + c.highlightTintAB.y * highlightWeight
        )
    }

    @inline(__always)
    internal static func finalizeInOKLab(_ linear: SIMD3<Float>, compiled c: CompiledRecipe) -> SIMD3<Float> {
        var lab = linearToOKLab(simd_max(.zero, linear), space: c.space)
        var L = min(1.0, max(0.0, lab.x))
        var a = lab.y
        var b = lab.z
        var chroma = hypotf(a, b)

        (a, b) = applyPrimaryHueShifts(a: a, b: b, chroma: chroma, compiled: c)
        (a, b, chroma) = applyDIRPurity(a: a, b: b, chroma: chroma, compiled: c)
        L = applyColorChromeDensity(L: L, a: a, b: b, chroma: chroma, compiled: c)

        let linL = L * L * L
        let percL = encodeTransferScalar(linL)
        let mappedPercL = applyMonotonicToneCurve(
            percL,
            contrast: c.contrast,
            shadowToe: c.shadowToe,
            highlightAdjust: -c.highlightRollOff,
            whitePoint: c.whitePoint,
            blackFloorLift: c.blackFloorLift
        )
        let mappedL = cbrtf(max(0.0, decodeTransferScalar(mappedPercL)))

        let shadowChromaGuard = smoothstep(0.03, 0.18, percL)
        let lumaRatio = min(1.16, max(0.86, (mappedL + 0.08) / (L + 0.08)))
        let toneChromaFactor = 1.0 + (lumaRatio - 1.0) * shadowChromaGuard
        let highlightDesat = 1.0 - 0.24 * smoothstep(0.84, 1.0, mappedPercL)

        let midtoneBell = 4.0 * mappedPercL * (1.0 - mappedPercL)
        let effectiveSat = max(0.0, c.baseSaturation * (1.0 + c.midtoneSaturationBoost * midtoneBell))
        let totalChromaScale = effectiveSat * toneChromaFactor * highlightDesat
        a *= totalChromaScale
        b *= totalChromaScale

        (a, b) = applySplitToning(a: a, b: b, mappedPercL: mappedPercL, compiled: c)
        lab = SIMD3<Float>(mappedL, a, b)

        let mappedLinear = oklabToGamutMappedLinear(lab, space: c.space)
        return linearToSRGB(mappedLinear)
    }

    @inline(__always)
    public static func evaluateColor(
        srgb input: SIMD3<Float>,
        recipe: FilmRecipe,
        colorSpace: LUTColorSpace = .displayP3
    ) -> SIMD3<Float> {
        let compiled = CompiledRecipe(recipe: recipe, space: colorSpace)
        return evaluateColor(encoded: input, compiled: compiled)
    }

    @inline(__always)
    private static func evaluateColor(encoded input: SIMD3<Float>, compiled c: CompiledRecipe) -> SIMD3<Float> {
        switch c.pipeline {
        case .standard:
            return StandardOKLabPipeline.evaluate(encoded: input, compiled: c)
        case .appleNatural, .appleAutoEnhance, .appleRichContrast, .appleNeutralMono:
            return AppleNativePipeline.evaluateLUT(encoded: input, compiled: c)
        case .ricohPositive:
            return RicohGRPipelines.evaluatePositive(encoded: input, compiled: c)
        case .ricohNegative:
            return RicohGRPipelines.evaluateNegative(encoded: input, compiled: c)
        case .ricohHiBW:
            return RicohGRPipelines.evaluateHiContrastBW(encoded: input, compiled: c)
        case .fujiClassicChrome:
            return FujifilmPipelines.evaluateClassicChrome(encoded: input, compiled: c)
        case .fujiClassicNeg:
            return FujifilmPipelines.evaluateClassicNeg(encoded: input, compiled: c)
        case .kodakPortraRA4:
            return KodakPipelines.evaluatePortraRA4(encoded: input, compiled: c)
        case .kodakKodachromeK14:
            return KodakPipelines.evaluateKodachromeK14(encoded: input, compiled: c)
        }
    }

    @inline(__always)
    public static func applyMonotonicToneCurve(
        _ xInput: Float,
        contrast: Float,
        shadowToe: Float,
        highlightAdjust: Float = 0.0,
        whitePoint: Float = 0.0,
        blackFloorLift: Float
    ) -> Float {
        let x = min(1.0, max(0.0, xInput))

        let c = min(0.95, max(-0.80, contrast))
        let p = exp2(c * 0.78)
        let sCurve: Float
        if x <= 0.5 {
            sCurve = 0.5 * powf(2.0 * x, p)
        } else {
            sCurve = 1.0 - 0.5 * powf(2.0 * (1.0 - x), p)
        }
        var y = 0.08 * x + 0.92 * sCurve

        if abs(shadowToe) > 1e-4 && y > 1e-6 && y < 1.0 - 1e-6 {
            let k = min(0.60, max(-0.60, shadowToe)) * 0.34
            let oneMinusY = 1.0 - y
            let exponent = 1.0 + k * oneMinusY * oneMinusY
            y = powf(y, exponent)
        }

        if abs(highlightAdjust) > 1e-4 && y > 1e-6 && y < 1.0 - 1e-6 {
            let clampedH = min(0.85, max(-0.85, highlightAdjust))
            let h = clampedH >= 0 ? (clampedH * 0.65) : (clampedH * 0.28)
            let oneMinusY = 1.0 - y
            y = 1.0 - powf(oneMinusY, 1.0 + h * y * y)
        }

        let wp = min(0.25, max(-0.25, whitePoint))
        if wp > 1e-5 {
            let boosted = y * (1.0 + wp * 0.85)
            if boosted > 0.78 {
                let over = boosted - 0.78
                y = 0.78 + 0.22 * tanhf(over / 0.22)
            } else {
                y = boosted
            }
        } else if wp < -1e-5 {
            let drop = min(0.12, (-wp) * 0.48)
            y = y - drop * powf(y, 2.5)
        }

        let floorVal = min(0.12, max(-0.12, blackFloorLift))
        if floorVal > 1e-5 {
            y = floorVal + y * (1.0 - floorVal)
        } else if floorVal < -1e-5 {
            let depth = -floorVal
            let oneMinusY = 1.0 - y
            let d = min(0.60, depth * 5.0)
            y = y * (1.0 - d * powf(oneMinusY, 2.4))
        }

        return min(1.0, max(0.0, y))
    }

    @inline(__always)
    internal static func raisedCosineHueWeight(_ angle: Float, center: Float) -> Float {
        var diff = angle - center
        let twoPi: Float = 2.0 * .pi
        while diff > .pi { diff -= twoPi }
        while diff < -.pi { diff += twoPi }
        let absDiff = abs(diff)
        guard absDiff < hueLobeHalfWidth else { return 0.0 }
        let c = cosf((absDiff / hueLobeHalfWidth) * (.pi * 0.5))
        return c * c
    }

    @inline(__always)
    internal static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let denom = max(1e-5, edge1 - edge0)
        let t = min(1.0, max(0.0, (x - edge0) / denom))
        return t * t * (3.0 - 2.0 * t)
    }

    public static func bakeCoreImageCubeData(
        recipe: FilmRecipe,
        dimension: Int = defaultDimension,
        colorSpace: LUTColorSpace = .displayP3
    ) -> Data {
        let n = max(8, dimension)
        let totalFloats = n * n * n * 4
        var buffer = [Float](repeating: 1.0, count: totalFloats)
        let scale = 1.0 / Float(n - 1)
        let compiled = CompiledRecipe(recipe: recipe, space: colorSpace)

        var offset = 0
        for bIndex in 0..<n {
            let b = Float(bIndex) * scale
            for gIndex in 0..<n {
                let g = Float(gIndex) * scale
                for rIndex in 0..<n {
                    let r = Float(rIndex) * scale
                    let mapped = evaluateColor(encoded: SIMD3<Float>(r, g, b), compiled: compiled)
                    buffer[offset]     = mapped.x
                    buffer[offset + 1] = mapped.y
                    buffer[offset + 2] = mapped.z
                    buffer[offset + 3] = 1.0
                    offset += 4
                }
            }
        }

        return buffer.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    public static func exportAdobeCubeString(
        title: String,
        recipe: FilmRecipe,
        dimension: Int = defaultDimension,
        colorSpace: LUTColorSpace = .sRGB
    ) -> String {
        let n = max(8, dimension)
        let scale = 1.0 / Float(n - 1)
        let sanitizedTitle = title.replacingOccurrences(of: "\"", with: "'")
        let compiled = CompiledRecipe(recipe: recipe, space: colorSpace)

        var lines: [String] = []
        lines.reserveCapacity(n * n * n + 10)
        lines.append("# Generated by Calo Multi-Pipeline Color Engine (\(colorSpace.rawValue))")
        lines.append("# Pipeline: \(recipe.pipeline.asciiIdentifier)")
        lines.append("TITLE \"\(sanitizedTitle)\"")
        lines.append("LUT_3D_SIZE \(n)")
        lines.append("DOMAIN_MIN 0.0 0.0 0.0")
        lines.append("DOMAIN_MAX 1.0 1.0 1.0")

        for bIndex in 0..<n {
            let b = Float(bIndex) * scale
            for gIndex in 0..<n {
                let g = Float(gIndex) * scale
                for rIndex in 0..<n {
                    let r = Float(rIndex) * scale
                    let mapped = evaluateColor(encoded: SIMD3<Float>(r, g, b), compiled: compiled)
                    lines.append(String(format: "%.6f %.6f %.6f", mapped.x, mapped.y, mapped.z))
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
