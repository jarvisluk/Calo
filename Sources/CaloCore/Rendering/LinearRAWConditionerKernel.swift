import Foundation
import CoreGraphics
import CoreImage
import Metal
import os
import simd

public struct RAWDecodeProfile: Equatable, Sendable {
    public let boostAmount: Float
    public let boostShadowAmount: Float
    public let localToneMapAmount: Float
    public let exposure: Float
    public let sharpnessAmount: Float
    public let contrastAmount: Float
    public let detailAmount: Float
    public let luminanceNoiseReductionAmount: Float
    public let colorNoiseReductionAmount: Float
    public let extendedDynamicRangeAmount: Float
    public let softKneeThreshold: Float
    public let highlightDesaturation: Float

    public static func resolve(
        isProRAW: Bool,
        mode: RAWDevelopMode,
        pipeline: FilmColorPipeline,
        iso: Float?,
        hdrMode: PhotoHDRMode,
        appleFusionStrength: Float = 0.65
    ) -> RAWDecodeProfile {
        let clampedISO = max(25.0, min(25600.0, (iso?.isFinite == true && (iso ?? 0) > 0) ? (iso ?? 100.0) : 100.0))
        let isoStopsAbove100 = max(0.0, log2f(clampedISO / 100.0))

        let colorNR: Float = isProRAW
            ? min(0.45, max(0.18, 0.20 + 0.055 * isoStopsAbove100))
            : min(0.75, max(0.22, 0.22 + 0.125 * isoStopsAbove100))

        let lumaNR: Float
        switch mode {
        case .cleanFilmic:
            lumaNR = isProRAW
                ? min(0.10, 0.04 + 0.015 * isoStopsAbove100)
                : min(0.14, 0.06 + 0.020 * isoStopsAbove100)
        case .pureLinear:
            lumaNR = 0.0
        }

        let edrAmount: Float = hdrMode.isEnabled ? max(1.0, hdrMode.rawEDRAmount) : 1.0
        let fusion = min(1.0, max(0.0, appleFusionStrength))

        let boostAmount: Float
        let localToneMapAmount: Float
        let exposure: Float
        let sharpnessAmount: Float
        let detailAmount: Float
        let softKneeThreshold: Float
        let highlightDesaturation: Float

        switch mode {
        case .cleanFilmic:
            if isProRAW {
                switch pipeline {
                case .appleNatural:
                    boostAmount = 0.35 + 0.65 * fusion
                    localToneMapAmount = 0.95 * fusion
                    exposure = 0.0
                    sharpnessAmount = 0.25 * fusion
                    detailAmount = 0.75 * fusion
                case .appleAutoEnhance:
                    boostAmount = 0.35 + 0.60 * fusion
                    localToneMapAmount = 0.85 * fusion
                    exposure = 0.0
                    sharpnessAmount = 0.20 * fusion
                    detailAmount = 0.65 * fusion
                case .appleRichContrast:
                    boostAmount = 0.35 + 0.65 * fusion
                    localToneMapAmount = 0.78 * fusion
                    exposure = 0.0
                    sharpnessAmount = 0.30 * fusion
                    detailAmount = 0.80 * fusion
                case .appleNeutralMono:
                    boostAmount = 0.35 + 0.65 * fusion
                    localToneMapAmount = 0.88 * fusion
                    exposure = 0.0
                    sharpnessAmount = 0.26 * fusion
                    detailAmount = 0.72 * fusion
                default:
                    boostAmount = 1.0
                    localToneMapAmount = pipeline.prefersSceneReferredRAW ? 0.34 : 0.48
                    exposure = pipeline.prefersSceneReferredRAW ? 0.06 : 0.0
                    sharpnessAmount = 0.0
                    detailAmount = 0.0
                }
            } else {
                switch pipeline {
                case .appleNatural, .appleRichContrast, .appleNeutralMono:
                    boostAmount = 0.30 + 0.65 * fusion
                    exposure = 0.0
                    sharpnessAmount = 0.0
                    detailAmount = 0.45 * fusion
                case .appleAutoEnhance:
                    boostAmount = 0.30 + 0.60 * fusion
                    exposure = 0.0
                    sharpnessAmount = 0.0
                    detailAmount = 0.40 * fusion
                default:
                    boostAmount = pipeline.prefersSceneReferredRAW ? 0.25 : 0.50
                    exposure = pipeline.prefersSceneReferredRAW ? 0.12 : 0.0
                    sharpnessAmount = 0.0
                    detailAmount = 0.0
                }
                localToneMapAmount = 0.0
            }
            softKneeThreshold = 0.80
            highlightDesaturation = 0.45

        case .pureLinear:
            boostAmount = 0.0
            localToneMapAmount = 0.0
            exposure = isProRAW ? 0.15 : 0.25
            sharpnessAmount = 0.0
            detailAmount = 0.0
            softKneeThreshold = 0.78
            highlightDesaturation = 0.42
        }

        return RAWDecodeProfile(
            boostAmount: boostAmount,
            boostShadowAmount: 1.0,
            localToneMapAmount: localToneMapAmount,
            exposure: exposure,
            sharpnessAmount: sharpnessAmount,
            contrastAmount: 0.0,
            detailAmount: detailAmount,
            luminanceNoiseReductionAmount: lumaNR,
            colorNoiseReductionAmount: colorNR,
            extendedDynamicRangeAmount: edrAmount,
            softKneeThreshold: softKneeThreshold,
            highlightDesaturation: highlightDesaturation
        )
    }
}

public final class LinearRAWConditionerKernel: CIImageProcessorKernel {
    private enum Mode: Int {
        case sdrCondition = 0
        case gamutOnly = 1
    }

    private struct Uniforms {
        var knee: Float
        var desaturation: Float
        var compressHighlights: Int32
        var _pad: Int32 = 0
        var offset0: SIMD2<Int32>
    }

    private struct PipelineBundle: @unchecked Sendable {
        let condition: MTLComputePipelineState
    }

    private static let pipelineCache = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: PipelineBundle]())

    private static let metalShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float knee;
        float desaturation;
        int compressHighlights;
        int _pad;
        int2 offset0;
    };

    constant float3 kP3Luma = float3(0.22897456f, 0.69173852f, 0.07928691f);

    inline uint2 clampedCoord(int2 base, int2 offset, texture2d<float, access::read> tex) {
        int2 c = clamp(base + offset, int2(0), int2(int(tex.get_width()) - 1, int(tex.get_height()) - 1));
        return uint2(c);
    }

    kernel void conditionLinearRAW(
        texture2d<float, access::read> inTex   [[texture(0)]],
        texture2d<float, access::write> outTex [[texture(1)]],
        constant Uniforms& u                   [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
            return;
        }
        int2 base = int2(gid);
        float4 sample = inTex.read(clampedCoord(base, u.offset0, inTex));
        float3 rgb = float3(
            isfinite(sample.r) ? sample.r : 0.0f,
            isfinite(sample.g) ? sample.g : 0.0f,
            isfinite(sample.b) ? sample.b : 0.0f
        );

        float minCh = min(rgb.x, min(rgb.y, rgb.z));
        if (minCh < 0.0f) {
            float y = max(0.0f, dot(rgb, kP3Luma));
            if (y > 1e-6f) {
                float blend = clamp(y / (y - minCh), 0.0f, 1.0f);
                rgb = float3(y) + (rgb - float3(y)) * blend;
            } else {
                rgb = float3(0.0f);
            }
            rgb = max(rgb, 0.0f);
        }

        if (u.compressHighlights != 0) {
            float peak = max(rgb.x, max(rgb.y, rgb.z));
            float t0 = clamp(u.knee, 0.50f, 0.95f);
            if (peak > t0) {
                float head = max(0.02f, 1.0f - t0);
                float normU = min(500.0f, (peak - t0) / head);
                float u15 = normU * sqrt(normU);
                float compressedPeak = t0 + head * (normU / pow(1.0f + u15, 2.0f / 3.0f));
                float scale = compressedPeak / peak;
                float3 scaled = rgb * scale;

                float desat = clamp(u.desaturation * (1.0f - scale), 0.0f, 0.85f);
                rgb = mix(scaled, float3(compressedPeak), desat);
            }
        }

        outTex.write(float4(rgb, sample.a), gid);
    }
    """

    public override class var outputFormat: CIFormat { .RGBAf }

    public override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }

    public override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        outputRect
    }

    public override class var synchronizeInputs: Bool { false }

    public static func applySDRCondition(
        to linearImage: CIImage,
        knee: Float = 0.80,
        desaturation: Float = 0.45
    ) -> CIImage {
        applyInternal(
            to: linearImage,
            mode: .sdrCondition,
            knee: knee,
            desaturation: desaturation
        )
    }

    public static func applyGamutOnly(to linearImage: CIImage) -> CIImage {
        applyInternal(
            to: linearImage,
            mode: .gamutOnly,
            knee: 0.80,
            desaturation: 0.0
        )
    }

    @inline(__always)
    public static func conditionLinearPixel(
        _ input: SIMD3<Float>,
        knee: Float = 0.80,
        desaturation: Float = 0.45,
        compressHighlights: Bool = true
    ) -> SIMD3<Float> {
        var rgb = SIMD3<Float>(
            input.x.isFinite ? input.x : 0.0,
            input.y.isFinite ? input.y : 0.0,
            input.z.isFinite ? input.z : 0.0
        )
        let minCh = min(rgb.x, min(rgb.y, rgb.z))
        if minCh < 0.0 {
            let y = max(0.0, rgb.x * 0.22897456 + rgb.y * 0.69173852 + rgb.z * 0.07928691)
            if y > 1e-6 {
                let blend = min(1.0, max(0.0, y / (y - minCh)))
                rgb = SIMD3<Float>(repeating: y) + (rgb - SIMD3<Float>(repeating: y)) * blend
            } else {
                rgb = .zero
            }
            rgb = simd_max(rgb, .zero)
        }

        if compressHighlights {
            let peak = max(rgb.x, max(rgb.y, rgb.z))
            let t0 = min(0.95, max(0.50, knee))
            if peak > t0 {
                let head = max(0.02, 1.0 - t0)
                let normU = min(500.0, (peak - t0) / head)
                let u15 = normU * sqrtf(normU)
                let compressedPeak = t0 + head * (normU / powf(1.0 + u15, 2.0 / 3.0))
                let scale = compressedPeak / peak
                let scaled = rgb * scale
                let desat = min(0.85, max(0.0, desaturation * (1.0 - scale)))
                rgb = scaled + (SIMD3<Float>(repeating: compressedPeak) - scaled) * desat
            }
        }
        return rgb
    }

    private static func applyInternal(
        to linearImage: CIImage,
        mode: Mode,
        knee: Float,
        desaturation: Float
    ) -> CIImage {
        let extent = linearImage.extent
        guard !extent.isEmpty, !extent.isInfinite else { return linearImage }

        let args: [String: Any] = [
            "mode": mode.rawValue,
            "knee": min(0.95, max(0.50, knee)),
            "desaturation": min(0.85, max(0.0, desaturation))
        ]
        return (try? apply(
            withExtent: extent,
            inputs: [linearImage],
            arguments: args
        )) ?? linearImage
    }

    public override class func process(
        with inputs: [CIImageProcessorInput]?,
        arguments: [String: Any]?,
        output: CIImageProcessorOutput
    ) throws {
        guard let input = inputs?.first else { return }
        let modeRaw = (arguments?["mode"] as? Int) ?? Mode.sdrCondition.rawValue
        let mode = Mode(rawValue: modeRaw) ?? .sdrCondition
        let knee = min(0.95, max(0.50, (arguments?["knee"] as? Float) ?? 0.80))
        let desaturation = min(0.85, max(0.0, (arguments?["desaturation"] as? Float) ?? 0.45))
        let compressHighlights = (mode == .sdrCondition)

        if let cmdBuf = output.metalCommandBuffer,
           let inTex = input.metalTexture,
           let outTex = output.metalTexture,
           let pipelines = compiledPipelines(for: outTex.device),
           let encoder = cmdBuf.makeComputeCommandEncoder() {
            var uniforms = Uniforms(
                knee: knee,
                desaturation: desaturation,
                compressHighlights: compressHighlights ? 1 : 0,
                offset0: pixelOffset(outputRegion: output.region, inputRegion: input.region)
            )
            encoder.setComputePipelineState(pipelines.condition)
            encoder.setTexture(inTex, index: 0)
            encoder.setTexture(outTex, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            let w = max(1, min(16, pipelines.condition.threadExecutionWidth))
            let h = max(1, min(16, pipelines.condition.maxTotalThreadsPerThreadgroup / w))
            encoder.dispatchThreads(
                MTLSize(width: outTex.width, height: outTex.height, depth: 1),
                threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1)
            )
            encoder.endEncoding()
            return
        }

        processCPU(
            input: input,
            output: output,
            knee: knee,
            desaturation: desaturation,
            compressHighlights: compressHighlights
        )
    }

    private static func compiledPipelines(for device: MTLDevice) -> PipelineBundle? {
        let key = ObjectIdentifier(device)
        if let cached = pipelineCache.withLock({ $0[key] }) {
            return cached
        }
        guard let library = try? device.makeLibrary(source: metalShaderSource, options: nil),
              let fn = library.makeFunction(name: "conditionLinearRAW"),
              let pso = try? device.makeComputePipelineState(function: fn) else {
            return nil
        }
        let bundle = PipelineBundle(condition: pso)
        pipelineCache.withLock { $0[key] = bundle }
        return bundle
    }

    private static func pixelOffset(outputRegion: CGRect, inputRegion: CGRect) -> SIMD2<Int32> {
        let ox = Int32((outputRegion.origin.x - inputRegion.origin.x).rounded())
        let oy = Int32((inputRegion.maxY - outputRegion.maxY).rounded())
        return SIMD2<Int32>(ox, oy)
    }

    private static func processCPU(
        input: CIImageProcessorInput,
        output: CIImageProcessorOutput,
        knee: Float,
        desaturation: Float,
        compressHighlights: Bool
    ) {
        let outW = Int(output.region.width)
        let outH = Int(output.region.height)
        guard outW > 0, outH > 0 else { return }

        let outPtr = output.baseAddress.assumingMemoryBound(to: Float.self)
        let outFPR = output.bytesPerRow / MemoryLayout<Float>.size
        let inPtr = input.baseAddress.assumingMemoryBound(to: Float.self)
        let inFPR = input.bytesPerRow / MemoryLayout<Float>.size
        let inW = max(1, Int(input.region.width))
        let inH = max(1, Int(input.region.height))
        let off = pixelOffset(outputRegion: output.region, inputRegion: input.region)

        for y in 0..<outH {
            let sy = min(inH - 1, max(0, y + Int(off.y)))
            let outRow = outPtr.advanced(by: y * outFPR)
            let inRow = inPtr.advanced(by: sy * inFPR)

            for x in 0..<outW {
                let sx = min(inW - 1, max(0, x + Int(off.x))) * 4
                let pixel = SIMD3<Float>(inRow[sx], inRow[sx + 1], inRow[sx + 2])
                let alpha = inRow[sx + 3]
                let mapped = conditionLinearPixel(
                    pixel,
                    knee: knee,
                    desaturation: desaturation,
                    compressHighlights: compressHighlights
                )
                let ox = x * 4
                outRow[ox]     = mapped.x
                outRow[ox + 1] = mapped.y
                outRow[ox + 2] = mapped.z
                outRow[ox + 3] = alpha
            }
        }
    }
}
