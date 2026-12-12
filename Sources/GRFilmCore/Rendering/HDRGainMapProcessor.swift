import Foundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import Metal
import os

/// 在线性光 Display P3 空间执行 HDR Gain Map 重建与高光延展的 GPU/CPU 处理器内核：
/// - 保持胶片 LUT 对暗部、中间调、黑白通道纯度、颗粒与暗角的精准控制
/// - 仅从传感器的光学 HDR/SDR 高光比（或高光合成曲线）安全恢复超过 1.0 的线性亮度余量
public final class HDRReconstructProcessorKernel: CIImageProcessorKernel {
    private enum Mode: Int {
        case optical = 0
        case synthetic = 1
    }

    private struct OpticalUniforms {
        var maxHeadroom: Float
        var gainStrength: Float
        var offset0: SIMD2<Int32>
        var offset1: SIMD2<Int32>
        var offset2: SIMD2<Int32>
    }

    private struct SyntheticUniforms {
        var syntheticHeadroom: Float
        var _pad: Float = 0
        var offset0: SIMD2<Int32>
    }

    private struct PipelineBundle: @unchecked Sendable {
        let optical: MTLComputePipelineState
        let synthetic: MTLComputePipelineState
    }

    private static let pipelineCache = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: PipelineBundle]())

    private static let metalShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct OpticalUniforms {
        float maxHeadroom;
        float gainStrength;
        int2 offset0;
        int2 offset1;
        int2 offset2;
    };

    struct SyntheticUniforms {
        float syntheticHeadroom;
        float _pad;
        int2 offset0;
    };

    constant float3 kP3Luma = float3(0.22897456f, 0.69173852f, 0.07928691f);

    inline uint2 clampedCoord(int2 base, int2 offset, texture2d<float, access::read> tex) {
        int2 c = clamp(base + offset, int2(0), int2(int(tex.get_width()) - 1, int(tex.get_height()) - 1));
        return uint2(c);
    }

    inline float max3(float3 v) {
        return max(v.x, max(v.y, v.z));
    }

    inline float3 applyHighlightPathToWhite(float3 rgb) {
        float peak = max3(rgb);
        if (peak <= 1.0f) {
            return rgb;
        }
        float over = peak - 1.0f;
        float desat = 0.42f * (over / (over + 1.25f));
        float targetWhite = mix(dot(rgb, kP3Luma), peak, 0.72f);
        return mix(rgb, float3(targetWhite), desat);
    }

    kernel void reconstructOpticalHDR(
        texture2d<float, access::read> gradedSDRTex [[texture(0)]],
        texture2d<float, access::read> baseSDRTex   [[texture(1)]],
        texture2d<float, access::read> baseHDRTex   [[texture(2)]],
        texture2d<float, access::write> outTex      [[texture(3)]],
        constant OpticalUniforms& u                 [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
            return;
        }
        int2 base = int2(gid);
        float4 gradedSample = gradedSDRTex.read(clampedCoord(base, u.offset0, gradedSDRTex));
        float3 gradedSDR = max(gradedSample.rgb, 0.0f);
        float3 baseSDR   = max(baseSDRTex.read(clampedCoord(base, u.offset1, baseSDRTex)).rgb, 0.0f);
        float3 baseHDR   = max(baseHDRTex.read(clampedCoord(base, u.offset2, baseHDRTex)).rgb, 0.0f);

        float yBaseSDR = max(dot(baseSDR, kP3Luma), max3(baseSDR) * 0.65f);
        float yBaseHDR = max(dot(baseHDR, kP3Luma), max3(baseHDR) * 0.65f);

        float rawRatio = max(1.0f, (yBaseHDR + 0.02f) / (max(yBaseSDR, 0.02f) + 0.02f));
        float hdrGate = smoothstep(0.30f, 0.72f, max(yBaseSDR, yBaseHDR * 0.5f));
        float gradedPeak = max3(gradedSDR);
        float gradedGate = smoothstep(0.10f, 0.45f, gradedPeak);

        float excess = max(0.0f, rawRatio - 1.0f) * hdrGate * gradedGate * u.gainStrength;
        float cap = max(0.01f, u.maxHeadroom - 1.0f);
        float gain = 1.0f + (cap * excess) / (cap + excess);

        float3 outRGB = gradedSDR * gain;
        float peak = max3(outRGB);
        if (peak > u.maxHeadroom && peak > 1e-5f) {
            outRGB *= (u.maxHeadroom / peak);
        }
        outRGB = applyHighlightPathToWhite(outRGB);
        outTex.write(float4(outRGB, gradedSample.a), gid);
    }

    kernel void reconstructSyntheticHDR(
        texture2d<float, access::read> gradedSDRTex [[texture(0)]],
        texture2d<float, access::write> outTex      [[texture(1)]],
        constant SyntheticUniforms& u               [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
            return;
        }
        int2 base = int2(gid);
        float4 gradedSample = gradedSDRTex.read(clampedCoord(base, u.offset0, gradedSDRTex));
        float3 gradedSDR = max(gradedSample.rgb, 0.0f);

        float yGraded = max(dot(gradedSDR, kP3Luma), max3(gradedSDR) * 0.72f);
        float t = clamp((yGraded - 0.58f) / 0.42f, 0.0f, 1.0f);
        float s = t * t * (3.0f - 2.0f * t);
        float gain = 1.0f + max(0.0f, u.syntheticHeadroom - 1.0f) * pow(s, 1.6f);

        float3 outRGB = applyHighlightPathToWhite(gradedSDR * gain);
        outTex.write(float4(outRGB, gradedSample.a), gid);
    }
    """

    public override class var outputFormat: CIFormat { .RGBAf }

    public override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }

    public override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        outputRect
    }

    public override class var synchronizeInputs: Bool { false }

    /// 光学 HDR 重建：按原底片 HDR/SDR 真实高光比率，在胶片调色基础上恢复超过 1.0 的线性亮度
    public static func applyOptical(
        gradedSDR: CIImage,
        baseSDR: CIImage,
        baseHDR: CIImage,
        maxHeadroom: Float,
        gainStrength: Float
    ) -> CIImage {
        let extent = gradedSDR.extent
        guard !extent.isEmpty, !extent.isInfinite else { return gradedSDR }

        let normGraded = normalizeOrigin(gradedSDR, extent: extent)
        let normBaseSDR = normalizeOrigin(baseSDR, extent: baseSDR.extent)
            .clampedToExtent()
            .cropped(to: CGRect(origin: .zero, size: extent.size))
        let normBaseHDR = normalizeOrigin(baseHDR, extent: baseHDR.extent)
            .clampedToExtent()
            .cropped(to: CGRect(origin: .zero, size: extent.size))

        let outRect = CGRect(origin: .zero, size: extent.size)
        let args: [String: Any] = [
            "mode": Mode.optical.rawValue,
            "maxHeadroom": max(1.0, maxHeadroom),
            "gainStrength": min(1.5, max(0.0, gainStrength))
        ]
        return (try? apply(
            withExtent: outRect,
            inputs: [normGraded, normBaseSDR, normBaseHDR],
            arguments: args
        )) ?? gradedSDR
    }

    /// 无原生 Gain Map 时的高光延展：保持暗部与中间调 1:1 零改动，仅对 > 0.58 线性高亮区做平滑辉光延展
    public static func applySynthetic(
        gradedSDR: CIImage,
        syntheticHeadroom: Float
    ) -> CIImage {
        let extent = gradedSDR.extent
        guard !extent.isEmpty, !extent.isInfinite, syntheticHeadroom > 1.02 else { return gradedSDR }

        let normGraded = normalizeOrigin(gradedSDR, extent: extent)
        let outRect = CGRect(origin: .zero, size: extent.size)
        let args: [String: Any] = [
            "mode": Mode.synthetic.rawValue,
            "syntheticHeadroom": max(1.0, syntheticHeadroom)
        ]
        return (try? apply(
            withExtent: outRect,
            inputs: [normGraded],
            arguments: args
        )) ?? gradedSDR
    }

    public override class func process(
        with inputs: [CIImageProcessorInput]?,
        arguments: [String: Any]?,
        output: CIImageProcessorOutput
    ) throws {
        guard let inputs, !inputs.isEmpty else { return }
        let modeRaw = (arguments?["mode"] as? Int) ?? Mode.optical.rawValue
        let mode = Mode(rawValue: modeRaw) ?? .optical
        let maxHeadroom = max(1.0, (arguments?["maxHeadroom"] as? Float) ?? 2.2)
        let gainStrength = min(1.5, max(0.0, (arguments?["gainStrength"] as? Float) ?? 0.85))
        let syntheticHeadroom = max(1.0, (arguments?["syntheticHeadroom"] as? Float) ?? 1.65)

        if let cmdBuf = output.metalCommandBuffer,
           let outTex = output.metalTexture,
           let pipelines = compiledPipelines(for: outTex.device) {
            let didRunGPU = encodeMetal(
                mode: mode,
                inputs: inputs,
                output: output,
                outTex: outTex,
                commandBuffer: cmdBuf,
                pipelines: pipelines,
                maxHeadroom: maxHeadroom,
                gainStrength: gainStrength,
                syntheticHeadroom: syntheticHeadroom
            )
            if didRunGPU {
                return
            }
        }

        processCPU(
            mode: mode,
            inputs: inputs,
            output: output,
            maxHeadroom: maxHeadroom,
            gainStrength: gainStrength,
            syntheticHeadroom: syntheticHeadroom
        )
    }

    // MARK: - Metal GPU 加速路径

    private static func compiledPipelines(for device: MTLDevice) -> PipelineBundle? {
        let key = ObjectIdentifier(device)
        if let cached = pipelineCache.withLock({ $0[key] }) {
            return cached
        }
        guard let library = try? device.makeLibrary(source: metalShaderSource, options: nil),
              let opticalFn = library.makeFunction(name: "reconstructOpticalHDR"),
              let syntheticFn = library.makeFunction(name: "reconstructSyntheticHDR"),
              let opticalPSO = try? device.makeComputePipelineState(function: opticalFn),
              let syntheticPSO = try? device.makeComputePipelineState(function: syntheticFn) else {
            return nil
        }
        let bundle = PipelineBundle(optical: opticalPSO, synthetic: syntheticPSO)
        pipelineCache.withLock { $0[key] = bundle }
        return bundle
    }

    private static func pixelOffset(outputRegion: CGRect, inputRegion: CGRect) -> SIMD2<Int32> {
        // Core Image 纹理 row 0 对应 region.maxY，x 对应 region.origin.x
        let ox = Int32((outputRegion.origin.x - inputRegion.origin.x).rounded())
        let oy = Int32((inputRegion.maxY - outputRegion.maxY).rounded())
        return SIMD2<Int32>(ox, oy)
    }

    private static func encodeMetal(
        mode: Mode,
        inputs: [CIImageProcessorInput],
        output: CIImageProcessorOutput,
        outTex: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        pipelines: PipelineBundle,
        maxHeadroom: Float,
        gainStrength: Float,
        syntheticHeadroom: Float
    ) -> Bool {
        switch mode {
        case .optical:
            guard inputs.count >= 3,
                  let tex0 = inputs[0].metalTexture,
                  let tex1 = inputs[1].metalTexture,
                  let tex2 = inputs[2].metalTexture,
                  let encoder = commandBuffer.makeComputeCommandEncoder() else {
                return false
            }
            var uniforms = OpticalUniforms(
                maxHeadroom: maxHeadroom,
                gainStrength: gainStrength,
                offset0: pixelOffset(outputRegion: output.region, inputRegion: inputs[0].region),
                offset1: pixelOffset(outputRegion: output.region, inputRegion: inputs[1].region),
                offset2: pixelOffset(outputRegion: output.region, inputRegion: inputs[2].region)
            )
            encoder.setComputePipelineState(pipelines.optical)
            encoder.setTexture(tex0, index: 0)
            encoder.setTexture(tex1, index: 1)
            encoder.setTexture(tex2, index: 2)
            encoder.setTexture(outTex, index: 3)
            encoder.setBytes(&uniforms, length: MemoryLayout<OpticalUniforms>.stride, index: 0)
            dispatchThreads(encoder: encoder, pipeline: pipelines.optical, width: outTex.width, height: outTex.height)
            encoder.endEncoding()
            return true

        case .synthetic:
            guard let tex0 = inputs[0].metalTexture,
                  let encoder = commandBuffer.makeComputeCommandEncoder() else {
                return false
            }
            var uniforms = SyntheticUniforms(
                syntheticHeadroom: syntheticHeadroom,
                offset0: pixelOffset(outputRegion: output.region, inputRegion: inputs[0].region)
            )
            encoder.setComputePipelineState(pipelines.synthetic)
            encoder.setTexture(tex0, index: 0)
            encoder.setTexture(outTex, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<SyntheticUniforms>.stride, index: 0)
            dispatchThreads(encoder: encoder, pipeline: pipelines.synthetic, width: outTex.width, height: outTex.height)
            encoder.endEncoding()
            return true
        }
    }

    private static func dispatchThreads(
        encoder: MTLComputeCommandEncoder,
        pipeline: MTLComputePipelineState,
        width: Int,
        height: Int
    ) {
        let w = max(1, min(16, pipeline.threadExecutionWidth))
        let h = max(1, min(16, pipeline.maxTotalThreadsPerThreadgroup / w))
        let threadsPerGroup = MTLSize(width: w, height: h, depth: 1)
        let gridSize = MTLSize(width: width, height: height, depth: 1)
        encoder.dispatchThreads(gridSize, threadsPerThreadgroup: threadsPerGroup)
    }

    // MARK: - 纯 Swift CPU 回退路径

    private static func processCPU(
        mode: Mode,
        inputs: [CIImageProcessorInput],
        output: CIImageProcessorOutput,
        maxHeadroom: Float,
        gainStrength: Float,
        syntheticHeadroom: Float
    ) {
        let outW = Int(output.region.width)
        let outH = Int(output.region.height)
        guard outW > 0, outH > 0 else { return }

        let outPtr = output.baseAddress.assumingMemoryBound(to: Float.self)
        let outFPR = output.bytesPerRow / MemoryLayout<Float>.size

        let inp0 = inputs[0]
        let ptr0 = inp0.baseAddress.assumingMemoryBound(to: Float.self)
        let fpr0 = inp0.bytesPerRow / MemoryLayout<Float>.size
        let w0 = max(1, Int(inp0.region.width))
        let h0 = max(1, Int(inp0.region.height))
        let off0 = pixelOffset(outputRegion: output.region, inputRegion: inp0.region)

        @inline(__always)
        func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
            let t = min(1.0, max(0.0, (x - e0) / max(1e-5, e1 - e0)))
            return t * t * (3.0 - 2.0 * t)
        }

        let lwR: Float = 0.22897456
        let lwG: Float = 0.69173852
        let lwB: Float = 0.07928691

        @inline(__always)
        func applyHighlightPathToWhite(_ r: Float, _ g: Float, _ b: Float) -> (Float, Float, Float) {
            let peak = max(r, max(g, b))
            guard peak > 1.0 else { return (r, g, b) }
            let over = peak - 1.0
            let desat = 0.42 * (over / (over + 1.25))
            let luma = r * lwR + g * lwG + b * lwB
            let targetWhite = luma + (peak - luma) * 0.72
            return (
                r + (targetWhite - r) * desat,
                g + (targetWhite - g) * desat,
                b + (targetWhite - b) * desat
            )
        }

        if mode == .optical, inputs.count >= 3 {
            let inp1 = inputs[1]
            let inp2 = inputs[2]
            let ptr1 = inp1.baseAddress.assumingMemoryBound(to: Float.self)
            let ptr2 = inp2.baseAddress.assumingMemoryBound(to: Float.self)
            let fpr1 = inp1.bytesPerRow / MemoryLayout<Float>.size
            let fpr2 = inp2.bytesPerRow / MemoryLayout<Float>.size
            let w1 = max(1, Int(inp1.region.width))
            let h1 = max(1, Int(inp1.region.height))
            let w2 = max(1, Int(inp2.region.width))
            let h2 = max(1, Int(inp2.region.height))
            let off1 = pixelOffset(outputRegion: output.region, inputRegion: inp1.region)
            let off2 = pixelOffset(outputRegion: output.region, inputRegion: inp2.region)
            let cap = max(0.01, maxHeadroom - 1.0)

            for y in 0..<outH {
                let y0 = min(h0 - 1, max(0, y + Int(off0.y)))
                let y1 = min(h1 - 1, max(0, y + Int(off1.y)))
                let y2 = min(h2 - 1, max(0, y + Int(off2.y)))
                let outRow = outPtr.advanced(by: y * outFPR)
                let row0 = ptr0.advanced(by: y0 * fpr0)
                let row1 = ptr1.advanced(by: y1 * fpr1)
                let row2 = ptr2.advanced(by: y2 * fpr2)

                for x in 0..<outW {
                    let x0 = min(w0 - 1, max(0, x + Int(off0.x))) * 4
                    let x1 = min(w1 - 1, max(0, x + Int(off1.x))) * 4
                    let x2 = min(w2 - 1, max(0, x + Int(off2.x))) * 4

                    let gr = max(0.0, row0[x0])
                    let gg = max(0.0, row0[x0 + 1])
                    let gb = max(0.0, row0[x0 + 2])
                    let ga = row0[x0 + 3]

                    let sr = max(0.0, row1[x1])
                    let sg = max(0.0, row1[x1 + 1])
                    let sb = max(0.0, row1[x1 + 2])

                    let hr = max(0.0, row2[x2])
                    let hg = max(0.0, row2[x2 + 1])
                    let hb = max(0.0, row2[x2 + 2])

                    let yBaseSDR = max(sr * lwR + sg * lwG + sb * lwB, max(sr, max(sg, sb)) * 0.65)
                    let yBaseHDR = max(hr * lwR + hg * lwG + hb * lwB, max(hr, max(hg, hb)) * 0.65)
                    let rawRatio = max(1.0, (yBaseHDR + 0.02) / (max(yBaseSDR, 0.02) + 0.02))
                    let hdrGate = smoothstep(0.30, 0.72, max(yBaseSDR, yBaseHDR * 0.5))
                    let gradedPeak = max(gr, max(gg, gb))
                    let gradedGate = smoothstep(0.10, 0.45, gradedPeak)

                    let excess = max(0.0, rawRatio - 1.0) * hdrGate * gradedGate * gainStrength
                    let gain = 1.0 + (cap * excess) / (cap + excess)

                    var or = gr * gain
                    var og = gg * gain
                    var ob = gb * gain
                    let outPeak = max(or, max(og, ob))
                    if outPeak > maxHeadroom && outPeak > 1e-5 {
                        let s = maxHeadroom / outPeak
                        or *= s
                        og *= s
                        ob *= s
                    }
                    (or, og, ob) = applyHighlightPathToWhite(or, og, ob)

                    let ox = x * 4
                    outRow[ox]     = or
                    outRow[ox + 1] = og
                    outRow[ox + 2] = ob
                    outRow[ox + 3] = ga
                }
            }
        } else {
            let headDelta = max(0.0, syntheticHeadroom - 1.0)
            for y in 0..<outH {
                let y0 = min(h0 - 1, max(0, y + Int(off0.y)))
                let outRow = outPtr.advanced(by: y * outFPR)
                let row0 = ptr0.advanced(by: y0 * fpr0)
                for x in 0..<outW {
                    let x0 = min(w0 - 1, max(0, x + Int(off0.x))) * 4
                    let gr = max(0.0, row0[x0])
                    let gg = max(0.0, row0[x0 + 1])
                    let gb = max(0.0, row0[x0 + 2])
                    let ga = row0[x0 + 3]

                    let yGraded = max(gr * lwR + gg * lwG + gb * lwB, max(gr, max(gg, gb)) * 0.72)
                    let t = min(1.0, max(0.0, (yGraded - 0.58) / 0.42))
                    let s = t * t * (3.0 - 2.0 * t)
                    let gain = 1.0 + headDelta * powf(s, 1.6)

                    let (or, og, ob) = applyHighlightPathToWhite(gr * gain, gg * gain, gb * gain)
                    let ox = x * 4
                    outRow[ox]     = or
                    outRow[ox + 1] = og
                    outRow[ox + 2] = ob
                    outRow[ox + 3] = ga
                }
            }
        }
    }

    private static func normalizeOrigin(_ image: CIImage, extent: CGRect) -> CIImage {
        if extent.origin == .zero {
            return image.cropped(to: extent)
        }
        return image
            .cropped(to: extent)
            .transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
    }
}

/// HDR 增益图检测、线性高光峰值测算与向后兼容色调映射工具
public enum HDRPipelineHelper {
    /// 检测图像容器内是否内嵌 ISO 21496-1 或 Apple HDR Gain Map
    public static func hasEmbeddedGainMap(in data: Data) -> Bool {
        guard let src = CGImageSourceCreateWithData(
            data as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ) else {
            return false
        }
        return hasEmbeddedGainMap(in: src)
    }

    public static func hasEmbeddedGainMap(in source: CGImageSource) -> Bool {
        if #available(iOS 18.0, macOS 15.0, *) {
            if CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeISOGainMap) != nil {
                return true
            }
        }
        return CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil
    }

    /// 快速测算图像在线性工作空间内的峰值亮度余量（供 HDR Gain Map 元数据与 UI 遥测使用）
    public static func measureLinearPeak(
        of image: CIImage,
        using ciContext: CIContext,
        workingColorSpace: CGColorSpace
    ) -> Float {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else { return 1.0 }

        let normalized = extent.origin == .zero
            ? image
            : image.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))

        let longest = max(extent.width, extent.height)
        let scale = min(1.0, 256.0 / max(1.0, longest))
        let scaledW = max(1, Int((extent.width * scale).rounded()))
        let scaledH = max(1, Int((extent.height * scale).rounded()))
        let scaledRect = CGRect(x: 0, y: 0, width: scaledW, height: scaledH)

        let scaledImage = normalized
            .transformed(by: CGAffineTransform(
                scaleX: CGFloat(scaledW) / max(1.0, extent.width),
                y: CGFloat(scaledH) / max(1.0, extent.height)
            ))
            .cropped(to: scaledRect)

        let areaMax = CIFilter.areaMaximum()
        areaMax.inputImage = scaledImage
        areaMax.extent = scaledRect

        guard let maxImg = areaMax.outputImage else { return 1.0 }

        var pixel = [Float](repeating: 0, count: 4)
        let rowBytes = 4 * MemoryLayout<Float>.size
        pixel.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            ciContext.render(
                maxImg,
                toBitmap: base,
                rowBytes: rowBytes,
                bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                format: .RGBAf,
                colorSpace: workingColorSpace
            )
        }
        let peak = max(pixel[0], max(pixel[1], pixel[2]))
        return peak.isFinite ? max(1.0, peak) : 1.0
    }

    /// 将高动态范围线性图像安全压回 SDR（供缩略图与旧系统回退使用）
    public static func toneMapToSDR(_ linearHDR: CIImage) -> CIImage {
        let extent = linearHDR.extent
        guard !extent.isEmpty, !extent.isInfinite else { return linearHDR }

        if #available(iOS 18.0, macOS 15.0, *) {
            let toneMap = CIFilter.toneMapHeadroom()
            toneMap.inputImage = linearHDR
            toneMap.targetHeadroom = 1.0
            if let out = toneMap.outputImage {
                return out.cropped(to: extent)
            }
        }

        return LinearRAWConditionerKernel.applySDRCondition(
            to: linearHDR,
            knee: 0.80,
            desaturation: 0.45
        ).cropped(to: extent)
    }
}
