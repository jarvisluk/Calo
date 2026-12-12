import Foundation
import simd

/// 理光 GR 硬件 ISP 实测专属管线族（基于 `sony-pmca-ricoh-mod` Apache-2.0 实测 GR III 参考曲线与 DPReview 测色灰阶）：
/// - `evaluatePositive`：GR III 正片 (`GR3-P-V3`) 17 节点实测亮度表 + 亮度归一化 RGB 重建 + 后置 3×3 矩阵 + 11 节点实测亮度耦合饱和度包络 `f(L)`
/// - `evaluateNegative`：GR III 负片 (`GR3-N-V3`) 17 节点实测宽容度亮度表 + D_min 哑光相纸底座 + 11 节点亮部递减实测饱和度包络
/// - `evaluateHiContrastBW`：GR III 高反差黑白 (`richtone-mono` DPReview ColorChecker 8 节点实测灰阶表) + 线性光学红橙色镜卷积
internal enum RicohGRPipelines {
    // MARK: - 1. 理光 GR 正片 ISP 实测管线
    @inline(__always)
    static func evaluatePositive(encoded input: SIMD3<Float>, compiled c: CubeLUTGenerator.CompiledRecipe) -> SIMD3<Float> {
        // 1. Pre-ISP 线性解码 + 曝光 + LB/CC 白平衡偏移
        var linear = CubeLUTGenerator.srgbToLinear(simd_clamp(input, .zero, SIMD3<Float>(repeating: 1.0)))
        linear = CubeLUTGenerator.applyExposureAndWB(linear, compiled: c)
        linear = CubeLUTGenerator.applyLinearHighlightProtection(linear, compiled: c, threshold: 0.58)

        if c.isMonochrome {
            return CubeLUTGenerator.evaluateMonochromeLinear(linear, compiled: c)
        }

        // 2. GR III 实测 17 节点中性亮度传递表（PCHIP）+ 用户严格单调微调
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

        // 3. GR ISP 核心机制：亮度归一化 RGB 重建（C' = C · Y'/Y）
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

        // 4. 后置行归一化 3×3 理光交叉矩阵
        linear = CubeLUTGenerator.applyColorMatrix(linear, compiled: c)

        // 5. OKLab 精细校准 + 理光 GR III 实测 11 节点亮度耦合饱和度包络 f(L)
        var lab = CubeLUTGenerator.linearToOKLab(simd_max(.zero, linear), space: c.space)
        var L = min(1.0, max(0.0, lab.x))
        var a = lab.y
        var b = lab.z
        var chroma = hypotf(a, b)

        (a, b) = CubeLUTGenerator.applyPrimaryHueShifts(a: a, b: b, chroma: chroma, compiled: c)
        (a, b, chroma) = CubeLUTGenerator.applyDIRPurity(a: a, b: b, chroma: chroma, compiled: c)
        L = CubeLUTGenerator.applyColorChromeDensity(L: L, a: a, b: b, chroma: chroma, compiled: c)

        let p = CubeLUTGenerator.encodeTransferScalar(L * L * L)
        // 使用从 GR3-P-V3 实测提取的亮度-饱和度包络（暗部收敛 0.74x、中亮部饱满 1.12~1.24x），再叠加用户中间调饱和微调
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

    // MARK: - 2. 理光 GR 负片宽容度 ISP 实测管线
    @inline(__always)
    static func evaluateNegative(encoded input: SIMD3<Float>, compiled c: CubeLUTGenerator.CompiledRecipe) -> SIMD3<Float> {
        // 1. Pre-ISP 线性解码 + 曝光 + 暖调 WB + 提前柔和高光保护 (0.48 起压)
        var linear = CubeLUTGenerator.srgbToLinear(simd_clamp(input, .zero, SIMD3<Float>(repeating: 1.0)))
        linear = CubeLUTGenerator.applyExposureAndWB(linear, compiled: c)
        linear = CubeLUTGenerator.applyLinearHighlightProtection(linear, compiled: c, threshold: 0.48)

        if c.isMonochrome {
            return CubeLUTGenerator.evaluateMonochromeLinear(linear, compiled: c)
        }

        // 2. GR III 负片实测 17 节点宽容度亮度表（PCHIP：暗部与中调自然提亮，高光柔顺收肩）+ 用户微调与 D_min 哑光底座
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

        // 3. 柔和亮度重建（亮部轻柔混入中性空气感，还原负片哑光相纸的高光过渡）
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

        // 4. 后置 3×3 负片色彩矩阵
        linear = CubeLUTGenerator.applyColorMatrix(linear, compiled: c)

        // 5. OKLab 实测 GR III Negative 递减式亮度-饱和度包络 (暗部 0.89x → 中调 0.78x → 亮部 0.64x) + 柔和彩度软上限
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

    // MARK: - 3. 理光高反差黑白（DPReview GR III `richtone-mono` 实测 ColorChecker 灰阶曲线 + 光学红橙滤镜）
    @inline(__always)
    static func evaluateHiContrastBW(encoded input: SIMD3<Float>, compiled c: CubeLUTGenerator.CompiledRecipe) -> SIMD3<Float> {
        // 1. 线性解码 + 曝光 + 滤镜前白平衡
        var linear = CubeLUTGenerator.srgbToLinear(simd_clamp(input, .zero, SIMD3<Float>(repeating: 1.0)))
        linear = CubeLUTGenerator.applyExposureAndWB(linear, compiled: c)
        linear = CubeLUTGenerator.applyLinearHighlightProtection(linear, compiled: c, threshold: 0.62)

        // 2. 线性光学色镜通道卷积（默认红橙滤镜压暗蓝天、突出明暗建筑与街头轮廓）
        let filteredE = min(1.0, max(0.0, simd_dot(linear, c.monoWeights)))
        let filteredPerc = CubeLUTGenerator.encodeTransferScalar(filteredE)

        // 3. 实测 DPReview GR III High-Contrast B&W 8 节点 ColorChecker PCHIP 曲线
        //    (std 52->4, 85->18, 122->70, 160->155, 200->220, 243->254，严格单调且零硬截断)
        let grBWTone = min(1.0, max(0.0, EmpiricalFilmData.ricohGR3HiBWLuma.evaluate(filteredPerc)))

        // 4. 叠加用户可调严格单调影调曲线
        let mapped = CubeLUTGenerator.applyMonotonicToneCurve(
            grBWTone,
            contrast: c.contrast,
            shadowToe: c.shadowToe,
            highlightAdjust: -c.highlightRollOff,
            whitePoint: c.whitePoint,
            blackFloorLift: c.blackFloorLift
        )

        // 5. 未开启暗房分离色调时严格输出纯无色银盐灰阶 (R == G == B)
        guard c.hasSplitTone else {
            return SIMD3<Float>(repeating: mapped)
        }

        let mappedL = cbrtf(max(0.0, CubeLUTGenerator.decodeTransferScalar(mapped)))
        let (a, b) = CubeLUTGenerator.applySplitToning(a: 0.0, b: 0.0, mappedPercL: mapped, compiled: c)
        let mappedLinear = CubeLUTGenerator.oklabToGamutMappedLinear(SIMD3<Float>(mappedL, a, b), space: c.space)
        return CubeLUTGenerator.linearToSRGB(mappedLinear)
    }
}
