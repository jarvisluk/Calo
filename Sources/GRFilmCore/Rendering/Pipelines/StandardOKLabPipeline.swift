import Foundation
import simd

internal enum StandardOKLabPipeline {
    @inline(__always)
    static func evaluate(encoded input: SIMD3<Float>, compiled c: CubeLUTGenerator.CompiledRecipe) -> SIMD3<Float> {
        var linear = CubeLUTGenerator.srgbToLinear(simd_clamp(input, .zero, SIMD3<Float>(repeating: 1.0)))

        linear = CubeLUTGenerator.applyExposureAndWB(linear, compiled: c)

        linear = CubeLUTGenerator.applyColorMatrix(linear, compiled: c)

        linear = CubeLUTGenerator.applyLinearHighlightProtection(linear, compiled: c, threshold: 0.55)

        if c.isMonochrome {
            return CubeLUTGenerator.evaluateMonochromeLinear(linear, compiled: c)
        }

        return CubeLUTGenerator.finalizeInOKLab(linear, compiled: c)
    }
}
