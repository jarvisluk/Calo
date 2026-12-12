import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import ImageIO
import Metal
#if canImport(MetalFX)
import MetalFX
#endif
import UniformTypeIdentifiers
import simd

/// 一次拍照冲洗产生的完整产物（单遍解码，零重复解 RAW，格式与扩展名严格一致）
public struct DevelopedPhotoBundle: Sendable {
    public let bakedData: Data
    public let bakedFileExtension: String
    public let masterJPEGData: Data
    public let masterPreviewCGImage: CGImage?
    public let thumbnailCGImage: CGImage?
    public let pixelSize: CGSize
    public let sourcePixelSize: CGSize
    public let isHDR: Bool
    public let hdrHeadroom: Float

    public init(
        bakedData: Data,
        bakedFileExtension: String,
        masterJPEGData: Data,
        masterPreviewCGImage: CGImage?,
        thumbnailCGImage: CGImage?,
        pixelSize: CGSize,
        sourcePixelSize: CGSize? = nil,
        isHDR: Bool = false,
        hdrHeadroom: Float = 1.0
    ) {
        self.bakedData = bakedData
        self.bakedFileExtension = bakedFileExtension
        self.masterJPEGData = masterJPEGData
        self.masterPreviewCGImage = masterPreviewCGImage
        self.thumbnailCGImage = thumbnailCGImage
        self.pixelSize = pixelSize
        self.sourcePixelSize = sourcePixelSize ?? pixelSize
        self.isHDR = isHDR
        self.hdrHeadroom = max(1.0, hdrHeadroom)
    }
}

/// 单遍解码得到的 SDR / 光学 HDR 源图像对（供静态直出冲印与全屏调色台复用）
public struct DecodedPhotoSources: @unchecked Sendable {
    public let sdr: CIImage
    public let hdr: CIImage?
    public let hasOpticalHDR: Bool
    public let legacyGainMap: CIImage?

    public init(
        sdr: CIImage,
        hdr: CIImage? = nil,
        hasOpticalHDR: Bool = false,
        legacyGainMap: CIImage? = nil
    ) {
        self.sdr = sdr
        self.hdr = hdr
        self.hasOpticalHDR = hasOpticalHDR
        self.legacyGainMap = legacyGainMap
    }
}

/// 统一 Metal + Core Image 广色域线性渲染管线（实时取景、静态直出、调色台、单测全部共用单一事实来源）
///
/// 关键设计遵循 Apple 官方 Core Image 最佳实践：
/// - `workingColorSpace`: `extendedLinearDisplayP3` + `.RGBAh`（16-bit 浮点线性光，保留 RAW 高光动态范围与 Display P3 广色域）
/// - `outputColorSpace`: `displayP3`（完整匹配 iPhone 摄像头与广色域 OLED 屏幕）
/// - 与 `MTKView` 共享同一个 `MTLDevice` 和 `MTLCommandQueue`（通过 `CIContext(mtlCommandQueue:)`）
/// - 导出 HEIC 严格使用无 Alpha 通道（`noneSkipLast`）并完整保留 EXIF / TIFF / GPS 元数据与 Display P3 ICC 配置文件
public final class FilmRenderPipeline: @unchecked Sendable {
    public let metalDevice: MTLDevice?
    public let commandQueue: MTLCommandQueue?
    public let ciContext: CIContext
    private let softwareFallbackContext: CIContext
    public let workingColorSpace: CGColorSpace
    public let outputColorSpace: CGColorSpace
    public let lutColorSpace: LUTColorSpace

    public init(
        metalDevice: MTLDevice? = MTLCreateSystemDefaultDevice(),
        lutColorSpace: LUTColorSpace = .displayP3
    ) {
        self.metalDevice = metalDevice
        self.commandQueue = metalDevice?.makeCommandQueue()
        self.lutColorSpace = lutColorSpace

        let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            ?? CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        let outSpace: CGColorSpace = {
            switch lutColorSpace {
            case .displayP3:
                return CGColorSpace(name: CGColorSpace.displayP3)
                    ?? CGColorSpace(name: CGColorSpace.sRGB)
                    ?? CGColorSpaceCreateDeviceRGB()
            case .sRGB:
                return CGColorSpace(name: CGColorSpace.sRGB)
                    ?? CGColorSpaceCreateDeviceRGB()
            }
        }()

        self.workingColorSpace = linearP3
        self.outputColorSpace = outSpace

        let options: [CIContextOption: Any] = [
            .workingColorSpace: linearP3,
            .workingFormat: CIFormat.RGBAh,
            .outputColorSpace: outSpace,
            .cacheIntermediates: false,
            .name: "GRFilmCamera.LinearP3CIContext"
        ]
        if let queue = self.commandQueue {
            self.ciContext = CIContext(mtlCommandQueue: queue, options: options)
        } else if let device = metalDevice {
            self.ciContext = CIContext(mtlDevice: device, options: options)
        } else {
            self.ciContext = CIContext(options: options)
        }

        self.softwareFallbackContext = CIContext(options: [
            .workingColorSpace: linearP3,
            .workingFormat: CIFormat.RGBAh,
            .outputColorSpace: outSpace,
            .useSoftwareRenderer: true
        ])
    }

    /// 当前 GPU 是否支持 Apple MetalFX 空间超分（用于 12MP 老机型或暗光回退的轻量边缘增强）
    public var supportsMetalFXSpatialScaling: Bool {
        #if canImport(MetalFX)
        if let device = metalDevice {
            return MTLFXSpatialScalerDescriptor.supportsDevice(device)
        }
        #endif
        return false
    }

    // MARK: - 0. 变焦中心裁切与线性光超分采样（48MP→12MP Lanczos 真超采样 / MetalFX 空间超分）
    public func applyZoomPostProcess(
        _ mode: ZoomPostProcessMode,
        to inputImage: CIImage
    ) -> CIImage {
        switch mode {
        case .none:
            return inputImage

        case .cropOnly(let factor):
            return centerCrop(inputImage, factor: factor)

        case .cropAndSupersample(let factor, let targetLongEdge, let allowMetalFXFallback):
            let originalSize = inputImage.extent.size
            let cropped = centerCrop(inputImage, factor: factor)
            let croppedSize = cropped.extent.size
            let croppedLongEdge = max(croppedSize.width, croppedSize.height)
            guard croppedLongEdge > 0 else { return cropped }

            // 1) 48MP 有效裁切像素高于目标长边（如 1.5× 裁出 5376×4032 > 4032）：在线性光下做 Lanczos 真超采样降采
            if croppedLongEdge > targetLongEdge + 1.0 {
                let scale = targetLongEdge / croppedLongEdge
                let targetSize = CGSize(
                    width: max(2.0, (croppedSize.width * scale).rounded()),
                    height: max(2.0, (croppedSize.height * scale).rounded())
                )
                return lanczosScale(cropped, to: targetSize)
            }

            // 2) 恰好 1:1 传感器原生像素（如 48MP 2× 裁出 4032×3024）：零插值直通
            if abs(croppedLongEdge - targetLongEdge) <= 1.0 {
                return cropped
            }

            // 3) 若系统因暗光/热节流实际回退到 12MP 底片，则平滑超分回原图尺寸，保证成片不缩水
            let originalLongEdge = max(originalSize.width, originalSize.height)
            let fallbackLongEdge = min(originalLongEdge, targetLongEdge)
            guard croppedLongEdge < fallbackLongEdge - 1.0 else {
                return cropped
            }
            let upScale = fallbackLongEdge / croppedLongEdge
            let targetSize = CGSize(
                width: max(2.0, (croppedSize.width * upScale).rounded()),
                height: max(2.0, (croppedSize.height * upScale).rounded())
            )
            if allowMetalFXFallback, let fxImage = metalFXUpscale(cropped, to: targetSize) {
                return fxImage
            }
            return lanczosScale(cropped, to: targetSize)

        case .cropAndUpscale(let factor, let useMetalFX):
            let originalExtent = inputImage.extent
            let targetSize = CGSize(
                width: max(2.0, originalExtent.width.rounded()),
                height: max(2.0, originalExtent.height.rounded())
            )
            let cropped = centerCrop(inputImage, factor: factor)
            guard cropped.extent.width < targetSize.width - 1.0
                    || cropped.extent.height < targetSize.height - 1.0 else {
                return cropped
            }
            if useMetalFX, let fxImage = metalFXUpscale(cropped, to: targetSize) {
                return fxImage
            }
            return lanczosScale(cropped, to: targetSize)
        }
    }

    public func centerCrop(_ image: CIImage, factor: CGFloat) -> CIImage {
        let extent = image.extent
        guard factor > 1.001, extent.width > 4, extent.height > 4 else {
            return image
        }
        let cropWidth = max(2.0, (extent.width / factor).rounded())
        let cropHeight = max(2.0, (extent.height / factor).rounded())
        let originX = extent.origin.x + ((extent.width - cropWidth) * 0.5).rounded()
        let originY = extent.origin.y + ((extent.height - cropHeight) * 0.5).rounded()
        let cropRect = CGRect(x: originX, y: originY, width: cropWidth, height: cropHeight)
            .intersection(extent)
        guard !cropRect.isEmpty else { return image }
        return image
            .cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y))
    }

    private func lanczosScale(_ image: CIImage, to targetSize: CGSize) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0, targetSize.width > 0, targetSize.height > 0 else {
            return image
        }
        let normalized = extent.origin == .zero
            ? image
            : image.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
        let scaleY = targetSize.height / extent.height
        let scaleX = targetSize.width / extent.width
        let aspectRatio = scaleX / max(1e-6, scaleY)

        let filter = CIFilter.lanczosScaleTransform()
        // 先 clamp 边缘避免 Lanczos 多瓣卷积将画外零值混入四边形成暗框
        filter.inputImage = normalized.clampedToExtent()
        filter.scale = Float(scaleY)
        filter.aspectRatio = Float(aspectRatio)

        let outRect = CGRect(origin: .zero, size: targetSize)
        if let scaled = filter.outputImage {
            return scaled.cropped(to: outRect)
        }
        return normalized
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .cropped(to: outRect)
    }

    private func metalFXUpscale(_ image: CIImage, to targetSize: CGSize) -> CIImage? {
        #if canImport(MetalFX)
        guard let device = metalDevice,
              let queue = commandQueue,
              MTLFXSpatialScalerDescriptor.supportsDevice(device) else {
            return nil
        }

        let extent = image.extent
        let inWidth = Int(extent.width.rounded())
        let inHeight = Int(extent.height.rounded())
        let outWidth = Int(targetSize.width.rounded())
        let outHeight = Int(targetSize.height.rounded())

        guard inWidth >= 16, inHeight >= 16,
              outWidth > inWidth, outHeight > inHeight,
              outWidth <= 8192, outHeight <= 8192 else {
            return nil
        }

        let pixelFormat: MTLPixelFormat = .rgba16Float
        let descriptor = MTLFXSpatialScalerDescriptor()
        descriptor.colorTextureFormat = pixelFormat
        descriptor.outputTextureFormat = pixelFormat
        descriptor.inputWidth = inWidth
        descriptor.inputHeight = inHeight
        descriptor.outputWidth = outWidth
        descriptor.outputHeight = outHeight
        descriptor.colorProcessingMode = .hdr

        guard let scaler = descriptor.makeSpatialScaler(device: device) else {
            return nil
        }

        let inTexDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: inWidth,
            height: inHeight,
            mipmapped: false
        )
        inTexDesc.storageMode = .private
        inTexDesc.usage = scaler.colorTextureUsage.union([.shaderWrite, .renderTarget])

        let outTexDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: outWidth,
            height: outHeight,
            mipmapped: false
        )
        outTexDesc.storageMode = .private
        outTexDesc.usage = scaler.outputTextureUsage.union([.shaderRead])

        guard let inTex = device.makeTexture(descriptor: inTexDesc),
              let outTex = device.makeTexture(descriptor: outTexDesc),
              let commandBuffer = queue.makeCommandBuffer() else {
            return nil
        }

        let normalized = extent.origin == .zero
            ? image
            : image.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))

        // 在线性 Display P3 16-bit 浮点空间送入 MetalFX Spatial Scaler，避免伽马空间锐化偏色
        ciContext.render(
            normalized,
            to: inTex,
            commandBuffer: commandBuffer,
            bounds: CGRect(x: 0, y: 0, width: inWidth, height: inHeight),
            colorSpace: workingColorSpace
        )

        scaler.colorTexture = inTex
        scaler.inputContentWidth = inWidth
        scaler.inputContentHeight = inHeight
        scaler.outputTexture = outTex
        scaler.encode(commandBuffer: commandBuffer)

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        guard commandBuffer.status == .completed else {
            return nil
        }

        return CIImage(
            mtlTexture: outTex,
            options: [.colorSpace: workingColorSpace]
        )?.cropped(to: CGRect(x: 0, y: 0, width: outWidth, height: outHeight))
        #else
        return nil
        #endif
    }

    // MARK: - 1. 核心胶片渲染图（Display P3 33³ 3D LUT + 可选干净空间光学特效）
    public func applyFilmRecipe(
        to inputImage: CIImage,
        recipe: FilmRecipe,
        prebakedCubeData: Data? = nil,
        lutDimension: Int = CubeLUTGenerator.defaultDimension,
        applySpatialEffects: Bool = true
    ) -> CIImage {
        let extent = inputImage.extent
        guard !extent.isEmpty, !extent.isInfinite else { return inputImage }

        // 无预设且无任何调节时直通原图，零 LUT 插值损耗、100% 保留 Display P3 原片像素
        if recipe == .neutral {
            return inputImage.cropped(to: extent)
        }

        let cubeData = prebakedCubeData ?? CubeLUTGenerator.bakeCoreImageCubeData(
            recipe: recipe,
            dimension: lutDimension,
            colorSpace: lutColorSpace
        )

        let colorCube = CIFilter.colorCubeWithColorSpace()
        colorCube.inputImage = inputImage
        colorCube.cubeDimension = Float(lutDimension)
        colorCube.cubeData = cubeData
        colorCube.colorSpace = outputColorSpace

        var image = (colorCube.outputImage ?? inputImage).cropped(to: extent)

        if applySpatialEffects && recipe.hasSpatialEffects {
            image = applyCleanSpatialEffects(to: image, extent: extent, recipe: recipe)
        }

        return image.cropped(to: extent)
    }

    /// 干净的空间光学特效（默认参数全为 0 不执行；仅在用户主动开启时以物理克制的方式叠加，绝不起雾泛灰）
    private func applyCleanSpatialEffects(to input: CIImage, extent: CGRect, recipe: FilmRecipe) -> CIImage {
        var current = input
        let maxEdge = max(extent.width, extent.height)

        // 1. 红光片基高光晕染（仅抽取 >0.90 极高亮红光区域做柔光叠加，暗部与中间调绝对零雾感）
        if recipe.halationAmount > 0.005 {
            let thresholdMatrix = CIFilter.colorMatrix()
            thresholdMatrix.inputImage = current
            // 将 [0.88, 1.0] 线性拉伸为 [0, 1]，低于 0.88 全部归零
            let gain: CGFloat = 6.5
            let bias: CGFloat = -0.88 * gain
            thresholdMatrix.rVector = CIVector(x: gain, y: 0, z: 0, w: 0)
            thresholdMatrix.gVector = CIVector(x: 0, y: gain * 0.18, z: 0, w: 0)
            thresholdMatrix.bVector = CIVector(x: 0, y: 0, z: gain * 0.03, w: 0)
            thresholdMatrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            thresholdMatrix.biasVector = CIVector(x: bias, y: bias * 0.18, z: bias * 0.03, w: 0)

            let clampedHi = CIFilter.colorClamp()
            clampedHi.inputImage = thresholdMatrix.outputImage
            clampedHi.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
            clampedHi.maxComponents = CIVector(x: 1, y: 0.25, z: 0.06, w: 1)

            if let hiImg = clampedHi.outputImage {
                let radius = Float(maxEdge) * max(0.004, min(0.04, recipe.halationRadius)) * 0.55
                let blur = CIFilter.gaussianBlur()
                blur.inputImage = hiImg.clampedToExtent()
                blur.radius = radius

                let strength = CGFloat(min(0.65, max(0.0, recipe.halationAmount))) * 0.42
                let scaleMatrix = CIFilter.colorMatrix()
                scaleMatrix.inputImage = blur.outputImage?.cropped(to: extent)
                scaleMatrix.rVector = CIVector(x: strength, y: 0, z: 0, w: 0)
                scaleMatrix.gVector = CIVector(x: 0, y: strength, z: 0, w: 0)
                scaleMatrix.bVector = CIVector(x: 0, y: 0, z: strength, w: 0)
                scaleMatrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)

                if let bloom = scaleMatrix.outputImage {
                    let screen = CIFilter.screenBlendMode()
                    screen.inputImage = bloom
                    screen.backgroundImage = current
                    if let blended = screen.outputImage {
                        current = blended.cropped(to: extent)
                    }
                }
            }
        }

        // 2. 纯单色亮度有机胶片颗粒（零彩噪、分辨率自适应粒度、柔光叠加保持纯黑与纯白洁净）
        if recipe.grainIntensity > 0.005 {
            let grainScale = max(1.0, (maxEdge / 1600.0) * CGFloat(max(0.5, min(2.5, recipe.grainSize))))
            if let noise = CIFilter.randomGenerator().outputImage {
                let scaledNoise = noise
                    .transformed(by: CGAffineTransform(scaleX: grainScale, y: grainScale))
                    .cropped(to: extent)

                let monoNoise = CIFilter.colorControls()
                monoNoise.inputImage = scaledNoise
                monoNoise.saturation = 0.0
                monoNoise.contrast = 1.0

                // 将噪声振幅克制在 0.5 ± alpha 的柔光安全区，绝不产生脏颗粒
                let alpha = CGFloat(min(0.85, max(0.0, recipe.grainIntensity))) * 0.16
                let alphaAdjust = CIFilter.colorMatrix()
                alphaAdjust.inputImage = monoNoise.outputImage
                alphaAdjust.rVector = CIVector(x: 1, y: 0, z: 0, w: 0)
                alphaAdjust.gVector = CIVector(x: 0, y: 1, z: 0, w: 0)
                alphaAdjust.bVector = CIVector(x: 0, y: 0, z: 1, w: 0)
                alphaAdjust.aVector = CIVector(x: 0, y: 0, z: 0, w: alpha)

                if let grainLayer = alphaAdjust.outputImage {
                    let softLight = CIFilter.softLightBlendMode()
                    softLight.inputImage = grainLayer
                    softLight.backgroundImage = current
                    if let grained = softLight.outputImage {
                        current = grained.cropped(to: extent)
                    }
                }
            }
        }

        // 3. 干净的镜头光学暗角
        if recipe.vignetteAmount > 0.005 {
            let vignette = CIFilter.vignette()
            vignette.inputImage = current
            vignette.intensity = min(1.5, max(0.0, recipe.vignetteAmount)) * 1.15
            vignette.radius = 1.65
            if let vigOut = vignette.outputImage {
                current = vigOut.cropped(to: extent)
            }
        }

        return current
    }

    // MARK: - 2. 实时相机取景帧处理（直接读取锁保护快照，零数组分配）
    public func processPreviewPixelBuffer(
        _ pixelBuffer: CVPixelBuffer,
        snapshot: ActivePresetRenderSnapshot
    ) -> CIImage {
        let baseImage = CIImage(cvPixelBuffer: pixelBuffer)
        return applyFilmRecipe(
            to: baseImage,
            recipe: snapshot.preset.recipe,
            prebakedCubeData: snapshot.cubeData,
            lutDimension: snapshot.lutDimension,
            applySpatialEffects: true
        )
    }

    // MARK: - 3. 调色台交互预览（支持 17³ 快速拖动预览、33³ 精细渲染、自适应 HDR 与直方图）
    public func renderGradedCGImage(
        from sourceCGImage: CGImage,
        recipe: FilmRecipe,
        prebakedCubeData: Data? = nil,
        lutDimension: Int = CubeLUTGenerator.defaultDimension
    ) -> CGImage? {
        let input = CIImage(cgImage: sourceCGImage)
        let output = applyFilmRecipe(
            to: input,
            recipe: recipe,
            prebakedCubeData: prebakedCubeData,
            lutDimension: lutDimension,
            applySpatialEffects: true
        )
        return materializeCGImage(from: output, extent: input.extent)
    }

    /// 调色台专用：同时输出经过胶片 LUT + 自适应 HDR 重建的显示图像与高精度直方图
    public func renderGradedPreviewCGImage(
        from sdrCGImage: CGImage,
        sourceHDRCIImage: CIImage? = nil,
        sourceSDRCIImage: CIImage? = nil,
        hasOpticalHDR: Bool = false,
        recipe: FilmRecipe,
        hdrMode: PhotoHDRMode = .off,
        prebakedCubeData: Data? = nil,
        lutDimension: Int = CubeLUTGenerator.defaultDimension
    ) -> (cgImage: CGImage, isHDR: Bool, headroom: Float, histogram: ImageHistogram)? {
        let sdrInput = sourceSDRCIImage ?? CIImage(cgImage: sdrCGImage)
        let extent = sdrInput.extent
        guard !extent.isEmpty, !extent.isInfinite else { return nil }

        let result = applyFilmRecipeWithHDR(
            toSDR: sdrInput,
            hdrInput: sourceHDRCIImage,
            hasOpticalHDR: hasOpticalHDR,
            recipe: recipe,
            hdrMode: hdrMode,
            prebakedCubeData: prebakedCubeData,
            lutDimension: lutDimension,
            applySpatialEffects: true
        )

        let isHDR = hdrMode.isEnabled && result.achievedHeadroom > 1.03
        let outExtent = result.sdr.extent

        let cgImage: CGImage?
        if isHDR {
            cgImage = materializeHDRCGImage(from: result.hdr, extent: outExtent)
                ?? materializeCGImage(from: result.sdr, extent: outExtent)
        } else {
            cgImage = materializeCGImage(from: result.sdr, extent: outExtent)
        }
        guard let resolvedCG = cgImage else { return nil }

        let histogram = HistogramCalculator.compute(
            from: isHDR ? result.hdr : result.sdr,
            using: ciContext,
            workingColorSpace: workingColorSpace,
            outputColorSpace: outputColorSpace,
            binCount: 128,
            includeHDR: isHDR
        )
        return (resolvedCG, isHDR, isHDR ? result.achievedHeadroom : 1.0, histogram)
    }

    /// 胶片管线 + 自适应 HDR 增益图线性高光重建（先精确套用胶片色彩科学，再在光学高光处注入线性余量）
    public func applyFilmRecipeWithHDR(
        toSDR sdrInput: CIImage,
        hdrInput: CIImage?,
        hasOpticalHDR: Bool,
        recipe: FilmRecipe,
        hdrMode: PhotoHDRMode,
        prebakedCubeData: Data? = nil,
        lutDimension: Int = CubeLUTGenerator.defaultDimension,
        applySpatialEffects: Bool = true
    ) -> (sdr: CIImage, hdr: CIImage, achievedHeadroom: Float) {
        let normalizedSDR = normalizeOrigin(sdrInput)
        let gradedSDR = normalizeOrigin(
            applyFilmRecipe(
                to: normalizedSDR,
                recipe: recipe,
                prebakedCubeData: prebakedCubeData,
                lutDimension: lutDimension,
                applySpatialEffects: applySpatialEffects
            )
        )

        guard hdrMode.isEnabled else {
            return (gradedSDR, gradedSDR, 1.0)
        }

        var gradedHDR: CIImage
        if hasOpticalHDR, let hdrIn = hdrInput {
            let normalizedHDR = normalizeOrigin(hdrIn)
            let sourcePeak = HDRPipelineHelper.measureLinearPeak(
                of: normalizedHDR,
                using: ciContext,
                workingColorSpace: workingColorSpace
            )
            if sourcePeak > 1.05 {
                gradedHDR = HDRReconstructProcessorKernel.applyOptical(
                    gradedSDR: gradedSDR,
                    baseSDR: normalizedSDR,
                    baseHDR: normalizedHDR,
                    maxHeadroom: hdrMode.maxHeadroom,
                    gainStrength: hdrMode.gainStrength
                )
            } else {
                gradedHDR = HDRReconstructProcessorKernel.applySynthetic(
                    gradedSDR: gradedSDR,
                    syntheticHeadroom: hdrMode.syntheticHeadroom
                )
            }
        } else {
            gradedHDR = HDRReconstructProcessorKernel.applySynthetic(
                gradedSDR: gradedSDR,
                syntheticHeadroom: hdrMode.syntheticHeadroom
            )
        }

        let measuredPeak = HDRPipelineHelper.measureLinearPeak(
            of: gradedHDR,
            using: ciContext,
            workingColorSpace: workingColorSpace
        )
        let achievedHeadroom = max(1.0, min(hdrMode.maxHeadroom, measuredPeak))
        if #available(iOS 18.0, macOS 15.0, *), achievedHeadroom > 1.03 {
            gradedHDR = attachHDRHeadroomMetadata(to: gradedHDR, headroom: achievedHeadroom)
        }

        return (gradedSDR, gradedHDR, achievedHeadroom)
    }

    private func attachHDRHeadroomMetadata(to image: CIImage, headroom: Float) -> CIImage {
        if #available(iOS 26.0, macOS 26.0, *) {
            return image.settingContentHeadroom(headroom)
        }
        return image
    }

    // MARK: - 4. 统一单遍解码（正确区分 HEIF / Apple ProRAW / 纯 Bayer RAW，同时支持光学 HDR 解码）
    public func decodeSourceImage(
        data: Data,
        isRAW: Bool,
        isProRAW: Bool = false
    ) -> CIImage? {
        if isRAW, let rawImage = decodeRAWImage(data: data, isProRAW: isProRAW, hdrEDRAmount: nil) {
            return rawImage
        }

        if let decoded = CIImage(data: data, options: [.applyOrientationProperty: true]) {
            return decoded
        }

        if let cgSrc = CGImageSourceCreateWithData(data as CFData, nil),
           let cgImg = CGImageSourceCreateImageAtIndex(cgSrc, 0, nil) {
            return CIImage(cgImage: cgImg)
        }
        return nil
    }

    /// 双路解码：同步获取标准动态范围 SDR 底片与光学高动态范围 HDR 底片（含 Gain Map / RAW EDR）
    public func decodeSourceImages(
        data: Data,
        isRAW: Bool,
        isProRAW: Bool = false,
        hdrMode: PhotoHDRMode = .standard
    ) -> DecodedPhotoSources? {
        guard let sdr = decodeSourceImage(data: data, isRAW: isRAW, isProRAW: isProRAW) else {
            return nil
        }

        guard hdrMode.isEnabled else {
            return DecodedPhotoSources(sdr: sdr, hdr: nil, hasOpticalHDR: false, legacyGainMap: nil)
        }

        if isRAW {
            let hdrRAW = decodeRAWImage(data: data, isProRAW: isProRAW, hdrEDRAmount: hdrMode.rawEDRAmount)
            return DecodedPhotoSources(
                sdr: sdr,
                hdr: hdrRAW,
                hasOpticalHDR: hdrRAW != nil,
                legacyGainMap: nil
            )
        }

        let hasGainMap = HDRPipelineHelper.hasEmbeddedGainMap(in: data)
        var hasHDRContainer = hasGainMap
        if !hasHDRContainer, #available(iOS 18.0, macOS 15.0, *) {
            if sdr.contentHeadroom > 1.03 {
                hasHDRContainer = true
            }
        }
        if !hasHDRContainer, let cs = sdr.colorSpace, CGColorSpaceUsesITUR_2100TF(cs) || cs.isHDR() {
            hasHDRContainer = true
        }

        guard hasHDRContainer else {
            return DecodedPhotoSources(sdr: sdr, hdr: nil, hasOpticalHDR: false, legacyGainMap: nil)
        }

        let expandedHDR = CIImage(data: data, options: [
            .applyOrientationProperty: true,
            .expandToHDR: true
        ])
        let legacyGainMap = CIImage(data: data, options: [
            .applyOrientationProperty: true,
            .auxiliaryHDRGainMap: true
        ])

        return DecodedPhotoSources(
            sdr: sdr,
            hdr: expandedHDR,
            hasOpticalHDR: expandedHDR != nil,
            legacyGainMap: legacyGainMap
        )
    }

    private func decodeRAWImage(
        data: Data,
        isProRAW: Bool,
        hdrEDRAmount: Float?
    ) -> CIImage? {
        guard let rawFilter = CIRAWFilter(imageData: data, identifierHint: "com.adobe.raw-image") else {
            return nil
        }
        rawFilter.isGamutMappingEnabled = true
        rawFilter.sharpnessAmount = 0.15

        if isProRAW {
            // Apple ProRAW 依赖内嵌的局部色调映射来维持与取景器一致的曝光宽容度，
            // 保留适中 0.65（而非粗暴归零），既消除过度 HDR 塑料感又避免暗部塌陷/高光死白
            rawFilter.localToneMapAmount = hdrEDRAmount != nil ? 0.55 : 0.65
            rawFilter.luminanceNoiseReductionAmount = 0.15
            rawFilter.colorNoiseReductionAmount = 0.35
        } else {
            // 纯 Bayer RAW：与 iPhone 实时预览/HEIF 曝光基准对齐，避免 CIRAWFilter 默认过度提亮暗部导致发亮发平
            rawFilter.boostAmount = 0.72
            rawFilter.boostShadowAmount = 0.0
            rawFilter.exposure = -0.18
            rawFilter.luminanceNoiseReductionAmount = 0.22
            rawFilter.colorNoiseReductionAmount = 0.45
        }

        if let edrAmount = hdrEDRAmount, edrAmount > 0.01 {
            rawFilter.extendedDynamicRangeAmount = edrAmount
            return rawFilter.outputImage
        }

        guard let decoded = rawFilter.outputImage else { return nil }
        // 温和收拢线性 RAW 超过 1.0 的极高光，使之平滑进入 3D LUT 而不硬切
        let highlightSoft = CIFilter.highlightShadowAdjust()
        highlightSoft.inputImage = decoded
        highlightSoft.highlightAmount = isProRAW ? 0.96 : 0.88
        highlightSoft.shadowAmount = 0.0
        return highlightSoft.outputImage?.cropped(to: decoded.extent) ?? decoded
    }

    // MARK: - 5. 静态拍摄单遍冲印（一次解码同时生成：无 Alpha 广色域 HEIC/HDR Gain Map 成片 + 副底片 + 缩略图）
    public func developCapturedPhoto(
        rawOrCompressedData: Data,
        isRAW: Bool,
        isProRAW: Bool = false,
        preset: FilmPreset,
        store: PresetStore,
        zoomPostProcess: ZoomPostProcessMode = .none,
        captureMetadata: PhotoCaptureMetadata? = nil,
        hdrMode: PhotoHDRMode = .off,
        exportQuality: Float = 0.90,
        masterMaxDimension: CGFloat = 2048,
        thumbnailMaxDimension: CGFloat = 320
    ) -> DevelopedPhotoBundle? {
        guard let decodedSources = decodeSourceImages(
            data: rawOrCompressedData,
            isRAW: isRAW,
            isProRAW: isProRAW,
            hdrMode: hdrMode
        ) else {
            return nil
        }

        let sourceExtent = decodedSources.sdr.extent
        guard sourceExtent.width > 0, sourceExtent.height > 0 else { return nil }

        // 1. 提取传感器原生 EXIF / TIFF / GPS / IPTC / MakerApple 元数据
        let rawMetadata = extractMetadataProperties(from: rawOrCompressedData, fallbackCIImage: decodedSources.sdr)

        // 2. 先做精确中心裁切与线性光超分采样，再套胶片 LUT 与空间特效（保证暗角/颗粒与取景器 1:1 所见即所得）
        let baseSDR = normalizeOrigin(applyZoomPostProcess(zoomPostProcess, to: decodedSources.sdr))
        let baseHDR = decodedSources.hdr.map { normalizeOrigin(applyZoomPostProcess(zoomPostProcess, to: $0)) }
        let baseLegacyGainMap = decodedSources.legacyGainMap.map {
            scaleAuxiliaryImage($0, toMatchSize: baseSDR.extent.size, cropFactor: zoomPostProcess.cropFactor)
        }
        let extent = baseSDR.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        // 3. 应用胶片直出管线（并在开启 HDR 时从传感器光学高光重建线性余量）
        let cube = store.cubeData(for: preset)
        let filmResult = applyFilmRecipeWithHDR(
            toSDR: baseSDR,
            hdrInput: baseHDR,
            hasOpticalHDR: decodedSources.hasOpticalHDR,
            recipe: preset.recipe,
            hdrMode: hdrMode,
            prebakedCubeData: cube,
            lutDimension: store.lutDimension,
            applySpatialEffects: true
        )
        let finalIsHDR = hdrMode.isEnabled && filmResult.achievedHeadroom > 1.03
        let finalHeadroom: Float = finalIsHDR ? filmResult.achievedHeadroom : 1.0

        // 4. 合并完整摄影元数据（GPS / 时区 / 像素尺寸 / 裁切焦距 / 白平衡 / HDR / 胶片配方与 IPTC）
        var resolvedMeta = captureMetadata ?? PhotoCaptureMetadata(
            presetName: preset.name,
            recipe: preset.recipe,
            captureFormat: isProRAW ? .proRAW : (isRAW ? .bayerRAW : .heif),
            softwareCropFactor: zoomPostProcess.cropFactor,
            colorSpaceName: lutColorSpace == .displayP3 ? "Display P3" : "sRGB",
            hdrMode: finalIsHDR ? hdrMode : .off,
            hdrHeadroom: finalIsHDR ? finalHeadroom : nil
        )
        resolvedMeta.hdrMode = finalIsHDR ? hdrMode : .off
        resolvedMeta.hdrHeadroom = finalIsHDR ? finalHeadroom : nil
        if resolvedMeta.softwareCropFactor <= 1.001 && zoomPostProcess.cropFactor > 1.001 {
            resolvedMeta.softwareCropFactor = zoomPostProcess.cropFactor
        }
        let finalMetadata = resolvedMeta.merge(into: rawMetadata, outputPixelSize: extent.size)

        // 5. 编码无 Alpha 的 Display P3 HEIC（HDR 模式下内嵌 ISO 21496-1 / Apple 自适应 Gain Map）
        let encoded: (data: Data, fileExtension: String)?
        if finalIsHDR {
            encoded = encodeAdaptiveHDRImage(
                sdr: filmResult.sdr,
                hdr: filmResult.hdr,
                achievedHeadroom: finalHeadroom,
                legacyGainMap: baseLegacyGainMap,
                extent: extent,
                metadata: finalMetadata,
                quality: exportQuality,
                preferHEIC: true
            )
        } else {
            encoded = encodeOpaqueImage(
                filmResult.sdr,
                extent: extent,
                metadata: finalMetadata,
                quality: exportQuality,
                preferHEIC: true
            )
        }
        guard let encoded else { return nil }

        // 6. 从同一份已裁切/超采样底图直接缩放生成 2048px Display P3 副底片（绝不二次解 RAW！并尽量保留光学 HDR 增益图与 EXIF/GPS）
        let masterPreviewCG = renderScaledCGImage(from: baseSDR, maxEdge: masterMaxDimension)
        let masterJPEGData: Data = {
            var masterMeta = sanitizeOrientationMetadata(finalMetadata)
            if let cg = masterPreviewCG,
               var exif = masterMeta[kCGImagePropertyExifDictionary as String] as? [String: Any] {
                exif[kCGImagePropertyExifPixelXDimension as String] = cg.width
                exif[kCGImagePropertyExifPixelYDimension as String] = cg.height
                masterMeta[kCGImagePropertyExifDictionary as String] = exif
            }

            if #available(iOS 18.0, macOS 15.0, *),
               decodedSources.hasOpticalHDR,
               let hdrMaster = baseHDR {
                let scaledSDR = scaleImage(baseSDR, maxEdge: masterMaxDimension)
                let scaledHDR = scaleImage(hdrMaster, maxEdge: masterMaxDimension)
                let masterPeak = HDRPipelineHelper.measureLinearPeak(
                    of: scaledHDR,
                    using: ciContext,
                    workingColorSpace: workingColorSpace
                )
                if masterPeak > 1.03 {
                    let sdrOpaque = normalizeOrigin(scaledSDR).settingAlphaOne(in: CGRect(origin: .zero, size: scaledSDR.extent.size))
                    let hdrOpaque = normalizeOrigin(scaledHDR).settingAlphaOne(in: CGRect(origin: .zero, size: scaledHDR.extent.size))
                    let sdrWithMeta = sdrOpaque.settingProperties(masterMeta)
                    let hdrWithHeadroom = attachHDRHeadroomMetadata(to: hdrOpaque, headroom: masterPeak)
                    let qualityOpt = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
                    if let hdrJPG = ciContext.jpegRepresentation(
                        of: sdrWithMeta,
                        colorSpace: outputColorSpace,
                        options: [
                            qualityOpt: 0.92,
                            .hdrImage: hdrWithHeadroom
                        ]
                    ) {
                        return hdrJPG
                    }
                }
            }

            if let cg = masterPreviewCG,
               let jpg = Self.encodeCGImage(cg, utType: .jpeg, quality: 0.92, metadata: masterMeta) {
                return jpg
            }
            return encoded.data
        }()

        // 7. 生成轻量成片缩略图（供快门左下角按钮即刻显示，避免主线程解码 12MP/48MP 大图）
        let thumbCG = renderScaledCGImage(from: filmResult.sdr, maxEdge: thumbnailMaxDimension)

        return DevelopedPhotoBundle(
            bakedData: encoded.data,
            bakedFileExtension: encoded.fileExtension,
            masterJPEGData: masterJPEGData,
            masterPreviewCGImage: masterPreviewCG,
            thumbnailCGImage: thumbCG,
            pixelSize: extent.size,
            sourcePixelSize: sourceExtent.size,
            isHDR: finalIsHDR,
            hdrHeadroom: finalHeadroom
        )
    }

    /// 便捷直出方法（供 CLI / 测试与单图重冲使用）
    public func renderStraightOutOfCameraPhoto(
        rawOrCompressedData: Data,
        isRAW: Bool,
        isProRAW: Bool = false,
        preset: FilmPreset,
        store: PresetStore,
        zoomPostProcess: ZoomPostProcessMode = .none,
        captureMetadata: PhotoCaptureMetadata? = nil,
        hdrMode: PhotoHDRMode = .off,
        exportQuality: Float = 0.90
    ) -> Data? {
        developCapturedPhoto(
            rawOrCompressedData: rawOrCompressedData,
            isRAW: isRAW,
            isProRAW: isProRAW,
            preset: preset,
            store: store,
            zoomPostProcess: zoomPostProcess,
            captureMetadata: captureMetadata,
            hdrMode: hdrMode,
            exportQuality: exportQuality
        )?.bakedData
    }

    // MARK: - 无 Alpha 广色域 HEIC/JPEG 编码（含 ISO 21496-1 自适应 HDR 增益图）+ 元数据保留
    private func encodeAdaptiveHDRImage(
        sdr: CIImage,
        hdr: CIImage,
        achievedHeadroom: Float,
        legacyGainMap: CIImage?,
        extent: CGRect,
        metadata: [String: Any],
        quality: Float,
        preferHEIC: Bool
    ) -> (data: Data, fileExtension: String)? {
        let sanitizedMeta = sanitizeOrientationMetadata(metadata)
        let targetRect = CGRect(origin: .zero, size: extent.size)
        let sdrNormalized = normalizeOrigin(sdr).cropped(to: targetRect).settingAlphaOne(in: targetRect)
        let hdrNormalized = normalizeOrigin(hdr).cropped(to: targetRect).settingAlphaOne(in: targetRect)
        let sdrWithMeta = sdrNormalized.settingProperties(sanitizedMeta)
        let qualityOpt = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)

        if #available(iOS 18.0, macOS 15.0, *) {
            let hdrReady = attachHDRHeadroomMetadata(to: hdrNormalized, headroom: achievedHeadroom)
            let opts: [CIImageRepresentationOption: Any] = [
                qualityOpt: quality,
                .hdrImage: hdrReady
            ]

            if preferHEIC,
               let heicData = ciContext.heifRepresentation(
                   of: sdrWithMeta,
                   format: .RGBA8,
                   colorSpace: outputColorSpace,
                   options: opts
               ) {
                return (heicData, "heic")
            }

            if let jpgData = ciContext.jpegRepresentation(
                of: sdrWithMeta,
                colorSpace: outputColorSpace,
                options: opts
            ) {
                return (jpgData, "jpg")
            }
        }

        if let gainMap = legacyGainMap {
            let legacyOpts: [CIImageRepresentationOption: Any] = [
                qualityOpt: quality,
                .hdrGainMapImage: gainMap
            ]
            if preferHEIC,
               let heicData = ciContext.heifRepresentation(
                   of: sdrWithMeta,
                   format: .RGBA8,
                   colorSpace: outputColorSpace,
                   options: legacyOpts
               ) {
                return (heicData, "heic")
            }
            if let jpgData = ciContext.jpegRepresentation(
                of: sdrWithMeta,
                colorSpace: outputColorSpace,
                options: legacyOpts
            ) {
                return (jpgData, "jpg")
            }
        }

        if preferHEIC,
           let pqSpace = CGColorSpace(name: CGColorSpace.displayP3_PQ),
           let heic10 = try? ciContext.heif10Representation(
               of: hdrNormalized.settingProperties(sanitizedMeta),
               colorSpace: pqSpace,
               options: [qualityOpt: quality]
           ) {
            return (heic10, "heic")
        }

        return encodeOpaqueImage(
            sdr,
            extent: extent,
            metadata: sanitizedMeta,
            quality: quality,
            preferHEIC: preferHEIC
        )
    }

    private func sanitizeOrientationMetadata(_ metadata: [String: Any]) -> [String: Any] {
        var sanitizedMeta = metadata
        // 像素已在解码时旋转正向，必须将 Orientation 重置为 1 防止相册二次旋转
        sanitizedMeta[kCGImagePropertyOrientation as String] = 1
        if var tiff = sanitizedMeta[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            sanitizedMeta[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        return sanitizedMeta
    }

    private func encodeOpaqueImage(
        _ ciImage: CIImage,
        extent: CGRect,
        metadata: [String: Any],
        quality: Float,
        preferHEIC: Bool
    ) -> (data: Data, fileExtension: String)? {
        guard let cgRaw = materializeCGImage(from: ciImage, extent: extent) else {
            return nil
        }
        // 零拷贝去掉 Alpha 标记（RGBA8 -> noneSkipLast），避免 HEIC 额外写入 1 路 Alpha 平面导致体积暴涨 4 倍
        let opaqueCG = stripAlphaFlagZeroCopy(cgRaw) ?? cgRaw
        let sanitizedMeta = sanitizeOrientationMetadata(metadata)

        let candidates: [(UTType, String)] = preferHEIC
            ? [(.heic, "heic"), (.jpeg, "jpg"), (.png, "png")]
            : [(.jpeg, "jpg"), (.png, "png")]

        for (utType, ext) in candidates {
            if let data = Self.encodeCGImage(opaqueCG, utType: utType, quality: quality, metadata: sanitizedMeta) {
                return (data, ext)
            }
        }
        return nil
    }

    public static func encodeCGImage(
        _ cgImage: CGImage,
        utType: UTType = .jpeg,
        quality: Float = 0.92,
        metadata: [String: Any]? = nil
    ) -> Data? {
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            utType.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        var props: [String: Any] = metadata ?? [:]
        props[kCGImageDestinationLossyCompressionQuality as String] = quality
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }

    private func scaleImage(_ ciImage: CIImage, maxEdge: CGFloat) -> CIImage {
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return ciImage }
        let normalized = normalizeOrigin(ciImage)
        let longest = max(extent.width, extent.height)
        guard longest > maxEdge else { return normalized }
        let scale = maxEdge / longest
        let targetSize = CGSize(
            width: max(2.0, (extent.width * scale).rounded()),
            height: max(2.0, (extent.height * scale).rounded())
        )
        return lanczosScale(normalized, to: targetSize)
    }

    private func scaleAuxiliaryImage(_ aux: CIImage, toMatchSize targetSize: CGSize, cropFactor: CGFloat) -> CIImage {
        let cropped = centerCrop(normalizeOrigin(aux), factor: cropFactor)
        let ext = cropped.extent
        guard ext.width > 0, ext.height > 0, targetSize.width > 0, targetSize.height > 0 else {
            return cropped
        }
        let scaleX = targetSize.width / ext.width
        let scaleY = targetSize.height / ext.height
        return cropped
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .cropped(to: CGRect(origin: .zero, size: targetSize))
    }

    private func normalizeOrigin(_ image: CIImage) -> CIImage {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite, extent.origin != .zero else { return image }
        return image.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
    }

    private func renderScaledCGImage(from ciImage: CIImage, maxEdge: CGFloat) -> CGImage? {
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let target = scaleImage(ciImage, maxEdge: maxEdge)
        return materializeCGImage(from: target, extent: target.extent)
    }

    private func extractMetadataProperties(from data: Data, fallbackCIImage: CIImage) -> [String: Any] {
        var result: [String: Any] = [:]
        if let src = CGImageSourceCreateWithData(data as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] {
            // 只保留摄影与设备相关字典，剔除容器级尺寸/旧色彩配置避免与新图冲突
            let keepKeys: [CFString] = [
                kCGImagePropertyExifDictionary,
                kCGImagePropertyExifAuxDictionary,
                kCGImagePropertyTIFFDictionary,
                kCGImagePropertyGPSDictionary,
                kCGImagePropertyIPTCDictionary,
                kCGImagePropertyMakerAppleDictionary
            ]
            for key in keepKeys {
                if let val = props[key as String] {
                    result[key as String] = val
                }
            }
        }
        if result.isEmpty {
            let ciProps = fallbackCIImage.properties
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyGPSDictionary] {
                if let val = ciProps[key as String] {
                    result[key as String] = val
                }
            }
        }
        return result
    }

    private func stripAlphaFlagZeroCopy(_ cgImage: CGImage) -> CGImage? {
        let alpha = cgImage.alphaInfo
        if alpha == .none || alpha == .noneSkipLast || alpha == .noneSkipFirst {
            return cgImage
        }
        guard let provider = cgImage.dataProvider, let space = cgImage.colorSpace else {
            return nil
        }
        let targetAlpha: CGImageAlphaInfo = (alpha == .premultipliedFirst || alpha == .first)
            ? .noneSkipFirst
            : .noneSkipLast
        let byteOrder = cgImage.bitmapInfo.rawValue & CGBitmapInfo.byteOrderMask.rawValue
        return CGImage(
            width: cgImage.width,
            height: cgImage.height,
            bitsPerComponent: cgImage.bitsPerComponent,
            bitsPerPixel: cgImage.bitsPerPixel,
            bytesPerRow: cgImage.bytesPerRow,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: targetAlpha.rawValue | byteOrder),
            provider: provider,
            decode: cgImage.decode,
            shouldInterpolate: cgImage.shouldInterpolate,
            intent: cgImage.renderingIntent
        )
    }

    private func materializeCGImage(from ciImage: CIImage, extent: CGRect) -> CGImage? {
        let normalized = extent.origin == .zero
            ? ciImage
            : ciImage.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
        let targetRect = CGRect(origin: .zero, size: extent.size)
        if let gpuCG = ciContext.createCGImage(normalized, from: targetRect, format: .RGBA8, colorSpace: outputColorSpace) {
            return gpuCG
        }
        return softwareFallbackContext.createCGImage(normalized, from: targetRect, format: .RGBA8, colorSpace: outputColorSpace)
    }

    private func materializeHDRCGImage(from ciImage: CIImage, extent: CGRect) -> CGImage? {
        let normalized = extent.origin == .zero
            ? ciImage
            : ciImage.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
        let targetRect = CGRect(origin: .zero, size: extent.size)

        if #available(iOS 26.0, macOS 26.0, *) {
            if let gpuCG = ciContext.createCGImage(
                normalized,
                from: targetRect,
                format: .RGBAh,
                colorSpace: workingColorSpace,
                deferred: false
            ) {
                return gpuCG
            }
            if let cpuCG = softwareFallbackContext.createCGImage(
                normalized,
                from: targetRect,
                format: .RGBAh,
                colorSpace: workingColorSpace,
                deferred: false
            ) {
                return cpuCG
            }
        }

        if let pqSpace = CGColorSpace(name: CGColorSpace.displayP3_PQ) {
            if let gpuCG = ciContext.createCGImage(normalized, from: targetRect, format: .RGBA16, colorSpace: pqSpace) {
                return gpuCG
            }
            return softwareFallbackContext.createCGImage(normalized, from: targetRect, format: .RGBA16, colorSpace: pqSpace)
        }
        return nil
    }

    /// 纯原生 Swift SIMD 三线性 3D LUT 光栅化回退（用于无 GPU 沙盒校验）
    public func rasterizeWithPureSwiftSIMD(
        source: CGImage,
        cubeData: Data,
        dimension: Int = CubeLUTGenerator.defaultDimension
    ) -> CGImage? {
        let width = source.width
        let height = source.height
        guard width > 0, height > 0 else { return nil }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: outputColorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))

        let maxIdx = Float(dimension - 1)
        cubeData.withUnsafeBytes { rawBuf in
            guard let lutFloats = rawBuf.bindMemory(to: Float.self).baseAddress else { return }

            @inline(__always)
            func sampleLattice(_ rI: Int, _ gI: Int, _ bI: Int) -> SIMD3<Float> {
                let idx = ((bI * dimension + gI) * dimension + rI) * 4
                return SIMD3<Float>(lutFloats[idx], lutFloats[idx + 1], lutFloats[idx + 2])
            }

            for y in 0..<height {
                for x in 0..<width {
                    let pOffset = (y * width + x) * 4
                    let r = Float(pixels[pOffset]) / 255.0
                    let g = Float(pixels[pOffset + 1]) / 255.0
                    let b = Float(pixels[pOffset + 2]) / 255.0

                    let rf = min(maxIdx, max(0.0, r * maxIdx))
                    let gf = min(maxIdx, max(0.0, g * maxIdx))
                    let bf = min(maxIdx, max(0.0, b * maxIdx))

                    let r0 = Int(rf), g0 = Int(gf), b0 = Int(bf)
                    let r1 = min(dimension - 1, r0 + 1)
                    let g1 = min(dimension - 1, g0 + 1)
                    let b1 = min(dimension - 1, b0 + 1)
                    let dr = rf - Float(r0), dg = gf - Float(g0), db = bf - Float(b0)

                    let c000 = sampleLattice(r0, g0, b0)
                    let c100 = sampleLattice(r1, g0, b0)
                    let c010 = sampleLattice(r0, g1, b0)
                    let c110 = sampleLattice(r1, g1, b0)
                    let c001 = sampleLattice(r0, g0, b1)
                    let c101 = sampleLattice(r1, g0, b1)
                    let c011 = sampleLattice(r0, g1, b1)
                    let c111 = sampleLattice(r1, g1, b1)

                    let c00 = c000 + (c100 - c000) * dr
                    let c10 = c010 + (c110 - c010) * dr
                    let c01 = c001 + (c101 - c001) * dr
                    let c11 = c011 + (c111 - c011) * dr
                    let c0 = c00 + (c10 - c00) * dg
                    let c1 = c01 + (c11 - c01) * dg
                    let outColor = simd_clamp(c0 + (c1 - c0) * db, .zero, SIMD3<Float>(repeating: 1.0))

                    pixels[pOffset]     = UInt8(outColor.x * 255.0 + 0.5)
                    pixels[pOffset + 1] = UInt8(outColor.y * 255.0 + 0.5)
                    pixels[pOffset + 2] = UInt8(outColor.z * 255.0 + 0.5)
                }
            }
        }

        return ctx.makeImage()
    }
}
