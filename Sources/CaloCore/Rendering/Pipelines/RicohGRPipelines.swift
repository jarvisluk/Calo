import Foundation
import simd

internal enum RicohGRPipelines {
    @inline(__always)
    static func evaluatePositive(encoded input: SIMD3<Float>, compiled c: CubeLUTGenerator.CompiledRecipe) -> SIMD3<Float> {
        var linear = CubeLUTGenerator.srgbToLinear(simd_clamp(input, .zero, SIMD3<Float>(repeating: 1.0)))
        linear = CubeLUTGenerator.applyExposureAndWB(linear, compiled: c)
        linear = CubeLUTGenerator.applyLinearHighlightProtection(linear, compiled: c, threshold: 0.58)

        if c.isMonochrome {
            return CubeLUTGenerator.evaluateMonochromeLinear(linear, compiled: c)
        }

        let yLin = max(0.0, simd_dot(linear, c.lumaWeights))
        let yPerc = CubeLUTGenerator.encodeTransferScalar(min(1.0, yLin))
        let yEmpirical = min(1.0, max(0.0, EmpiricalFilmData.ricohGR3PositiveLuma.evaluate(yPerc)))
        let yTonedPerc = CubeLUTGenerator.applyMonotonicToneCurve(
            yEmpirical,
            contrast: c.contrast,
            shadowToe: c.shadowToe,
            highlightAdjust: -c.highlightRollOff,
            whitePoint: c.whitePoint,
            blackFloorLift: c.blackFloorLift
        )
        let yTonedLin = CubeLUTGenerator.decodeTransferScalar(yTonedPerc)

        if yLin > 1e-5 {
            var reconstructed = linear * (yTonedLin / yLin)
            let mx = max(reconstructed.x, max(reconstructed.y, reconstructed.z))
            if mx > 1.0 {
                let targetY = min(1.0, yTonedLin)
                let denom = max(1e-5, mx - targetY)
                let blend = min(1.0, max(0.0, (1.0 - targetY) / denom))
                reconstructed = SIMD3<Float>(repeating: targetY) + (reconstructed - SIMD3<Float>(repeating: targetY)) * blend
            }
            linear = simd_max(.zero, reconstructed)
        } else {
            linear = SIMD3<Float>(repeating: yTonedLin)
        }

        linear = CubeLUTGenerator.applyColorMatrix(linear, compiled: c)

        var lab = CubeLUTGenerator.linearToOKLab(simd_max(.zero, linear), space: c.space)
        var L = min(1.0, max(0.0, lab.x))
        var a = lab.y
        var b = lab.z
        var chroma = hypotf(a, b)

        (a, b) = CubeLUTGenerator.applyPrimaryHueShifts(a: a, b: b, chroma: chroma, compiled: c)
        (a, b, chroma) = CubeLUTGenerator.applyDIRPurity(a: a, b: b, chroma: chroma, compiled: c)
        L = CubeLUTGenerator.applyColorChromeDensity(L: L, a: a, b: b, chroma: chroma, compiled: c)

        let p = CubeLUTGenerator.encodeTransferScalar(L * L * L)
        let empiricalSatGain = EmpiricalFilmData.ricohGR3PositiveSatEnvelope.evaluate(p)
        let midBell = 4.0 * p * (1.0 - p)
        let effectiveSat = max(0.0, c.baseSaturation * empiricalSatGain * (1.0 + c.midtoneSaturationBoost * midBell))
        let highlightDesat = 1.0 - 0.18 * CubeLUTGenerator.smoothstep(0.84, 1.0, p)
        let chromaScale = effectiveSat * highlightDesat
        a *= chromaScale
        b *= chromaScale

        (a, b) = CubeLUTGenerator.applySplitToning(a: a, b: b, mappedPercL: p, compiled: c)
        lab = SIMD3<Float>(L, a, b)

        let mappedLinear = CubeLUTGenerator.oklabToGamutMappedLinear(lab, space: c.space)
        return CubeLUTGenerator.linearToSRGB(mappedLinear)
    }

    @inline(__always)
    static func evaluateNegative(encoded input: SIMD3<Float>, compiled c: CubeLUTGenerator.CompiledRecipe) -> SIMD3<Float> {
        var linear = CubeLUTGenerator.srgbToLinear(simd_clamp(input, .zero, SIMD3<Float>(repeating: 1.0)))
        linear = CubeLUTGenerator.applyExposureAndWB(linear, compiled: c)
        linear = CubeLUTGenerator.applyLinearHighlightProtection(linear, compiled: c, threshold: 0.48)

        if c.isMonochrome {
            return CubeLUTGenerator.evaluateMonochromeLinear(linear, compiled: c)
        }

        let yLin = max(0.0, simd_dot(linear, c.lumaWeights))
        let yPerc = CubeLUTGenerator.encodeTransferScalar(min(1.0, yLin))
        let yEmpirical = min(1.0, max(0.0, EmpiricalFilmData.ricohGR3NegativeLuma.evaluate(yPerc)))
        let yTonedPerc = CubeLUTGenerator.applyMonotonicToneCurve(
            yEmpirical,
            contrast: c.contrast,
            shadowToe: c.shadowToe,
            highlightAdjust: -c.highlightRollOff,
            whitePoint: c.whitePoint,
            blackFloorLift: c.blackFloorLift
        )
        let yTonedLin = CubeLUTGenerator.decodeTransferScalar(yTonedPerc)

        if yLin > 1e-5 {
            var reconstructed = linear * (yTonedLin / yLin)
            let mx = max(reconstructed.x, max(reconstructed.y, reconstructed.z))
            if mx > 1.0 {
                let targetY = min(1.0, yTonedLin)
                let denom = max(1e-5, mx - targetY)
                let blend = min(1.0, max(0.0, (1.0 - targetY) / denom))
                reconstructed = SIMD3<Float>(repeating: targetY) + (reconstructed - SIMD3<Float>(repeating: targetY)) * blend
            }
            let airyBlend = 0.08 * CubeLUTGenerator.smoothstep(0.74, 0.98, yTonedPerc)
            linear = reconstructed + (SIMD3<Float>(repeating: yTonedLin) - reconstructed) * airyBlend
            linear = simd_max(.zero, linear)
        } else {
            linear = SIMD3<Float>(repeating: yTonedLin)
        }

        linear = CubeLUTGenerator.applyColorMatrix(linear, compiled: c)

        var lab = CubeLUTGenerator.linearToOKLab(simd_max(.zero, linear), space: c.space)
        var L = min(1.0, max(0.0, lab.x))
        var a = lab.y
        var b = lab.z
        var chroma = hypotf(a, b)

        (a, b) = CubeLUTGenerator.applyPrimaryHueShifts(a: a, b: b, chroma: chroma, compiled: c)
        (a, b, chroma) = CubeLUTGenerator.applyDIRPurity(a: a, b: b, chroma: chroma, compiled: c)
        L = CubeLUTGenerator.applyColorChromeDensity(L: L, a: a, b: b, chroma: chroma, compiled: c)

        let p = CubeLUTGenerator.encodeTransferScalar(L * L * L)
        let empiricalSatGain = EmpiricalFilmData.ricohGR3NegativeSatEnvelope.evaluate(p)
        let midBell = 4.0 * p * (1.0 - p)
        let effectiveSat = max(0.0, c.baseSaturation * empiricalSatGain * (1.0 + c.midtoneSaturationBoost * midBell))
        a *= effectiveSat
        b *= effectiveSat

        let postChroma = hypotf(a, b)
        if postChroma > 1e-5 {
            let softCeiling: Float = 0.25
            let compressed = softCeiling * tanhf(postChroma / softCeiling)
            let s = compressed / postChroma
            a *= s
            b *= s
        }

        (a, b) = CubeLUTGenerator.applySplitToning(a: a, b: b, mappedPercL: p, compiled: c)
        lab = SIMD3<Float>(L, a, b)

        let mappedLinear = CubeLUTGenerator.oklabToGamutMappedLinear(lab, space: c.space)
        return CubeLUTGenerator.linearToSRGB(mappedLinear)
    }

    @inline(__always)
    static func evaluateHiContrastBW(encoded input: SIMD3<Float>, compiled c: CubeLUTGenerator.CompiledRecipe) -> SIMD3<Float> {
        var linear = CubeLUTGenerator.srgbToLinear(simd_clamp(input, .zero, SIMD3<Float>(repeating: 1.0)))
        linear = CubeLUTGenerator.applyExposureAndWB(linear, compiled: c)
        linear = CubeLUTGenerator.applyLinearHighlightProtection(linear, compiled: c, threshold: 0.62)

        let filteredE = min(1.0, max(0.0, simd_dot(linear, c.monoWeights)))
        let filteredPerc = CubeLUTGenerator.encodeTransferScalar(filteredE)

        let grBWTone = min(1.0, max(0.0, EmpiricalFilmData.ricohGR3HiBWLuma.evaluate(filteredPerc)))

        let mapped = CubeLUTGenerator.applyMonotonicToneCurve(
            grBWTone,
            contrast: c.contrast,
            shadowToe: c.shadowToe,
            highlightAdjust: -c.highlightRollOff,
            whitePoint: c.whitePoint,
            blackFloorLift: c.blackFloorLift
        )

        guard c.hasSplitTone else {
            return SIMD3<Float>(repeating: mapped)
        }

        let mappedL = cbrtf(max(0.0, CubeLUTGenerator.decodeTransferScalar(mapped)))
        let (a, b) = CubeLUTGenerator.applySplitToning(a: 0.0, b: 0.0, mappedPercL: mapped, compiled: c)
        let mappedLinear = CubeLUTGenerator.oklabToGamutMappedLinear(SIMD3<Float>(mappedL, a, b), space: c.space)
        return CubeLUTGenerator.linearToSRGB(mappedLinear)
    }
}
