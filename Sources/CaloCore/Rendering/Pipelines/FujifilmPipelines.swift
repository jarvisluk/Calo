import Foundation
import simd

internal enum FujifilmPipelines {
    private static let invLn10: Float = 0.4342944819
    private static let ln10: Float    = 2.3025850930

    private struct SuperiaCalibration: Sendable {
        let filmShift: Float
        let eps: Float
        let negMidD: SIMD3<Float>
        let negAbsMid: SIMD3<Float>
        let paperMidU: SIMD3<Float>
        let blackRefl: SIMD3<Float>
        let invReflSpan: SIMD3<Float>

        static let shared: SuperiaCalibration = {
            let shift: Float = 0.05
            let eps: Float = 0.005
            let targetNeutralD = SIMD3<Float>(repeating: 0.84)

            let midNegD = EmpiricalFilmData.superiaXtra400HD.evaluate(SIMD3<Float>(repeating: shift))
            let midAbs = KodakPipelines.mul3(
                EmpiricalFilmData.superiaToCrystalArchive_R,
                EmpiricalFilmData.superiaToCrystalArchive_G,
                EmpiricalFilmData.superiaToCrystalArchive_B,
                midNegD
            )
            let midPaperCMY = KodakPipelines.solveLinear3(
                EmpiricalFilmData.crystalArchiveViewing_R,
                EmpiricalFilmData.crystalArchiveViewing_G,
                EmpiricalFilmData.crystalArchiveViewing_B,
                targetNeutralD
            )
            let midPaperU = EmpiricalFilmData.crystalArchiveRA4HD.solveInverse(target: midPaperCMY, increasing: true)

            func evalRaw(_ e: Float) -> SIMD3<Float> {
                let logE = SIMD3<Float>(repeating: logf((e + eps) / (0.18 + eps)) * invLn10 + shift)
                let dNeg = EmpiricalFilmData.superiaXtra400HD.evaluate(logE)
                let negAbs = KodakPipelines.mul3(
                    EmpiricalFilmData.superiaToCrystalArchive_R,
                    EmpiricalFilmData.superiaToCrystalArchive_G,
                    EmpiricalFilmData.superiaToCrystalArchive_B,
                    dNeg
                )
                let uPaper = midPaperU - (negAbs - midAbs)
                let cmyPaper = EmpiricalFilmData.crystalArchiveRA4HD.evaluate(uPaper)
                let rgbD = KodakPipelines.mul3(
                    EmpiricalFilmData.crystalArchiveViewing_R,
                    EmpiricalFilmData.crystalArchiveViewing_G,
                    EmpiricalFilmData.crystalArchiveViewing_B,
                    cmyPaper
                )
                return SIMD3<Float>(
                    expf(-max(0.0, rgbD.x) * ln10),
                    expf(-max(0.0, rgbD.y) * ln10),
                    expf(-max(0.0, rgbD.z) * ln10)
                )
            }

            let rBlk = evalRaw(0.0)
            let rWht = evalRaw(1.0)
            let span = simd_max(SIMD3<Float>(repeating: 1e-5), rWht - rBlk)
            return SuperiaCalibration(
                filmShift: shift,
                eps: eps,
                negMidD: midNegD,
                negAbsMid: midAbs,
                paperMidU: midPaperU,
                blackRefl: rBlk,
                invReflSpan: SIMD3<Float>(repeating: 1.0) / span
            )
        }()
    }

    @inline(__always)
    static func evaluateClassicChrome(encoded input: SIMD3<Float>, compiled c: CubeLUTGenerator.CompiledRecipe) -> SIMD3<Float> {
        var linear = CubeLUTGenerator.srgbToLinear(simd_clamp(input, .zero, SIMD3<Float>(repeating: 1.0)))
        linear = CubeLUTGenerator.applyExposureAndWB(linear, compiled: c)

        linear = applySoftFloorMatrix(
            linear,
            rRow: EmpiricalFilmData.fujiCCRelative3x3_R,
            gRow: EmpiricalFilmData.fujiCCRelative3x3_G,
            bRow: EmpiricalFilmData.fujiCCRelative3x3_B,
            lumaWeights: c.lumaWeights
        )
        linear = CubeLUTGenerator.applyColorMatrix(linear, compiled: c)
        linear = CubeLUTGenerator.applyLinearHighlightProtection(linear, compiled: c, threshold: 0.56)

        if c.isMonochrome {
            return CubeLUTGenerator.evaluateMonochromeLinear(linear, compiled: c)
        }

        let enc = CubeLUTGenerator.linearToSRGB(simd_clamp(linear, .zero, SIMD3<Float>(repeating: 1.0)))
        let lw = c.lumaWeights
        let yIn = simd_dot(enc, lw)
        let crIn = enc.x - yIn
        let cbIn = enc.z - yIn

        let yCC = EmpiricalFilmData.fujiClassicChromeRelativeTone.evaluate(yIn)

        let crOut = EmpiricalFilmData.fujiCCChroma2x2CrRow.x * crIn + EmpiricalFilmData.fujiCCChroma2x2CrRow.y * cbIn
        let cbOut = EmpiricalFilmData.fujiCCChroma2x2CbRow.x * crIn + EmpiricalFilmData.fujiCCChroma2x2CbRow.y * cbIn

        let rRec = yCC + crOut
        let bRec = yCC + cbOut
        let gRec = yCC - (lw.x * crOut + lw.z * cbOut) / lw.y
        let ccLinear = CubeLUTGenerator.srgbToLinear(simd_clamp(SIMD3<Float>(rRec, gRec, bRec), .zero, SIMD3<Float>(repeating: 1.0)))

        var lab = CubeLUTGenerator.linearToOKLab(simd_max(.zero, ccLinear), space: c.space)
        var L = min(1.0, max(0.0, lab.x))
        var a = lab.y
        var b = lab.z
        var chroma = hypotf(a, b)

        if chroma > 0.03 {
            let h = atan2f(b, a)
            let wB = CubeLUTGenerator.raisedCosineHueWeight(h, center: CubeLUTGenerator.blueHueCenter)
            if wB > 0.01 {
                let blueW = CubeLUTGenerator.smoothstep(0.035, 0.22, chroma)
                L *= max(0.84, 1.0 - 0.12 * wB * blueW)
            }
        }

        (a, b) = CubeLUTGenerator.applyPrimaryHueShifts(a: a, b: b, chroma: chroma, compiled: c)
        (a, b, chroma) = CubeLUTGenerator.applyDIRPurity(a: a, b: b, chroma: chroma, compiled: c)
        L = CubeLUTGenerator.applyColorChromeDensity(L: L, a: a, b: b, chroma: chroma, compiled: c)

        let percL = CubeLUTGenerator.encodeTransferScalar(L * L * L)
        let mappedPercL = CubeLUTGenerator.applyMonotonicToneCurve(
            percL,
            contrast: c.contrast,
            shadowToe: c.shadowToe,
            highlightAdjust: -c.highlightRollOff,
            whitePoint: c.whitePoint,
            blackFloorLift: c.blackFloorLift
        )
        let mappedL = cbrtf(max(0.0, CubeLUTGenerator.decodeTransferScalar(mappedPercL)))

        let shadowGuard = CubeLUTGenerator.smoothstep(0.03, 0.18, percL)
        let lumaRatio = min(1.14, max(0.86, (mappedL + 0.08) / (L + 0.08)))
        let toneChroma = 1.0 + (lumaRatio - 1.0) * shadowGuard
        let highlightDesat = 1.0 - 0.22 * CubeLUTGenerator.smoothstep(0.84, 1.0, mappedPercL)
        let midBell = 4.0 * mappedPercL * (1.0 - mappedPercL)
        let effectiveSat = max(0.0, c.baseSaturation * (1.0 + c.midtoneSaturationBoost * midBell))
        let totalScale = effectiveSat * toneChroma * highlightDesat
        a *= totalScale
        b *= totalScale

        (a, b) = CubeLUTGenerator.applySplitToning(a: a, b: b, mappedPercL: mappedPercL, compiled: c)
        lab = SIMD3<Float>(mappedL, a, b)

        let mappedLinear = CubeLUTGenerator.oklabToGamutMappedLinear(lab, space: c.space)
        return CubeLUTGenerator.linearToSRGB(mappedLinear)
    }

    @inline(__always)
    static func evaluateClassicNeg(encoded input: SIMD3<Float>, compiled c: CubeLUTGenerator.CompiledRecipe) -> SIMD3<Float> {
        let cal = SuperiaCalibration.shared

        var linear = CubeLUTGenerator.srgbToLinear(simd_clamp(input, .zero, SIMD3<Float>(repeating: 1.0)))
        linear = CubeLUTGenerator.applyExposureAndWB(linear, compiled: c)
        linear = CubeLUTGenerator.applyColorMatrix(linear, compiled: c)
        linear = CubeLUTGenerator.applyLinearHighlightProtection(linear, compiled: c, threshold: 0.58)

        if c.isMonochrome {
            return CubeLUTGenerator.evaluateMonochromeLinear(linear, compiled: c)
        }

        let safeE = simd_max(.zero, linear)
        let denom = 0.18 + cal.eps
        let logE = SIMD3<Float>(
            logf((safeE.x + cal.eps) / denom) * invLn10 + cal.filmShift,
            logf((safeE.y + cal.eps) / denom) * invLn10 + cal.filmShift,
            logf((safeE.z + cal.eps) / denom) * invLn10 + cal.filmShift
        )
        let dNeg = EmpiricalFilmData.superiaXtra400HD.evaluate(logE)

        let dirAlpha: Float = 0.055 + 0.08 * c.dirCouplerPurity
        let diag: Float = 1.0 + 2.0 * dirAlpha
        let dRel = dNeg - cal.negMidD
        let dDir = cal.negMidD + SIMD3<Float>(
            diag * dRel.x - dirAlpha * dRel.y - dirAlpha * dRel.z,
            -dirAlpha * dRel.x + diag * dRel.y - dirAlpha * dRel.z,
            -dirAlpha * dRel.x - dirAlpha * dRel.y + diag * dRel.z
        )
        let negAbs = KodakPipelines.mul3(
            EmpiricalFilmData.superiaToCrystalArchive_R,
            EmpiricalFilmData.superiaToCrystalArchive_G,
            EmpiricalFilmData.superiaToCrystalArchive_B,
            dDir
        )
        let uPaper = cal.paperMidU - (negAbs - cal.negAbsMid)

        let cmyPaper = EmpiricalFilmData.crystalArchiveRA4HD.evaluate(uPaper)
        let rgbD = KodakPipelines.mul3(
            EmpiricalFilmData.crystalArchiveViewing_R,
            EmpiricalFilmData.crystalArchiveViewing_G,
            EmpiricalFilmData.crystalArchiveViewing_B,
            cmyPaper
        )
        let rawReflect = SIMD3<Float>(
            expf(-max(0.0, rgbD.x) * ln10),
            expf(-max(0.0, rgbD.y) * ln10),
            expf(-max(0.0, rgbD.z) * ln10)
        )
        let printLinear = simd_clamp((rawReflect - cal.blackRefl) * cal.invReflSpan, .zero, SIMD3<Float>(repeating: 1.0))

        var lab = CubeLUTGenerator.linearToOKLab(simd_max(.zero, printLinear), space: c.space)
        var L = min(1.0, max(0.0, lab.x))
        var a = lab.y
        var b = lab.z
        let chroma = hypotf(a, b)
        let percL = CubeLUTGenerator.encodeTransferScalar(L * L * L)

        if chroma > 1e-5 {
            let h = atan2f(b, a)
            let wR = CubeLUTGenerator.raisedCosineHueWeight(h, center: CubeLUTGenerator.redHueCenter)
            let wG = CubeLUTGenerator.raisedCosineHueWeight(h, center: CubeLUTGenerator.greenHueCenter)
            let wB = CubeLUTGenerator.raisedCosineHueWeight(h, center: CubeLUTGenerator.blueHueCenter)

            let shadowZone = 1.0 - CubeLUTGenerator.smoothstep(0.18, 0.70, percL)
            let highlightZone = CubeLUTGenerator.smoothstep(0.64, 0.94, percL)
            let midtoneBell = 4.0 * percL * (1.0 - percL)
            let skinW = CubeLUTGenerator.skinToneProtectionWeight(hue: h, chroma: chroma, L: L)
            let redSkinDamp = 1.0 - 0.68 * skinW

            let deltaH = (0.22 * shadowZone - 0.05 * highlightZone) * wG
                + (0.14 * midtoneBell - 0.04 * highlightZone) * wR * redSkinDamp
                - (0.08 * (0.45 + 0.55 * shadowZone)) * wB
            if abs(deltaH) > 1e-5 {
                let cosD = cosf(deltaH)
                let sinD = sinf(deltaH)
                let na = a * cosD - b * sinD
                let nb = a * sinD + b * cosD
                a = na
                b = nb
            }
        }

        (a, b) = CubeLUTGenerator.applyPrimaryHueShifts(a: a, b: b, chroma: chroma, compiled: c)
        L = CubeLUTGenerator.applyColorChromeDensity(L: L, a: a, b: b, chroma: chroma, compiled: c)

        let updatedPercL = CubeLUTGenerator.encodeTransferScalar(L * L * L)
        let mappedPercL = CubeLUTGenerator.applyMonotonicToneCurve(
            updatedPercL,
            contrast: c.contrast,
            shadowToe: c.shadowToe,
            highlightAdjust: -c.highlightRollOff,
            whitePoint: c.whitePoint,
            blackFloorLift: c.blackFloorLift
        )
        let mappedL = cbrtf(max(0.0, CubeLUTGenerator.decodeTransferScalar(mappedPercL)))

        let shadowGuard = CubeLUTGenerator.smoothstep(0.03, 0.18, updatedPercL)
        let lumaRatio = min(1.16, max(0.86, (mappedL + 0.08) / (L + 0.08)))
        let toneChroma = 1.0 + (lumaRatio - 1.0) * shadowGuard
        let highlightDesat = 1.0 - 0.22 * CubeLUTGenerator.smoothstep(0.85, 1.0, mappedPercL)
        let midBell = 4.0 * mappedPercL * (1.0 - mappedPercL)
        let effectiveSat = max(0.0, c.baseSaturation * (1.0 + c.midtoneSaturationBoost * midBell))
        let totalScale = effectiveSat * toneChroma * highlightDesat
        a *= totalScale
        b *= totalScale

        (a, b) = CubeLUTGenerator.applySplitToning(a: a, b: b, mappedPercL: mappedPercL, compiled: c)
        lab = SIMD3<Float>(mappedL, a, b)

        let mappedLinear = CubeLUTGenerator.oklabToGamutMappedLinear(lab, space: c.space)
        return CubeLUTGenerator.linearToSRGB(mappedLinear)
    }

    @inline(__always)
    private static func applySoftFloorMatrix(
        _ linear: SIMD3<Float>,
        rRow: SIMD3<Float>,
        gRow: SIMD3<Float>,
        bRow: SIMD3<Float>,
        lumaWeights: SIMD3<Float>
    ) -> SIMD3<Float> {
        let mapped = SIMD3<Float>(simd_dot(rRow, linear), simd_dot(gRow, linear), simd_dot(bRow, linear))
        let minCh = min(mapped.x, min(mapped.y, mapped.z))
        if minCh < 0.0 {
            let y = max(0.0, simd_dot(mapped, lumaWeights))
            if y > 1e-6 {
                let blend = y / (y - minCh)
                return SIMD3<Float>(repeating: y) + (mapped - SIMD3<Float>(repeating: y)) * blend
            }
            return .zero
        }
        return mapped
    }
}
