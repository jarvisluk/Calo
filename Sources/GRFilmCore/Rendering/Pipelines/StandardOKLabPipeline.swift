import Foundation
import simd

/// 标准 Display P3 / OKLab 现代线性色彩科学管线（用于「原色」及中性数码调色基准）
internal enum StandardOKLabPipeline {
    @inline(__always)
    static func evaluate(encoded input: SIMD3<Float>, compiled c: CubeLUTGenerator.CompiledRecipe) -> SIMD3<Float> {
        // 1. EOTF 线性光解码
        var linear = CubeLUTGenerator.srgbToLinear(simd_clamp(input, .zero, SIMD3<Float>(repeating: 1.0)))

        // 2. 线性曝光补偿与亮度守恒指数白平衡
        linear = CubeLUTGenerator.applyExposureAndWB(linear, compiled: c)

        // 3. 行和归一化 3x3 基底矩阵 + 软色域底座保护
        linear = CubeLUTGenerator.applyColorMatrix(linear, compiled: c)

        // 4. C¹ 连续高光肩部保护与 >1.0 软肩防硬切
        linear = CubeLUTGenerator.applyLinearHighlightProtection(linear, compiled: c, threshold: 0.55)

        // 5. 若用户开启黑白开关：线性光通道权重 -> 单调影调曲线
        if c.isMonochrome {
            return CubeLUTGenerator.evaluateMonochromeLinear(linear, compiled: c)
        }

        // 6. OKLab 感知均匀空间：色相 / DIR 纯度 / Color Chrome 密度 / 单调影调曲线 / 亮度耦合饱和 / 分离色调
        return CubeLUTGenerator.finalizeInOKLab(linear, compiled: c)
    }
}
