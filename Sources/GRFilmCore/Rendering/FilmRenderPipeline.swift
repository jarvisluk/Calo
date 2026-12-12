import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import ImageIO
import Metal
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

    // MARK: - 3. 调色台交互预览（支持 17³ 快速拖动预览与 33³ 精细渲染）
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

    // MARK: - 4. 统一单遍解码（正确区分 HEIF / Apple ProRAW / 纯 Bayer RAW，且保留 EXIF 与方向）
    public func decodeSourceImage(
        data: Data,
        isRAW: Bool,
        isProRAW: Bool = false
    ) -> CIImage? {
        if isRAW, let rawFilter = CIRAWFilter(imageData: data, identifierHint: "com.adobe.raw-image") {
            rawFilter.isGamutMappingEnabled = true
            rawFilter.sharpnessAmount = 0.15

            if isProRAW {
                // Apple ProRAW 依赖内嵌的局部色调映射来维持与取景器一致的曝光宽容度，
                // 保留适中 0.65（而非粗暴归零），既消除过度 HDR 塑料感又避免暗部塌陷/高光死白
                rawFilter.localToneMapAmount = 0.65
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

            if let decoded = rawFilter.outputImage {
                // 温和收拢线性 RAW 超过 1.0 的极高光，使之平滑进入 3D LUT 而不硬切
                let highlightSoft = CIFilter.highlightShadowAdjust()
                highlightSoft.inputImage = decoded
                highlightSoft.highlightAmount = isProRAW ? 0.96 : 0.88
                highlightSoft.shadowAmount = 0.0
                let toned = highlightSoft.outputImage?.cropped(to: decoded.extent) ?? decoded
                return toned
            }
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

    // MARK: - 5. 静态拍摄单遍冲印（一次解码同时生成：无 Alpha 广色域 HEIC 成片 + 副底片 + 缩略图）
    public func developCapturedPhoto(
        rawOrCompressedData: Data,
        isRAW: Bool,
        isProRAW: Bool = false,
        preset: FilmPreset,
        store: PresetStore,
        exportQuality: Float = 0.90,
        masterMaxDimension: CGFloat = 2048,
        thumbnailMaxDimension: CGFloat = 320
    ) -> DevelopedPhotoBundle? {
        guard let baseCIImage = decodeSourceImage(data: rawOrCompressedData, isRAW: isRAW, isProRAW: isProRAW) else {
            return nil
        }

        let extent = baseCIImage.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        // 1. 提取完整 EXIF / TIFF / GPS 元数据（若 RAW 解码未自动携带则从原始容器读取）
        let sourceProperties = extractMetadataProperties(from: rawOrCompressedData, fallbackCIImage: baseCIImage)

        // 2. 应用胶片直出管线
        let cube = store.cubeData(for: preset)
        let graded = applyFilmRecipe(
            to: baseCIImage,
            recipe: preset.recipe,
            prebakedCubeData: cube,
            lutDimension: store.lutDimension,
            applySpatialEffects: true
        )

        // 3. 编码无 Alpha 的 Display P3 HEIC（失败时回退 JPEG，并准确返回文件后缀）
        guard let encoded = encodeOpaqueImage(
            graded,
            extent: extent,
            metadata: sourceProperties,
            quality: exportQuality,
            preferHEIC: true
        ) else {
            return nil
        }

        // 4. 从同一份已解码底图直接缩放生成 2048px Display P3 副底片（绝不二次解 RAW！）
        let masterPreviewCG = renderScaledCGImage(from: baseCIImage, maxEdge: masterMaxDimension)
        let masterJPEGData: Data = {
            if let cg = masterPreviewCG,
               let jpg = Self.encodeCGImage(cg, utType: .jpeg, quality: 0.92, metadata: nil) {
                return jpg
            }
            return encoded.data
        }()

        // 5. 生成轻量成片缩略图（供快门左下角按钮即刻显示，避免主线程解码 12MP/48MP 大图）
        let thumbCG = renderScaledCGImage(from: graded, maxEdge: thumbnailMaxDimension)

        return DevelopedPhotoBundle(
            bakedData: encoded.data,
            bakedFileExtension: encoded.fileExtension,
            masterJPEGData: masterJPEGData,
            masterPreviewCGImage: masterPreviewCG,
            thumbnailCGImage: thumbCG,
            pixelSize: extent.size
        )
    }

    /// 便捷直出方法（供 CLI / 测试与单图重冲使用）
    public func renderStraightOutOfCameraPhoto(
        rawOrCompressedData: Data,
        isRAW: Bool,
        isProRAW: Bool = false,
        preset: FilmPreset,
        store: PresetStore,
        exportQuality: Float = 0.90
    ) -> Data? {
        developCapturedPhoto(
            rawOrCompressedData: rawOrCompressedData,
            isRAW: isRAW,
            isProRAW: isProRAW,
            preset: preset,
            store: store,
            exportQuality: exportQuality
        )?.bakedData
    }

    // MARK: - 无 Alpha 广色域 HEIC/JPEG 编码 + 元数据保留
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

        var sanitizedMeta = metadata
        // 像素已在解码时旋转正向，必须将 Orientation 重置为 1 防止相册二次旋转
        sanitizedMeta[kCGImagePropertyOrientation as String] = 1
        if var tiff = sanitizedMeta[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            sanitizedMeta[kCGImagePropertyTIFFDictionary as String] = tiff
        }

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

    private func renderScaledCGImage(from ciImage: CIImage, maxEdge: CGFloat) -> CGImage? {
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let longest = max(extent.width, extent.height)
        let target: CIImage
        if longest > maxEdge {
            let scale = maxEdge / longest
            target = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        } else {
            target = ciImage
        }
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
