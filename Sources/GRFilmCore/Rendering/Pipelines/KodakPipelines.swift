import Foundation
import simd

/// 柯达实测物理胶片化学管线族（全部基于 Kodak 官方技术手册数字化 PCHIP 实测表与真实染料光谱吸收矩阵）：
/// - `evaluatePortraRA4`：Kodak Portra 400 (E-4050) 33 节点 H&D → 密度域 DIR 层间抑制 → Portra 负片对 Endura 相纸分光吸收矩阵 (705/550/475nm) → Kodak Portra Endura RA-4 (E-4021) 33 节点 H&D → Endura 观片染料 Beer-Lambert 反射
/// - `evaluateKodachromeK14`：Kodak Kodachrome 64 (E-88) 33 节点直正反转 H&D → K-14 外耦 CMY 染料实测吸收矩阵 Beer-Lambert 透射
internal enum KodakPipelines {
    private static let invLn10: Float = 0.4342944819
    private static let ln10: Float    = 2.3025850930

    // MARK: - 1. Portra 400 + Endura RA-4 预校准放大机滤色片与黑白端基准（启动期一次性求解，零运行时开销）
    private struct PortraCalibration: Sendable {
        let filmShift: Float
        let eps: Float
        let negMidD: SIMD3<Float>
        let negAbsMid: SIMD3<Float>
        let paperMidU: SIMD3<Float>
        let blackRefl: SIMD3<Float>
        let invReflSpan: SIMD3<Float>

        static let shared: PortraCalibration = {
            let shift: Float = 0.10
            let eps: Float = 0.005
            let targetNeutralD = SIMD3<Float>(repeating: 0.84)

            let midNegD = EmpiricalFilmData.portra400HD.evaluate(SIMD3<Float>(repeating: shift))
            let midAbs = mul3(
                EmpiricalFilmData.portraToEndura_R,
                EmpiricalFilmData.portraToEndura_G,
                EmpiricalFilmData.portraToEndura_B,
                midNegD
            )
            let midPaperCMY = solveLinear3(
                EmpiricalFilmData.enduraViewing_R,
                EmpiricalFilmData.enduraViewing_G,
                EmpiricalFilmData.enduraViewing_B,
                targetNeutralD
            )
            let midPaperU = EmpiricalFilmData.portraEnduraRA4HD.solveInverse(target: midPaperCMY, increasing: true)

            func evalRaw(_ e: Float) -> SIMD3<Float> {
                let logE = SIMD3<Float>(repeating: logf((e + eps) / (0.18 + eps)) * invLn10 + shift)
                let dNeg = EmpiricalFilmData.portra400HD.evaluate(logE)
                let negAbs = mul3(
                    EmpiricalFilmData.portraToEndura_R,
                    EmpiricalFilmData.portraToEndura_G,
                    EmpiricalFilmData.portraToEndura_B,
                    dNeg
                )
                let uPaper = midPaperU - (negAbs - midAbs)
                let cmyPaper = EmpiricalFilmData.portraEnduraRA4HD.evaluate(uPaper)
                let rgbD = mul3(
                    EmpiricalFilmData.enduraViewing_R,
                    EmpiricalFilmData.enduraViewing_G,
                    EmpiricalFilmData.enduraViewing_B,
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
            return PortraCalibration(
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

    // MARK: - 2. Kodachrome 64 (E-88) 预校准 D55->D50 观片中性锚点与透射端基准
    private struct KodachromeCalibration: Sendable {
        let eps: Float
        let midShifts: SIMD3<Float>
        let blackTrans: SIMD3<Float>
        let invTransSpan: SIMD3<Float>

        static let shared: KodachromeCalibration = {
            let eps: Float = 0.004
            let targetNeutralD = SIMD3<Float>(repeating: 0.88)
            let midCMY = solveLinear3(
                EmpiricalFilmData.kodachrome64Viewing_R,
                EmpiricalFilmData.kodachrome64Viewing_G,
                EmpiricalFilmData.kodachrome64Viewing_B,
                targetNeutralD
            )
            let shifts = EmpiricalFilmData.kodachrome64HD.solveInverse(target: midCMY, increasing: false)

            func evalRaw(_ e: Float) -> SIMD3<Float> {
                let baseLog = logf((e + eps) / (0.18 + eps)) * invLn10
                let cmy = EmpiricalFilmData.kodachrome64HD.evaluate(SIMD3<Float>(repeating: baseLog) + shifts)
                let rgbD = mul3(
                    EmpiricalFilmData.kodachrome64Viewing_R,
                    EmpiricalFilmData.kodachrome64Viewing_G,
                    EmpiricalFilmData.kodachrome64Viewing_B,
                    cmy
                )
                return SIMD3<Float>(
                    expf(-max(0.0, rgbD.x) * ln10),
                    expf(-max(0.0, rgbD.y) * ln10),
                    expf(-max(0.0, rgbD.z) * ln10)
                )
            }

            let tBlk = evalRaw(0.0)
            let tWht = evalRaw(1.0)
            let span = simd_max(SIMD3<Float>(repeating: 1e-5), tWht - tBlk)
            return KodachromeCalibration(
                eps: eps,
                midShifts: shifts,
                blackTrans: tBlk,
                invTransSpan: SIMD3<Float>(repeating: 1.0) / span
            )
        }()
    }

    // MARK: - 1. Kodak Portra 400 (E-4050) + Kodak Portra Endura RA-4 (E-4021) 实测物理管线
    @inline(__always)
    static func evaluatePortraRA4(encoded input: SIMD3<Float>, compiled c: CubeLUTGenerator.CompiledRecipe) -> SIMD3<Float> {
        let cal = PortraCalibration.shared

        // 1. 线性解码 + 曝光 + 白平衡 + 可选矩阵 + 高光软保护
        var linear = CubeLUTGenerator.srgbToLinear(simd_clamp(input, .zero, SIMD3<Float>(repeating: 1.0)))
        linear = CubeLUTGenerator.applyExposureAndWB(linear, compiled: c)
        linear = CubeLUTGenerator.applyColorMatrix(linear, compiled: c)
        linear = CubeLUTGenerator.applyLinearHighlightProtection(linear, compiled: c, threshold: 0.62)

        if c.isMonochrome {
            return CubeLUTGenerator.evaluateMonochromeLinear(linear, compiled: c)
        }

        // 2. 对数曝光 log10 -> 实测 Kodak Portra 400 (E-4050) 三通道 PCHIP H&D 密度曲线
        let safeE = simd_max(.zero, linear)
        let denom = 0.18 + cal.eps
        let logE = SIMD3<Float>(
            logf((safeE.x + cal.eps) / denom) * invLn10 + cal.filmShift,
            logf((safeE.y + cal.eps) / denom) * invLn10 + cal.filmShift,
            logf((safeE.z + cal.eps) / denom) * invLn10 + cal.filmShift
        )
        let dNeg = EmpiricalFilmData.portra400HD.evaluate(logE)

        // 3. CMY 密度域 DIR 层间化学抑制矩阵（围绕中灰密度展开，严格保中性灰同时提纯肤色与色彩纯度）
        let dirAlpha: Float = 0.055 + 0.10 * c.dirCouplerPurity
        let diag: Float = 1.0 + 2.0 * dirAlpha
        let dRel = dNeg - cal.negMidD
        let dDir = cal.negMidD + SIMD3<Float>(
            diag * dRel.x - dirAlpha * dRel.y - dirAlpha * dRel.z,
            -dirAlpha * dRel.x + diag * dRel.y - dirAlpha * dRel.z,
            -dirAlpha * dRel.x - dirAlpha * dRel.y + diag * dRel.z
        )

        // 4. 负片染料在 Kodak Portra Endura 相纸实测分光感光度 (705/550/475 nm) 下的光学吸收 -> RA-4 印相对数曝光
        let negAbs = mul3(
            EmpiricalFilmData.portraToEndura_R,
            EmpiricalFilmData.portraToEndura_G,
            EmpiricalFilmData.portraToEndura_B,
            dDir
        )
        let uPaper = cal.paperMidU - (negAbs - cal.negAbsMid)

        // 5. 实测 Kodak Portra Endura RA-4 (E-4021) 三通道 PCHIP H&D 密度曲线 -> Endura 染料 Beer-Lambert 反射率
        let cmyPaper = EmpiricalFilmData.portraEnduraRA4HD.evaluate(uPaper)
        let rgbD = mul3(
            EmpiricalFilmData.enduraViewing_R,
            EmpiricalFilmData.enduraViewing_G,
            EmpiricalFilmData.enduraViewing_B,
            cmyPaper
        )
        let rawReflect = SIMD3<Float>(
            expf(-max(0.0, rgbD.x) * ln10),
            expf(-max(0.0, rgbD.y) * ln10),
            expf(-max(0.0, rgbD.z) * ln10)
        )
        let printLinear = simd_clamp((rawReflect - cal.blackRefl) * cal.invReflSpan, .zero, SIMD3<Float>(repeating: 1.0))

        // 6. OKLab 用户交互微调（已在密度域执行物理 DIR，跳过重复的 OKLab DIR）
        return finalizeAfterPhysicalPrint(printLinear, compiled: c, skipOKLabDIR: true)
    }

    // MARK: - 2. Kodak Kodachrome 64 (E-88, Status A) 实测反转片物理管线
    @inline(__always)
    static func evaluateKodachromeK14(encoded input: SIMD3<Float>, compiled c: CubeLUTGenerator.CompiledRecipe) -> SIMD3<Float> {
        let cal = KodachromeCalibration.shared

        // 1. 线性解码 + 曝光 + 白平衡 + 可选矩阵 + 高光保护
        var linear = CubeLUTGenerator.srgbToLinear(simd_clamp(input, .zero, SIMD3<Float>(repeating: 1.0)))
        linear = CubeLUTGenerator.applyExposureAndWB(linear, compiled: c)
        linear = CubeLUTGenerator.applyColorMatrix(linear, compiled: c)
        linear = CubeLUTGenerator.applyLinearHighlightProtection(linear, compiled: c, threshold: 0.62)

        if c.isMonochrome {
            return CubeLUTGenerator.evaluateMonochromeLinear(linear, compiled: c)
        }

        // 2. 对数曝光 log10 -> 实测 Kodak Kodachrome 64 (E-88) 三通道直正反转 PCHIP H&D 剩余染料曲线
        let safeE = simd_max(.zero, linear)
        let denom = 0.18 + cal.eps
        let logE = SIMD3<Float>(
            logf((safeE.x + cal.eps) / denom) * invLn10 + cal.midShifts.x,
            logf((safeE.y + cal.eps) / denom) * invLn10 + cal.midShifts.y,
            logf((safeE.z + cal.eps) / denom) * invLn10 + cal.midShifts.z
        )
        let cmySlide = EmpiricalFilmData.kodachrome64HD.evaluate(logE)

        // 3. 实测 K-14 外耦 CMY 染料光学吸收矩阵 Beer-Lambert 透射：T = 10^(-M_K64 · D_CMY)
        let rgbD = mul3(
            EmpiricalFilmData.kodachrome64Viewing_R,
            EmpiricalFilmData.kodachrome64Viewing_G,
            EmpiricalFilmData.kodachrome64Viewing_B,
            cmySlide
        )
        let rawTrans = SIMD3<Float>(
            expf(-max(0.0, rgbD.x) * ln10),
            expf(-max(0.0, rgbD.y) * ln10),
            expf(-max(0.0, rgbD.z) * ln10)
        )
        let slideLinear = simd_clamp((rawTrans - cal.blackTrans) * cal.invTransSpan, .zero, SIMD3<Float>(repeating: 1.0))

        // 4. OKLab 用户微调与恒定明度/色相色域回缩
        return finalizeAfterPhysicalPrint(slideLinear, compiled: c, skipOKLabDIR: false)
    }

    // MARK: - 共享工具（供 Kodak 与 Fuji Superia RA-4 物理管线复用）
    @inline(__always)
    internal static func mul3(_ r: SIMD3<Float>, _ g: SIMD3<Float>, _ b: SIMD3<Float>, _ v: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(simd_dot(r, v), simd_dot(g, v), simd_dot(b, v))
    }

    internal static func solveLinear3(_ r: SIMD3<Float>, _ g: SIMD3<Float>, _ b: SIMD3<Float>, _ rhs: SIMD3<Float>) -> SIMD3<Float> {
        let m = simd_float3x3(rows: [r, g, b])
        return m.inverse * rhs
    }

    @inline(__always)
    internal static func finalizeAfterPhysicalPrint(
        _ linear: SIMD3<Float>,
        compiled c: CubeLUTGenerator.CompiledRecipe,
        skipOKLabDIR: Bool
    ) -> SIMD3<Float> {
        var lab = CubeLUTGenerator.linearToOKLab(simd_max(.zero, linear), space: c.space)
        var L = min(1.0, max(0.0, lab.x))
        var a = lab.y
        var b = lab.z
        var chroma = hypotf(a, b)

        (a, b) = CubeLUTGenerator.applyPrimaryHueShifts(a: a, b: b, chroma: chroma, compiled: c)
        if !skipOKLabDIR {
            (a, b, chroma) = CubeLUTGenerator.applyDIRPurity(a: a, b: b, chroma: chroma, compiled: c)
        }
        L = CubeLUTGenerator.applyColorChromeDensity(L: L, a: a, b: b, chroma: chroma, compiled: c)

        let linL = L * L * L
        let percL = CubeLUTGenerator.encodeTransferScalar(linL)
        let mappedPercL = CubeLUTGenerator.applyMonotonicToneCurve(
            percL,
            contrast: c.contrast,
            shadowToe: c.shadowToe,
            highlightAdjust: -c.highlightRollOff,
            whitePoint: c.whitePoint,
            blackFloorLift: c.blackFloorLift
        )
        let mappedL = cbrtf(max(0.0, CubeLUTGenerator.decodeTransferScalar(mappedPercL)))

        let shadowChromaGuard = CubeLUTGenerator.smoothstep(0.03, 0.18, percL)
        let lumaRatio = min(1.16, max(0.86, (mappedL + 0.08) / (L + 0.08)))
        let toneChromaFactor = 1.0 + (lumaRatio - 1.0) * shadowChromaGuard
        let highlightDesat = 1.0 - 0.20 * CubeLUTGenerator.smoothstep(0.86, 1.0, mappedPercL)

        let midtoneBell = 4.0 * mappedPercL * (1.0 - mappedPercL)
        let effectiveSat = max(0.0, c.baseSaturation * (1.0 + c.midtoneSaturationBoost * midtoneBell))
        let totalChromaScale = effectiveSat * toneChromaFactor * highlightDesat
        a *= totalChromaScale
        b *= totalChromaScale

        (a, b) = CubeLUTGenerator.applySplitToning(a: a, b: b, mappedPercL: mappedPercL, compiled: c)
        lab = SIMD3<Float>(mappedL, a, b)

        let mappedLinear = CubeLUTGenerator.oklabToGamutMappedLinear(lab, space: c.space)
        return CubeLUTGenerator.linearToSRGB(mappedLinear)
    }
}
