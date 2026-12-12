import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics

internal enum SpatialOpticalPipeline {
    static func apply(to input: CIImage, extent: CGRect, recipe: FilmRecipe) -> CIImage {
        guard !extent.isEmpty, !extent.isInfinite else { return input }

        let pipeline = recipe.pipeline
        let isMono = recipe.isMonochrome || pipeline.isInherentMonochrome
        let maxEdge = max(extent.width, extent.height)
        var current = input

        current = applyIntrinsicAcutance(to: current, extent: extent, maxEdge: maxEdge, pipeline: pipeline)

        current = applyPipelineHalation(
            to: current,
            extent: extent,
            maxEdge: maxEdge,
            pipeline: pipeline,
            recipe: recipe,
            isMonochrome: isMono
        )

        if recipe.grainIntensity > 0.005 {
            current = applyPipelineGrain(
                to: current,
                extent: extent,
                maxEdge: maxEdge,
                pipeline: pipeline,
                recipe: recipe,
                isMonochrome: isMono
            )
        }

        if recipe.vignetteAmount > 0.005 {
            current = applyPipelineVignette(
                to: current,
                extent: extent,
                pipeline: pipeline,
                amount: recipe.vignetteAmount
            )
        }

        return current.cropped(to: extent)
    }

    private static func applyIntrinsicAcutance(
        to input: CIImage,
        extent: CGRect,
        maxEdge: CGFloat,
        pipeline: FilmColorPipeline
    ) -> CIImage {
        let params: (radiusFraction: CGFloat, minRadius: Float, intensity: Float)? = {
            switch pipeline {
            case .standard, .appleNatural, .appleAutoEnhance, .appleRichContrast, .appleNeutralMono,
                 .ricohNegative, .kodakPortraRA4:
                return nil
            case .ricohPositive:
                return (0.00090, 0.75, 0.22)
            case .ricohHiBW:
                return (0.00140, 0.90, 0.34)
            case .fujiClassicChrome:
                return (0.00160, 0.85, 0.14)
            case .fujiClassicNeg:
                return (0.00130, 0.80, 0.12)
            case .kodakKodachromeK14:
                return (0.00075, 0.65, 0.24)
            }
        }()

        guard let p = params else { return input }
        let radius = max(p.minRadius, min(4.2, Float(maxEdge * p.radiusFraction)))
        let sharp = CIFilter.unsharpMask()
        sharp.inputImage = input.clampedToExtent()
        sharp.radius = radius
        sharp.intensity = p.intensity
        return sharp.outputImage?.cropped(to: extent) ?? input
    }

    private static func applyPipelineHalation(
        to input: CIImage,
        extent: CGRect,
        maxEdge: CGFloat,
        pipeline: FilmColorPipeline,
        recipe: FilmRecipe,
        isMonochrome: Bool
    ) -> CIImage {
        let userAmount = max(0.0, min(0.85, recipe.halationAmount))

        if isMonochrome {
            guard userAmount > 0.005 else { return input }
            return applyHighlightBloom(
                to: input,
                extent: extent,
                maxEdge: maxEdge,
                threshold: 0.88,
                channelScale: (1.0, 1.0, 1.0),
                maxClamp: (1.0, 1.0, 1.0),
                radiusFactor: max(0.004, min(0.035, recipe.halationRadius)) * 0.55,
                strength: CGFloat(userAmount) * 0.32
            )
        }

        switch pipeline {
        case .kodakPortraRA4:
            let intrinsicAmount: Float = 0.11
            let effectiveAmount = min(0.85, intrinsicAmount + userAmount)
            guard effectiveAmount > 0.005 else { return input }

            let baseR = max(0.005, min(0.04, recipe.halationRadius))
            var out = applyHighlightBloom(
                to: input,
                extent: extent,
                maxEdge: maxEdge,
                threshold: userAmount > 0.01 ? 0.87 : 0.91,
                channelScale: (1.0, 0.16, 0.03),
                maxClamp: (1.0, 0.24, 0.06),
                radiusFactor: baseR * 0.42,
                strength: CGFloat(effectiveAmount) * 0.30
            )
            out = applyHighlightBloom(
                to: out,
                extent: extent,
                maxEdge: maxEdge,
                threshold: userAmount > 0.01 ? 0.89 : 0.93,
                channelScale: (0.95, 0.32, 0.06),
                maxClamp: (1.0, 0.38, 0.08),
                radiusFactor: baseR * 1.15,
                strength: CGFloat(effectiveAmount) * 0.18
            )
            return out

        case .kodakKodachromeK14:
            guard userAmount > 0.005 else { return input }
            let baseR = max(0.004, min(0.03, recipe.halationRadius)) * 0.38
            return applyHighlightBloom(
                to: input,
                extent: extent,
                maxEdge: maxEdge,
                threshold: 0.90,
                channelScale: (1.0, 0.34, 0.08),
                maxClamp: (1.0, 0.40, 0.10),
                radiusFactor: baseR,
                strength: CGFloat(userAmount) * 0.32
            )

        case .ricohNegative:
            let intrinsicAmount: Float = 0.08
            let effectiveAmount = min(0.80, intrinsicAmount + userAmount)
            guard effectiveAmount > 0.005 else { return input }
            let baseR = max(0.005, min(0.035, recipe.halationRadius)) * 0.60
            return applyHighlightBloom(
                to: input,
                extent: extent,
                maxEdge: maxEdge,
                threshold: userAmount > 0.01 ? 0.88 : 0.92,
                channelScale: (1.0, 0.65, 0.35),
                maxClamp: (1.0, 0.72, 0.42),
                radiusFactor: baseR,
                strength: CGFloat(effectiveAmount) * 0.24
            )

        case .standard, .appleNatural, .appleAutoEnhance, .appleRichContrast, .appleNeutralMono,
             .ricohPositive, .ricohHiBW, .fujiClassicChrome, .fujiClassicNeg:
            guard userAmount > 0.005 else { return input }
            let baseR = max(0.004, min(0.04, recipe.halationRadius)) * 0.55
            return applyHighlightBloom(
                to: input,
                extent: extent,
                maxEdge: maxEdge,
                threshold: 0.88,
                channelScale: (1.0, 0.20, 0.04),
                maxClamp: (1.0, 0.26, 0.07),
                radiusFactor: baseR,
                strength: CGFloat(userAmount) * 0.40
            )
        }
    }

    private static func applyHighlightBloom(
        to input: CIImage,
        extent: CGRect,
        maxEdge: CGFloat,
        threshold: CGFloat,
        channelScale: (CGFloat, CGFloat, CGFloat),
        maxClamp: (CGFloat, CGFloat, CGFloat),
        radiusFactor: Float,
        strength: CGFloat
    ) -> CIImage {
        guard strength > 0.001 else { return input }
        let gain: CGFloat = 1.0 / max(0.04, 1.0 - threshold)
        let bias: CGFloat = -threshold * gain

        let thresholdMatrix = CIFilter.colorMatrix()
        thresholdMatrix.inputImage = input
        thresholdMatrix.rVector = CIVector(x: gain * channelScale.0, y: 0, z: 0, w: 0)
        thresholdMatrix.gVector = CIVector(x: 0, y: gain * channelScale.1, z: 0, w: 0)
        thresholdMatrix.bVector = CIVector(x: 0, y: 0, z: gain * channelScale.2, w: 0)
        thresholdMatrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        thresholdMatrix.biasVector = CIVector(
            x: bias * channelScale.0,
            y: bias * channelScale.1,
            z: bias * channelScale.2,
            w: 0
        )

        let clampedHi = CIFilter.colorClamp()
        clampedHi.inputImage = thresholdMatrix.outputImage
        clampedHi.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        clampedHi.maxComponents = CIVector(x: maxClamp.0, y: maxClamp.1, z: maxClamp.2, w: 1)

        guard let hiImg = clampedHi.outputImage else { return input }
        let radius = max(1.0, Float(maxEdge) * radiusFactor)
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = hiImg.clampedToExtent()
        blur.radius = radius

        let scaleMatrix = CIFilter.colorMatrix()
        scaleMatrix.inputImage = blur.outputImage?.cropped(to: extent)
        scaleMatrix.rVector = CIVector(x: strength, y: 0, z: 0, w: 0)
        scaleMatrix.gVector = CIVector(x: 0, y: strength, z: 0, w: 0)
        scaleMatrix.bVector = CIVector(x: 0, y: 0, z: strength, w: 0)
        scaleMatrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)

        guard let bloom = scaleMatrix.outputImage else { return input }
        let screen = CIFilter.screenBlendMode()
        screen.inputImage = bloom
        screen.backgroundImage = input
        return screen.outputImage?.cropped(to: extent) ?? input
    }

    private static func applyPipelineGrain(
        to input: CIImage,
        extent: CGRect,
        maxEdge: CGFloat,
        pipeline: FilmColorPipeline,
        recipe: FilmRecipe,
        isMonochrome: Bool
    ) -> CIImage {
        let baseSize = CGFloat(max(0.5, min(2.5, recipe.grainSize)))
        let baseScale = max(1.0, (maxEdge / 1600.0) * baseSize)
        let intensity = CGFloat(min(0.85, max(0.0, recipe.grainIntensity)))

        switch pipeline {
        case .ricohHiBW:
            var out = blendGrainLayer(
                onto: input,
                extent: extent,
                scale: baseScale * 1.10,
                softBlurRadius: 0.35,
                saturation: 0.0,
                contrast: 1.28,
                alpha: intensity * 0.14
            )
            out = blendGrainLayer(
                onto: out,
                extent: extent,
                scale: baseScale * 2.15,
                softBlurRadius: 0.65,
                saturation: 0.0,
                contrast: 1.18,
                alpha: intensity * 0.09
            )
            return out

        case .kodakPortraRA4:
            return blendGrainLayer(
                onto: input,
                extent: extent,
                scale: baseScale * 1.25,
                softBlurRadius: max(0.45, Float(baseScale) * 0.45),
                saturation: isMonochrome ? 0.0 : 0.22,
                contrast: 0.96,
                alpha: intensity * 0.16
            )

        case .kodakKodachromeK14:
            return blendGrainLayer(
                onto: input,
                extent: extent,
                scale: max(1.0, baseScale * 0.72),
                softBlurRadius: 0.0,
                saturation: 0.0,
                contrast: 1.12,
                alpha: intensity * 0.14
            )

        case .fujiClassicChrome, .fujiClassicNeg:
            let coarseWeight: CGFloat = (pipeline == .fujiClassicNeg) ? 0.085 : 0.065
            var out = blendGrainLayer(
                onto: input,
                extent: extent,
                scale: baseScale * 0.95,
                softBlurRadius: 0.20,
                saturation: 0.0,
                contrast: 1.06,
                alpha: intensity * 0.115
            )
            out = blendGrainLayer(
                onto: out,
                extent: extent,
                scale: baseScale * 1.75,
                softBlurRadius: 0.50,
                saturation: 0.0,
                contrast: 1.04,
                alpha: intensity * coarseWeight
            )
            return out

        case .standard, .appleNatural, .appleAutoEnhance, .appleRichContrast, .appleNeutralMono,
             .ricohPositive, .ricohNegative:
            let blurR: Float = (pipeline == .ricohNegative) ? 0.35 : 0.0
            return blendGrainLayer(
                onto: input,
                extent: extent,
                scale: baseScale,
                softBlurRadius: blurR,
                saturation: 0.0,
                contrast: 1.0,
                alpha: intensity * 0.16
            )
        }
    }

    private static func blendGrainLayer(
        onto background: CIImage,
        extent: CGRect,
        scale: CGFloat,
        softBlurRadius: Float,
        saturation: Float,
        contrast: Float,
        alpha: CGFloat
    ) -> CIImage {
        guard alpha > 0.001, let noise = CIFilter.randomGenerator().outputImage else {
            return background
        }

        var layer = noise
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .cropped(to: extent)

        if softBlurRadius > 0.05 {
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = layer.clampedToExtent()
            blur.radius = softBlurRadius
            if let blurred = blur.outputImage {
                layer = blurred.cropped(to: extent)
            }
        }

        let controls = CIFilter.colorControls()
        controls.inputImage = layer
        controls.saturation = saturation
        controls.contrast = contrast

        let alphaAdjust = CIFilter.colorMatrix()
        alphaAdjust.inputImage = controls.outputImage
        alphaAdjust.rVector = CIVector(x: 1, y: 0, z: 0, w: 0)
        alphaAdjust.gVector = CIVector(x: 0, y: 1, z: 0, w: 0)
        alphaAdjust.bVector = CIVector(x: 0, y: 0, z: 1, w: 0)
        alphaAdjust.aVector = CIVector(x: 0, y: 0, z: 0, w: alpha)

        guard let grainLayer = alphaAdjust.outputImage else { return background }
        let softLight = CIFilter.softLightBlendMode()
        softLight.inputImage = grainLayer
        softLight.backgroundImage = background
        return softLight.outputImage?.cropped(to: extent) ?? background
    }

    private static func applyPipelineVignette(
        to input: CIImage,
        extent: CGRect,
        pipeline: FilmColorPipeline,
        amount: Float
    ) -> CIImage {
        let clamped = min(1.5, max(0.0, amount))
        let (gain, radius): (Float, Float) = {
            switch pipeline {
            case .ricohPositive:       return (1.24, 1.48)
            case .ricohNegative:       return (1.10, 1.58)
            case .ricohHiBW:           return (1.32, 1.42)
            case .fujiClassicChrome:   return (1.12, 1.68)
            case .fujiClassicNeg:      return (1.16, 1.62)
            case .kodakPortraRA4:      return (1.05, 1.80)
            case .kodakKodachromeK14:  return (1.12, 1.72)
            case .appleNatural, .appleAutoEnhance, .appleRichContrast, .appleNeutralMono:
                return (1.10, 1.70)
            case .standard:            return (1.15, 1.65)
            }
        }()

        let vignette = CIFilter.vignette()
        vignette.inputImage = input
        vignette.intensity = clamped * gain
        vignette.radius = radius
        return vignette.outputImage?.cropped(to: extent) ?? input
    }
}
