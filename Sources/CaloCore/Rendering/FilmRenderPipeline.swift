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
import os
import simd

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

public final class FilmRenderPipeline: @unchecked Sendable {
    public let metalDevice: MTLDevice?
    public let commandQueue: MTLCommandQueue?
    public let ciContext: CIContext
    public let photoCommandQueue: MTLCommandQueue?
    public let photoCIContext: CIContext
    private let softwareFallbackContext: CIContext
    public let workingColorSpace: CGColorSpace
    public let outputColorSpace: CGColorSpace
    public let lutColorSpace: LUTColorSpace
    private let autoEnhancePreviewState = AppleAutoEnhancePreviewState()
    private let appleDeltaLUTCache = OSAllocatedUnfairLock(initialState: (recipe: FilmRecipe.neutral, dimension: 0, data: Data?.none))

    public init(
        metalDevice: MTLDevice? = MTLCreateSystemDefaultDevice(),
        lutColorSpace: LUTColorSpace = .displayP3
    ) {
        self.metalDevice = metalDevice
        self.commandQueue = metalDevice?.makeCommandQueue()
        self.photoCommandQueue = metalDevice?.makeCommandQueue()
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
            .name: "Calo.LinearP3CIContext"
        ]
        if let queue = self.commandQueue {
            self.ciContext = CIContext(mtlCommandQueue: queue, options: options)
        } else if let device = metalDevice {
            self.ciContext = CIContext(mtlDevice: device, options: options)
        } else {
            self.ciContext = CIContext(options: options)
        }

        var photoOptions = options
        photoOptions[.name] = "Calo.LinearP3PhotoCIContext"
        if let photoQueue = self.photoCommandQueue {
            self.photoCIContext = CIContext(mtlCommandQueue: photoQueue, options: photoOptions)
        } else if let device = metalDevice {
            self.photoCIContext = CIContext(mtlDevice: device, options: photoOptions)
        } else {
            self.photoCIContext = CIContext(options: photoOptions)
        }

        self.softwareFallbackContext = CIContext(options: [
            .workingColorSpace: linearP3,
            .workingFormat: CIFormat.RGBAh,
            .outputColorSpace: outSpace,
            .useSoftwareRenderer: true
        ])
    }

    public var supportsMetalFXSpatialScaling: Bool {
        #if canImport(MetalFX)
        if let device = metalDevice {
            return MTLFXSpatialScalerDescriptor.supportsDevice(device)
        }
        #endif
        return false
    }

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

            if croppedLongEdge > targetLongEdge + 1.0 {
                let scale = targetLongEdge / croppedLongEdge
                let targetSize = CGSize(
                    width: max(2.0, (croppedSize.width * scale).rounded()),
                    height: max(2.0, (croppedSize.height * scale).rounded())
                )
                return lanczosScale(cropped, to: targetSize)
            }

            if abs(croppedLongEdge - targetLongEdge) <= 1.0 {
                return cropped
            }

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
              let queue = photoCommandQueue ?? commandQueue,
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

        photoCIContext.render(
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

    public func applyFilmRecipe(
        to inputImage: CIImage,
        recipe: FilmRecipe,
        prebakedCubeData: Data? = nil,
        lutDimension: Int = CubeLUTGenerator.defaultDimension,
        applySpatialEffects: Bool = true,
        isRealTimePreview: Bool = false,
        proRAWPreFused: Bool = false
    ) -> CIImage {
        let extent = inputImage.extent
        guard !extent.isEmpty, !extent.isInfinite else { return inputImage }

        if recipe == .neutral {
            return inputImage.cropped(to: extent)
        }

        if recipe.pipeline.isAppleNative {
            var image = AppleNativePipeline.apply(
                to: inputImage,
                extent: extent,
                pipeline: recipe.pipeline,
                fusionStrength: recipe.appleFusionStrength,
                applySpatialAlgorithms: applySpatialEffects,
                proRAWPreFused: proRAWPreFused,
                previewState: isRealTimePreview ? autoEnhancePreviewState : nil
            )

            if let deltaRecipe = recipe.appleUserAdjustmentDeltaRecipe {
                let deltaCube = resolveAppleDeltaCubeData(for: deltaRecipe, dimension: lutDimension)
                let colorCube = CIFilter.colorCubeWithColorSpace()
                colorCube.inputImage = image
                colorCube.cubeDimension = Float(lutDimension)
                colorCube.cubeData = deltaCube
                colorCube.colorSpace = outputColorSpace
                image = (colorCube.outputImage ?? image).cropped(to: extent)
            }

            if applySpatialEffects && recipe.hasSpatialEffects {
                image = SpatialOpticalPipeline.apply(to: image, extent: extent, recipe: recipe)
            }

            return image.cropped(to: extent)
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

        if applySpatialEffects && recipe.requiresSpatialPass {
            image = SpatialOpticalPipeline.apply(to: image, extent: extent, recipe: recipe)
        }

        return image.cropped(to: extent)
    }

    private func resolveAppleDeltaCubeData(for deltaRecipe: FilmRecipe, dimension: Int) -> Data {
        if let hit = appleDeltaLUTCache.withLock({ cache -> Data? in
            if cache.dimension == dimension, cache.recipe == deltaRecipe {
                return cache.data
            }
            return nil
        }) {
            return hit
        }

        let baked = CubeLUTGenerator.bakeCoreImageCubeData(
            recipe: deltaRecipe,
            dimension: dimension,
            colorSpace: lutColorSpace
        )
        appleDeltaLUTCache.withLock { cache in
            cache = (recipe: deltaRecipe, dimension: dimension, data: baked)
        }
        return baked
    }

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
            applySpatialEffects: true,
            isRealTimePreview: true
        )
    }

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
            using: photoCIContext,
            workingColorSpace: workingColorSpace,
            outputColorSpace: outputColorSpace,
            binCount: 128,
            includeHDR: isHDR
        )
        return (resolvedCG, isHDR, isHDR ? result.achievedHeadroom : 1.0, histogram)
    }

    public func applyFilmRecipeWithHDR(
        toSDR sdrInput: CIImage,
        hdrInput: CIImage?,
        hasOpticalHDR: Bool,
        recipe: FilmRecipe,
        hdrMode: PhotoHDRMode,
        prebakedCubeData: Data? = nil,
        lutDimension: Int = CubeLUTGenerator.defaultDimension,
        applySpatialEffects: Bool = true,
        proRAWPreFused: Bool = false
    ) -> (sdr: CIImage, hdr: CIImage, achievedHeadroom: Float) {
        let normalizedSDR = normalizeOrigin(sdrInput)
        let gradedSDR = normalizeOrigin(
            applyFilmRecipe(
                to: normalizedSDR,
                recipe: recipe,
                prebakedCubeData: prebakedCubeData,
                lutDimension: lutDimension,
                applySpatialEffects: applySpatialEffects,
                proRAWPreFused: proRAWPreFused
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
                using: photoCIContext,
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
            using: photoCIContext,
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

    public func decodeSourceImage(
        data: Data,
        isRAW: Bool,
        isProRAW: Bool = false,
        rawDevelopMode: RAWDevelopMode = .cleanFilmic,
        pipeline: FilmColorPipeline = .standard,
        appleFusionStrength: Float = 0.65
    ) -> CIImage? {
        if isRAW, let branches = decodeRAWBranches(
            data: data,
            isProRAW: isProRAW,
            hdrMode: .off,
            rawDevelopMode: rawDevelopMode,
            pipeline: pipeline,
            appleFusionStrength: appleFusionStrength
        ) {
            return branches.sdr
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

    public func decodeSourceImages(
        data: Data,
        isRAW: Bool,
        isProRAW: Bool = false,
        hdrMode: PhotoHDRMode = .standard,
        rawDevelopMode: RAWDevelopMode = .cleanFilmic,
        pipeline: FilmColorPipeline = .standard,
        appleFusionStrength: Float = 0.65
    ) -> DecodedPhotoSources? {
        if isRAW, let branches = decodeRAWBranches(
            data: data,
            isProRAW: isProRAW,
            hdrMode: hdrMode,
            rawDevelopMode: rawDevelopMode,
            pipeline: pipeline,
            appleFusionStrength: appleFusionStrength
        ) {
            return DecodedPhotoSources(
                sdr: branches.sdr,
                hdr: branches.hdr,
                hasOpticalHDR: branches.hdr != nil,
                legacyGainMap: nil
            )
        }

        guard let sdr = decodeSourceImage(
            data: data,
            isRAW: false,
            isProRAW: false,
            rawDevelopMode: rawDevelopMode,
            pipeline: pipeline
        ) else {
            return nil
        }

        guard hdrMode.isEnabled else {
            return DecodedPhotoSources(sdr: sdr, hdr: nil, hasOpticalHDR: false, legacyGainMap: nil)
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

    private func decodeRAWBranches(
        data: Data,
        isProRAW: Bool,
        hdrMode: PhotoHDRMode,
        rawDevelopMode: RAWDevelopMode,
        pipeline: FilmColorPipeline,
        appleFusionStrength: Float
    ) -> (sdr: CIImage, hdr: CIImage?)? {
        guard let rawFilter = CIRAWFilter(imageData: data, identifierHint: "com.adobe.raw-image") else {
            return nil
        }

        let iso = Self.extractISO(from: rawFilter.properties)
        let profile = RAWDecodeProfile.resolve(
            isProRAW: isProRAW,
            mode: rawDevelopMode,
            pipeline: pipeline,
            iso: iso,
            hdrMode: hdrMode,
            appleFusionStrength: appleFusionStrength
        )

        rawFilter.isGamutMappingEnabled = true
        if rawFilter.isSharpnessSupported {
            rawFilter.sharpnessAmount = profile.sharpnessAmount
        }
        if rawFilter.isContrastSupported {
            rawFilter.contrastAmount = profile.contrastAmount
        }
        if rawFilter.isDetailSupported {
            rawFilter.detailAmount = profile.detailAmount
        }
        if rawFilter.isLuminanceNoiseReductionSupported {
            rawFilter.luminanceNoiseReductionAmount = profile.luminanceNoiseReductionAmount
        }
        if rawFilter.isColorNoiseReductionSupported {
            rawFilter.colorNoiseReductionAmount = profile.colorNoiseReductionAmount
        }

        if isProRAW {
            if rawFilter.isLocalToneMapSupported {
                rawFilter.localToneMapAmount = profile.localToneMapAmount
            }
            if rawDevelopMode == .pureLinear || pipeline.isAppleNative {
                rawFilter.boostAmount = profile.boostAmount
                rawFilter.boostShadowAmount = profile.boostShadowAmount
            }
        } else {
            rawFilter.boostAmount = profile.boostAmount
            rawFilter.boostShadowAmount = profile.boostShadowAmount
        }
        rawFilter.exposure = profile.exposure
        rawFilter.extendedDynamicRangeAmount = profile.extendedDynamicRangeAmount

        guard let rawEDR = rawFilter.outputImage else { return nil }

        let sdr = LinearRAWConditionerKernel.applySDRCondition(
            to: rawEDR,
            knee: profile.softKneeThreshold,
            desaturation: profile.highlightDesaturation
        ).cropped(to: rawEDR.extent)

        let hdr: CIImage? = hdrMode.isEnabled
            ? LinearRAWConditionerKernel.applyGamutOnly(to: rawEDR).cropped(to: rawEDR.extent)
            : nil

        return (sdr: sdr, hdr: hdr)
    }

    private static func extractISO(from properties: [AnyHashable: Any]?) -> Float? {
        guard let exif = properties?[kCGImagePropertyExifDictionary as String] as? [AnyHashable: Any] else {
            return nil
        }
        if let ratings = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber],
           let first = ratings.first {
            let val = first.floatValue
            if val.isFinite && val > 0 { return val }
        }
        if let single = exif[kCGImagePropertyExifISOSpeedRatings as String] as? NSNumber {
            let val = single.floatValue
            if val.isFinite && val > 0 { return val }
        }
        if let sensitivity = exif[kCGImagePropertyExifRecommendedExposureIndex as String] as? NSNumber {
            let val = sensitivity.floatValue
            if val.isFinite && val > 0 { return val }
        }
        return nil
    }

    public func developCapturedPhoto(
        rawOrCompressedData: Data,
        isRAW: Bool,
        isProRAW: Bool = false,
        rawDevelopMode: RAWDevelopMode = .cleanFilmic,
        preset: FilmPreset,
        store: PresetStore,
        zoomPostProcess: ZoomPostProcessMode = .none,
        captureMetadata: PhotoCaptureMetadata? = nil,
        hdrMode: PhotoHDRMode = .off,
        exportQuality: Float = 0.90,
        exportFormat: PhotoExportFormat = .heic,
        masterMaxDimension: CGFloat = 2048,
        thumbnailMaxDimension: CGFloat = 320
    ) -> DevelopedPhotoBundle? {
        guard let decodedSources = decodeSourceImages(
            data: rawOrCompressedData,
            isRAW: isRAW,
            isProRAW: isProRAW,
            hdrMode: hdrMode,
            rawDevelopMode: rawDevelopMode,
            pipeline: preset.recipe.pipeline,
            appleFusionStrength: preset.recipe.appleFusionStrength
        ) else {
            return nil
        }

        let sourceExtent = decodedSources.sdr.extent
        guard sourceExtent.width > 0, sourceExtent.height > 0 else { return nil }

        let rawMetadata = extractMetadataProperties(from: rawOrCompressedData, fallbackCIImage: decodedSources.sdr)

        let baseSDR = normalizeOrigin(applyZoomPostProcess(zoomPostProcess, to: decodedSources.sdr))
        let baseHDR = decodedSources.hdr.map { normalizeOrigin(applyZoomPostProcess(zoomPostProcess, to: $0)) }
        let baseLegacyGainMap = decodedSources.legacyGainMap.map {
            scaleAuxiliaryImage($0, toMatchSize: baseSDR.extent.size, cropFactor: zoomPostProcess.cropFactor)
        }
        let extent = baseSDR.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        let cube = store.cubeData(for: preset)
        let proRAWPreFused = isRAW && isProRAW && rawDevelopMode == .cleanFilmic && preset.recipe.pipeline.isAppleNative
        let filmResult = applyFilmRecipeWithHDR(
            toSDR: baseSDR,
            hdrInput: baseHDR,
            hasOpticalHDR: decodedSources.hasOpticalHDR,
            recipe: preset.recipe,
            hdrMode: hdrMode,
            prebakedCubeData: cube,
            lutDimension: store.lutDimension,
            applySpatialEffects: true,
            proRAWPreFused: proRAWPreFused
        )
        let finalIsHDR = hdrMode.isEnabled && filmResult.achievedHeadroom > 1.03
        let finalHeadroom: Float = finalIsHDR ? filmResult.achievedHeadroom : 1.0

        var resolvedMeta = captureMetadata ?? PhotoCaptureMetadata(
            presetName: preset.name,
            recipe: preset.recipe,
            captureFormat: isProRAW ? .proRAW : (isRAW ? .bayerRAW : (exportFormat == .jpeg ? .jpeg : .heif)),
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

        let preferHEIC = (exportFormat == .heic)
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
                preferHEIC: preferHEIC
            )
        } else {
            encoded = encodeOpaqueImage(
                filmResult.sdr,
                extent: extent,
                metadata: finalMetadata,
                quality: exportQuality,
                preferHEIC: preferHEIC
            )
        }
        guard let encoded else { return nil }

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
                    using: photoCIContext,
                    workingColorSpace: workingColorSpace
                )
                if masterPeak > 1.03 {
                    let sdrOpaque = normalizeOrigin(scaledSDR).settingAlphaOne(in: CGRect(origin: .zero, size: scaledSDR.extent.size))
                    let hdrOpaque = normalizeOrigin(scaledHDR).settingAlphaOne(in: CGRect(origin: .zero, size: scaledHDR.extent.size))
                    let sdrWithMeta = sdrOpaque.settingProperties(masterMeta)
                    let hdrWithHeadroom = attachHDRHeadroomMetadata(to: hdrOpaque, headroom: masterPeak)
                    let qualityOpt = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
                    if let hdrJPG = photoCIContext.jpegRepresentation(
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

    public func renderStraightOutOfCameraPhoto(
        rawOrCompressedData: Data,
        isRAW: Bool,
        isProRAW: Bool = false,
        rawDevelopMode: RAWDevelopMode = .cleanFilmic,
        preset: FilmPreset,
        store: PresetStore,
        zoomPostProcess: ZoomPostProcessMode = .none,
        captureMetadata: PhotoCaptureMetadata? = nil,
        hdrMode: PhotoHDRMode = .off,
        exportQuality: Float = 0.90,
        exportFormat: PhotoExportFormat = .heic
    ) -> Data? {
        developCapturedPhoto(
            rawOrCompressedData: rawOrCompressedData,
            isRAW: isRAW,
            isProRAW: isProRAW,
            rawDevelopMode: rawDevelopMode,
            preset: preset,
            store: store,
            zoomPostProcess: zoomPostProcess,
            captureMetadata: captureMetadata,
            hdrMode: hdrMode,
            exportQuality: exportQuality,
            exportFormat: exportFormat
        )?.bakedData
    }

    internal func encodeAdaptiveHDRImage(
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
               let heicData = photoCIContext.heifRepresentation(
                   of: sdrWithMeta,
                   format: .RGBA8,
                   colorSpace: outputColorSpace,
                   options: opts
               ) {
                return (heicData, "heic")
            }

            if let jpgData = photoCIContext.jpegRepresentation(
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
               let heicData = photoCIContext.heifRepresentation(
                   of: sdrWithMeta,
                   format: .RGBA8,
                   colorSpace: outputColorSpace,
                   options: legacyOpts
               ) {
                return (heicData, "heic")
            }
            if let jpgData = photoCIContext.jpegRepresentation(
                of: sdrWithMeta,
                colorSpace: outputColorSpace,
                options: legacyOpts
            ) {
                return (jpgData, "jpg")
            }
        }

        if preferHEIC,
           let pqSpace = CGColorSpace(name: CGColorSpace.displayP3_PQ),
           let heic10 = try? photoCIContext.heif10Representation(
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

    internal func sanitizeOrientationMetadata(_ metadata: [String: Any]) -> [String: Any] {
        var sanitizedMeta = metadata
        sanitizedMeta[kCGImagePropertyOrientation as String] = 1
        if var tiff = sanitizedMeta[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            sanitizedMeta[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        return sanitizedMeta
    }

    internal func encodeOpaqueImage(
        _ ciImage: CIImage,
        extent: CGRect,
        metadata: [String: Any],
        quality: Float,
        preferHEIC: Bool
    ) -> (data: Data, fileExtension: String)? {
        guard let cgRaw = materializeCGImage(from: ciImage, extent: extent) else {
            return nil
        }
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

    internal func normalizeOrigin(_ image: CIImage) -> CIImage {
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

    internal func extractMetadataProperties(from data: Data, fallbackCIImage: CIImage) -> [String: Any] {
        var result: [String: Any] = [:]
        if let src = CGImageSourceCreateWithData(data as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] {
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
        if let gpuCG = photoCIContext.createCGImage(normalized, from: targetRect, format: .RGBA8, colorSpace: outputColorSpace) {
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
            if let gpuCG = photoCIContext.createCGImage(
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
            if let gpuCG = photoCIContext.createCGImage(normalized, from: targetRect, format: .RGBA16, colorSpace: pqSpace) {
                return gpuCG
            }
            return softwareFallbackContext.createCGImage(normalized, from: targetRect, format: .RGBA16, colorSpace: pqSpace)
        }
        return nil
    }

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
