import Foundation
import simd

/// 富士胶片模拟实测/固件逆向专属管线族：
/// - `evaluateClassicChrome`：严格还原富士 X-E2 固件 (`FWUP0004.DAT`) Classic Chrome 三段硬件架构：
///   1) 线性前置相对 3×3 矩阵 (`M3_CC · M3_PROVIA⁻¹`)
///   2) 25 节点硬件相对影调表 (`Curve #38 ∘ PROVIA #1⁻¹`, PCHIP)
///   3) YCbCr 空间 2×2 硬件色度矩阵 (`M2_CC · M2_PROVIA⁻¹`: Cr×0.795, Cb×0.684 - 0.043·Cr) + Color Chrome FX Blue
/// - `evaluateClassicNeg`：以实测 Fujifilm Superia X-TRA 400 (AF3-070E) 负片 + Fujifilm Crystal Archive Type II RA-4 相纸物理印相为基底，
///   叠加 Classic Neg. 二维明度×色相扭转（暗部冷翠绿、中调暖铜红、亮部通透肤色）
internal enum FujifilmPipelines {
    private static let invLn10: Float = 0.4342944819
    private static let ln10: Float    = 2.3025850930

    // MARK: - Superia X-TRA 400 + Crystal Archive Type II 预校准放大机参数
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

    // MARK: - 1. 富士 Classic Chrome（X-E2 硬件固件三段架构：3×3 → Curve #38 → YCbCr 2×2 + FX Blue）
    @inline(__always)
    static func evaluateClassicChrome(encoded input: SIMD3<Float>, compiled c: CubeLUTGenerator.CompiledRecipe) -> SIMD3<Float> {
        // 1. 线性解码 + 曝光 + 白平衡
        var linear = CubeLUTGenerator.srgbToLinear(simd_clamp(input, .zero, SIMD3<Float>(repeating: 1.0)))
        linear = CubeLUTGenerator.applyExposureAndWB(linear, compiled: c)

        // 2. 富士 X-E2 固件 Classic Chrome 相对 3×3 硬件线性色彩矩阵 (M3_CC · M3_PROVIA⁻¹，行和严格为 1.0)
        linear = applySoftFloorMatrix(
            linear,
            rRow: EmpiricalFilmData.fujiCCRelative3x3_R,
            gRow: EmpiricalFilmData.fujiCCRelative3x3_G,
            bRow: EmpiricalFilmData.fujiCCRelative3x3_B,
            lumaWeights: c.lumaWeights
        )
        // 叠加预设/用户微调 3×3 矩阵
        linear = CubeLUTGenerator.applyColorMatrix(linear, compiled: c)
        linear = CubeLUTGenerator.applyLinearHighlightProtection(linear, compiled: c, threshold: 0.56)

        if c.isMonochrome {
            return CubeLUTGenerator.evaluateMonochromeLinear(linear, compiled: c)
        }

        // 3. 转编码 YCbCr 执行富士 X-E2 固件 Curve #38 硬件影调表 + 2×2 (Cr, Cb) 色度矩阵
        let enc = CubeLUTGenerator.linearToSRGB(simd_clamp(linear, .zero, SIMD3<Float>(repeating: 1.0)))
        let lw = c.lumaWeights
        let yIn = simd_dot(enc, lw)
        let crIn = enc.x - yIn
        let cbIn = enc.z - yIn

        // 3a. 实测 X-E2 Curve #38 相对 PROVIA Curve #1 的 25 节点 PCHIP 影调曲线
        let yCC = EmpiricalFilmData.fujiClassicChromeRelativeTone.evaluate(yIn)

        // 3b. 实测 X-E2 硬件 2×2 (Cr, Cb) 色度矩阵：精准收敛 Cr 红轴 (~0.795x) 与 Cb 蓝轴 (~0.684x - 0.043·Cr)
        let crOut = EmpiricalFilmData.fujiCCChroma2x2CrRow.x * crIn + EmpiricalFilmData.fujiCCChroma2x2CrRow.y * cbIn
        let cbOut = EmpiricalFilmData.fujiCCChroma2x2CbRow.x * crIn + EmpiricalFilmData.fujiCCChroma2x2CbRow.y * cbIn

        let rRec = yCC + crOut
        let bRec = yCC + cbOut
        let gRec = yCC - (lw.x * crOut + lw.z * cbOut) / lw.y
        let ccLinear = CubeLUTGenerator.srgbToLinear(simd_clamp(SIMD3<Float>(rRec, gRec, bRec), .zero, SIMD3<Float>(repeating: 1.0)))

        // 4. OKLab 精细阶段：富士 Color Chrome FX Blue（高饱和蓝天明度压深）+ 用户色相/影调/饱和/分离色调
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

    // MARK: - 2. 富士 Classic Neg.（Superia X-TRA 400 + Crystal Archive Type II 实测印相基底 + 二维明度×色相扭转）
    @inline(__always)
    static func evaluateClassicNeg(encoded input: SIMD3<Float>, compiled c: CubeLUTGenerator.CompiledRecipe) -> SIMD3<Float> {
        let cal = SuperiaCalibration.shared

        // 1. 线性解码 + 曝光 + 白平衡 + 线性前置矩阵 + 高光保护
        var linear = CubeLUTGenerator.srgbToLinear(simd_clamp(input, .zero, SIMD3<Float>(repeating: 1.0)))
        linear = CubeLUTGenerator.applyExposureAndWB(linear, compiled: c)
        linear = CubeLUTGenerator.applyColorMatrix(linear, compiled: c)
        linear = CubeLUTGenerator.applyLinearHighlightProtection(linear, compiled: c, threshold: 0.58)

        if c.isMonochrome {
            return CubeLUTGenerator.evaluateMonochromeLinear(linear, compiled: c)
        }

        // 2. 实测 Fujifilm Superia X-TRA 400 (AF3-070E) 三通道 PCHIP H&D 负片乳剂曲线
        let safeE = simd_max(.zero, linear)
        let denom = 0.18 + cal.eps
        let logE = SIMD3<Float>(
            logf((safeE.x + cal.eps) / denom) * invLn10 + cal.filmShift,
            logf((safeE.y + cal.eps) / denom) * invLn10 + cal.filmShift,
            logf((safeE.z + cal.eps) / denom) * invLn10 + cal.filmShift
        )
        let dNeg = EmpiricalFilmData.superiaXtra400HD.evaluate(logE)

        // 3. 密度域 DIR 层间抑制 -> 负片对 Crystal Archive 相纸 (710/550/480 nm) 的实测光学吸收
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

        // 4. 实测 Fujifilm Crystal Archive Type II RA-4 相纸 PCHIP 曲线 + 观片染料 Beer-Lambert 反射率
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

        // 5. OKLab 叠加富士 X-Processor Classic Neg. 二维明度×色相扭转（强化暗部冷翠绿、中调暖铜红、保护亮部肤色）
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
