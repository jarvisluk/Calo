import Foundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import os
import simd

internal struct AppleAutoEnhanceParameters: Equatable, Sendable {
    var point0: CGPoint = CGPoint(x: 0.0, y: 0.0)
    var point1: CGPoint = CGPoint(x: 0.25, y: 0.25)
    var point2: CGPoint = CGPoint(x: 0.50, y: 0.50)
    var point3: CGPoint = CGPoint(x: 0.75, y: 0.75)
    var point4: CGPoint = CGPoint(x: 1.0, y: 1.0)
    var shadowAmount: Float = 0.0
    var highlightAmount: Float = 1.0
    var vibranceAmount: Float = 0.0

    static let identity = AppleAutoEnhanceParameters()

    var hasToneCurveAdjustment: Bool {
        abs(point0.x - 0.0) > 1e-4 || abs(point0.y - 0.0) > 1e-4 ||
        abs(point1.x - 0.25) > 1e-4 || abs(point1.y - 0.25) > 1e-4 ||
        abs(point2.x - 0.50) > 1e-4 || abs(point2.y - 0.50) > 1e-4 ||
        abs(point3.x - 0.75) > 1e-4 || abs(point3.y - 0.75) > 1e-4 ||
        abs(point4.x - 1.0) > 1e-4 || abs(point4.y - 1.0) > 1e-4
    }

    var hasHighlightShadowAdjustment: Bool {
        abs(shadowAmount) > 1e-3 || abs(highlightAmount - 1.0) > 1e-3
    }

    var hasVibranceAdjustment: Bool {
        abs(vibranceAmount) > 1e-3
    }

    func blended(toward target: AppleAutoEnhanceParameters, alpha: CGFloat) -> AppleAutoEnhanceParameters {
        let a = min(1.0, max(0.0, alpha))
        let af = Float(a)
        func lerpPt(_ p0: CGPoint, _ p1: CGPoint) -> CGPoint {
            CGPoint(x: p0.x + (p1.x - p0.x) * a, y: p0.y + (p1.y - p0.y) * a)
        }
        return AppleAutoEnhanceParameters(
            point0: lerpPt(point0, target.point0),
            point1: lerpPt(point1, target.point1),
            point2: lerpPt(point2, target.point2),
            point3: lerpPt(point3, target.point3),
            point4: lerpPt(point4, target.point4),
            shadowAmount: shadowAmount + (target.shadowAmount - shadowAmount) * af,
            highlightAmount: highlightAmount + (target.highlightAmount - highlightAmount) * af,
            vibranceAmount: vibranceAmount + (target.vibranceAmount - vibranceAmount) * af
        )
    }

    func scaled(by strength: Float, spatialScale: Float = 1.0) -> AppleAutoEnhanceParameters {
        let s = min(1.0, max(0.0, strength))
        let hs = s * min(1.0, max(0.0, spatialScale))
        let sc = CGFloat(s)
        func lerpFromID(_ id: CGPoint, _ target: CGPoint) -> CGPoint {
            CGPoint(x: id.x + (target.x - id.x) * sc, y: id.y + (target.y - id.y) * sc)
        }
        return AppleAutoEnhanceParameters(
            point0: lerpFromID(CGPoint(x: 0.0, y: 0.0), point0),
            point1: lerpFromID(CGPoint(x: 0.25, y: 0.25), point1),
            point2: lerpFromID(CGPoint(x: 0.50, y: 0.50), point2),
            point3: lerpFromID(CGPoint(x: 0.75, y: 0.75), point3),
            point4: lerpFromID(CGPoint(x: 1.0, y: 1.0), point4),
            shadowAmount: shadowAmount * hs,
            highlightAmount: 1.0 - (1.0 - highlightAmount) * hs,
            vibranceAmount: vibranceAmount * s
        )
    }
}

internal final class AppleAutoEnhancePreviewState: @unchecked Sendable {
    private struct Slot {
        var smoothed: AppleAutoEnhanceParameters?
        var lastAnalysisTime: CFAbsoluteTime = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: Slot())
    private let refreshInterval: CFAbsoluteTime = 0.15
    private let smoothingAlpha: CGFloat = 0.35

    func resolveBaseParameters(for image: CIImage, extent: CGRect) -> AppleAutoEnhanceParameters {
        let now = CFAbsoluteTimeGetCurrent()
        let cached: (params: AppleAutoEnhanceParameters?, shouldRefresh: Bool) = lock.withLock { slot in
            guard let existing = slot.smoothed else {
                return (nil, true)
            }
            if now - slot.lastAnalysisTime >= refreshInterval {
                slot.lastAnalysisTime = now
                return (existing, true)
            }
            return (existing, false)
        }

        if !cached.shouldRefresh, let existing = cached.params {
            return existing
        }

        let measured = AppleNativePipeline.analyzeAutoEnhance(image: image, extent: extent)
        return lock.withLock { slot in
            slot.lastAnalysisTime = now
            if let prev = slot.smoothed {
                let next = prev.blended(toward: measured, alpha: smoothingAlpha)
                slot.smoothed = next
                return next
            } else {
                slot.smoothed = measured
                return measured
            }
        }
    }

    func reset() {
        lock.withLock { slot in
            slot.smoothed = nil
            slot.lastAnalysisTime = 0
        }
    }
}

internal enum AppleNativePipeline {
    private static let naturalToneSpline = MonotoneCubicSpline(
        xs: [0.00, 0.12, 0.25, 0.50, 0.75, 0.90, 1.00],
        ys: [0.00, 0.158, 0.305, 0.540, 0.764, 0.905, 1.00]
    )

    private static let autoEnhanceReferenceSpline = MonotoneCubicSpline(
        xs: [0.00, 0.12, 0.25, 0.50, 0.75, 0.90, 1.00],
        ys: [0.00, 0.138, 0.278, 0.568, 0.812, 0.934, 1.00]
    )

    private static let richContrastToneSpline = MonotoneCubicSpline(
        xs: [0.00, 0.25, 0.50, 0.75, 1.00],
        ys: [0.00, 0.195, 0.492, 0.788, 1.00]
    )

    private static let neutralMonoToneSpline = MonotoneCubicSpline(
        xs: [0.00, 0.18, 0.50, 0.85, 1.00],
        ys: [0.008, 0.145, 0.515, 0.898, 0.992]
    )

    static func apply(
        to inputImage: CIImage,
        extent: CGRect,
        pipeline: FilmColorPipeline,
        fusionStrength: Float = 0.65,
        applySpatialAlgorithms: Bool = true,
        proRAWPreFused: Bool = false,
        previewState: AppleAutoEnhancePreviewState? = nil
    ) -> CIImage {
        guard !extent.isEmpty, !extent.isInfinite else { return inputImage }

        let s = min(1.0, max(0.0, fusionStrength))
        let spatialScale: Float = proRAWPreFused ? 0.30 : 1.0
        let effSpatial = s * spatialScale
        let safeSDR = clampUnitRange(inputImage, extent: extent)

        switch pipeline {
        case .appleNatural:
            guard s > 1e-4 else { return safeSDR }
            var out = safeSDR
            if applySpatialAlgorithms && effSpatial > 1e-4 {
                out = applyHighlightShadow(
                    to: out,
                    shadowAmount: 0.24 * effSpatial,
                    highlightAmount: 1.0 - 0.11 * effSpatial
                )
            }
            out = applyVibrance(to: out, amount: 0.16 * s)
            if applySpatialAlgorithms && !proRAWPreFused {
                out = applySharpenLuminance(to: out, extent: extent, sharpness: 0.24 * s, radius: 1.4)
            }
            return out.cropped(to: extent)

        case .appleAutoEnhance:
            guard s > 1e-4 else { return safeSDR }
            let baseParams: AppleAutoEnhanceParameters
            if let previewState {
                baseParams = previewState.resolveBaseParameters(for: safeSDR, extent: extent)
            } else {
                baseParams = analyzeAutoEnhance(image: safeSDR, extent: extent)
            }
            let params = baseParams.scaled(by: s, spatialScale: spatialScale)

            var out = safeSDR
            if params.hasToneCurveAdjustment {
                out = applyToneCurve(
                    to: out,
                    p0: params.point0,
                    p1: params.point1,
                    p2: params.point2,
                    p3: params.point3,
                    p4: params.point4
                )
            }
            if applySpatialAlgorithms && params.hasHighlightShadowAdjustment {
                out = applyHighlightShadow(
                    to: out,
                    shadowAmount: params.shadowAmount,
                    highlightAmount: params.highlightAmount
                )
            }
            if params.hasVibranceAdjustment {
                out = applyVibrance(to: out, amount: params.vibranceAmount)
            }
            if applySpatialAlgorithms && !proRAWPreFused {
                out = applySharpenLuminance(to: out, extent: extent, sharpness: 0.20 * s, radius: 1.4)
            }
            return out.cropped(to: extent)

        case .appleRichContrast:
            guard s > 1e-4 else { return safeSDR }
            let sc = CGFloat(s)
            var out = applyToneCurve(
                to: safeSDR,
                p0: CGPoint(x: 0.0, y: 0.0),
                p1: CGPoint(x: 0.25, y: 0.25 + (0.195 - 0.25) * sc),
                p2: CGPoint(x: 0.50, y: 0.50 + (0.492 - 0.50) * sc),
                p3: CGPoint(x: 0.75, y: 0.75 + (0.788 - 0.75) * sc),
                p4: CGPoint(x: 1.0, y: 1.0)
            )
            if applySpatialAlgorithms && effSpatial > 1e-4 {
                out = applyHighlightShadow(
                    to: out,
                    shadowAmount: 0.10 * effSpatial,
                    highlightAmount: 1.0 - 0.15 * effSpatial
                )
            }
            out = applyVibrance(to: out, amount: 0.24 * s)
            if applySpatialAlgorithms && !proRAWPreFused {
                out = applySharpenLuminance(to: out, extent: extent, sharpness: 0.34 * s, radius: 1.5)
            }
            return out.cropped(to: extent)

        case .appleNeutralMono:
            var out = safeSDR
            if applySpatialAlgorithms && effSpatial > 1e-4 {
                out = applyHighlightShadow(
                    to: out,
                    shadowAmount: 0.18 * effSpatial,
                    highlightAmount: 1.0 - 0.12 * effSpatial
                )
            }
            let mono = CIFilter.photoEffectMono()
            mono.inputImage = out
            out = (mono.outputImage ?? out).cropped(to: extent)
            if applySpatialAlgorithms && !proRAWPreFused && s > 1e-4 {
                out = applySharpenLuminance(to: out, extent: extent, sharpness: 0.30 * s, radius: 1.5)
            }
            return out.cropped(to: extent)

        default:
            return inputImage.cropped(to: extent)
        }
    }

    static func analyzeAutoEnhance(image: CIImage, extent: CGRect) -> AppleAutoEnhanceParameters {
        let proxy = makeAnalysisProxy(from: image, extent: extent, maxEdge: 128)
        let systemFilters = proxy.autoAdjustmentFilters(options: [
            .redEye: false,
            .enhance: true,
            .features: []
        ])

        var result = AppleAutoEnhanceParameters.identity
        let toneCap: CGFloat = 0.95
        let hsCap: Float = 0.95
        let vibranceCap: Float = 0.85

        for filter in systemFilters {
            switch filter.name {
            case "CIToneCurve":
                func readPoint(_ key: String, fallback: CGPoint) -> CGPoint {
                    guard let vec = filter.value(forKey: key) as? CIVector else { return fallback }
                    let rx = min(1.0, max(0.0, vec.x))
                    let ry = min(1.0, max(0.0, vec.y))
                    return CGPoint(
                        x: fallback.x + (rx - fallback.x) * toneCap,
                        y: fallback.y + (ry - fallback.y) * toneCap
                    )
                }
                let p0 = readPoint("inputPoint0", fallback: CGPoint(x: 0.0, y: 0.0))
                let p1 = readPoint("inputPoint1", fallback: CGPoint(x: 0.25, y: 0.25))
                let p2 = readPoint("inputPoint2", fallback: CGPoint(x: 0.50, y: 0.50))
                let p3 = readPoint("inputPoint3", fallback: CGPoint(x: 0.75, y: 0.75))
                let p4 = readPoint("inputPoint4", fallback: CGPoint(x: 1.0, y: 1.0))

                result.point0 = p0
                result.point1 = CGPoint(x: max(p0.x + 1e-3, p1.x), y: max(p0.y, p1.y))
                result.point2 = CGPoint(x: max(result.point1.x + 1e-3, p2.x), y: max(result.point1.y, p2.y))
                result.point3 = CGPoint(x: max(result.point2.x + 1e-3, p3.x), y: max(result.point2.y, p3.y))
                result.point4 = CGPoint(x: min(1.0, max(result.point3.x + 1e-3, p4.x)), y: min(1.0, max(result.point3.y, p4.y)))

            case "CIHighlightShadowAdjust":
                if let rawShadow = filter.value(forKey: "inputShadowAmount") as? NSNumber {
                    let s = rawShadow.floatValue
                    if s.isFinite {
                        result.shadowAmount = min(0.55, max(-0.18, s * hsCap))
                    }
                }
                if let rawHighlight = filter.value(forKey: "inputHighlightAmount") as? NSNumber {
                    let h = rawHighlight.floatValue
                    if h.isFinite {
                        let damped = 1.0 - (1.0 - h) * hsCap
                        result.highlightAmount = min(1.0, max(0.72, damped))
                    }
                }

            case "CIVibrance":
                if let rawVib = filter.value(forKey: "inputAmount") as? NSNumber {
                    let v = rawVib.floatValue
                    if v.isFinite {
                        result.vibranceAmount = min(0.38, max(-0.30, v * vibranceCap))
                    }
                }

            default:
                continue
            }
        }

        return result
    }

    @inline(__always)
    static func evaluateLUT(encoded input: SIMD3<Float>, compiled c: CubeLUTGenerator.CompiledRecipe) -> SIMD3<Float> {
        var linear = CubeLUTGenerator.srgbToLinear(simd_clamp(input, .zero, SIMD3<Float>(repeating: 1.0)))
        linear = CubeLUTGenerator.applyExposureAndWB(linear, compiled: c)
        linear = CubeLUTGenerator.applyColorMatrix(linear, compiled: c)
        linear = CubeLUTGenerator.applyLinearHighlightProtection(linear, compiled: c, threshold: 0.62)

        if c.pipeline == .appleNeutralMono {
            return evaluateNeutralMonoLUT(linear, compiled: c)
        }

        if c.isMonochrome {
            return CubeLUTGenerator.evaluateMonochromeLinear(linear, compiled: c)
        }

        let s = c.appleFusionStrength
        let toneSpline: MonotoneCubicSpline
        let vibranceBase: Float
        switch c.pipeline {
        case .appleNatural:
            toneSpline = naturalToneSpline
            vibranceBase = 0.16
        case .appleAutoEnhance:
            toneSpline = autoEnhanceReferenceSpline
            vibranceBase = 0.22
        case .appleRichContrast:
            toneSpline = richContrastToneSpline
            vibranceBase = 0.24
        default:
            toneSpline = naturalToneSpline
            vibranceBase = 0.0
        }

        var lab = CubeLUTGenerator.linearToOKLab(simd_max(.zero, linear), space: c.space)
        var L = min(1.0, max(0.0, lab.x))
        var a = lab.y
        var b = lab.z
        var chroma = hypotf(a, b)

        (a, b) = CubeLUTGenerator.applyPrimaryHueShifts(a: a, b: b, chroma: chroma, compiled: c)
        (a, b, chroma) = CubeLUTGenerator.applyDIRPurity(a: a, b: b, chroma: chroma, compiled: c)
        L = CubeLUTGenerator.applyColorChromeDensity(L: L, a: a, b: b, chroma: chroma, compiled: c)

        let percL = CubeLUTGenerator.encodeTransferScalar(L * L * L)
        let fullTonePercL = min(1.0, max(0.0, toneSpline.evaluate(percL)))
        let appleTonedPercL = percL + (fullTonePercL - percL) * s
        let mappedPercL = CubeLUTGenerator.applyMonotonicToneCurve(
            appleTonedPercL,
            contrast: c.contrast,
            shadowToe: c.shadowToe,
            highlightAdjust: -c.highlightRollOff,
            whitePoint: c.whitePoint,
            blackFloorLift: c.blackFloorLift
        )
        let mappedL = cbrtf(max(0.0, CubeLUTGenerator.decodeTransferScalar(mappedPercL)))

        let h = chroma > 1e-5 ? atan2f(b, a) : 0.0
        let skinProtect = CubeLUTGenerator.skinToneProtectionWeight(hue: h, chroma: chroma, L: mappedL)
        let mutedWeight = expf(-chroma * 4.5)
        let vibranceGain = vibranceBase * s
        let appleVibranceScale = 1.0 + vibranceGain * 1.35 * mutedWeight * (1.0 - 0.72 * skinProtect)

        let shadowChromaGuard = CubeLUTGenerator.smoothstep(0.03, 0.18, percL)
        let lumaRatio = min(1.12, max(0.88, (mappedL + 0.08) / (L + 0.08)))
        let toneChromaFactor = 1.0 + (lumaRatio - 1.0) * shadowChromaGuard
        let highlightDesat = 1.0 - 0.18 * CubeLUTGenerator.smoothstep(0.86, 1.0, mappedPercL)
        let midtoneBell = 4.0 * mappedPercL * (1.0 - mappedPercL)
        let effectiveSat = max(0.0, c.baseSaturation * (1.0 + c.midtoneSaturationBoost * midtoneBell))

        let totalChromaScale = effectiveSat * appleVibranceScale * toneChromaFactor * highlightDesat
        a *= totalChromaScale
        b *= totalChromaScale

        (a, b) = CubeLUTGenerator.applySplitToning(a: a, b: b, mappedPercL: mappedPercL, compiled: c)
        lab = SIMD3<Float>(mappedL, a, b)

        let mappedLinear = CubeLUTGenerator.oklabToGamutMappedLinear(lab, space: c.space)
        return CubeLUTGenerator.linearToSRGB(mappedLinear)
    }

    @inline(__always)
    private static func evaluateNeutralMonoLUT(_ linear: SIMD3<Float>, compiled c: CubeLUTGenerator.CompiledRecipe) -> SIMD3<Float> {
        let linMono = min(1.0, max(0.0, simd_dot(linear, c.monoWeights)))
        let percL = CubeLUTGenerator.encodeTransferScalar(linMono)
        let fullMonoTone = min(1.0, max(0.0, neutralMonoToneSpline.evaluate(percL)))
        let toneWeight = 0.35 + 0.65 * c.appleFusionStrength
        let appleMonoTone = percL + (fullMonoTone - percL) * toneWeight
        let mapped = CubeLUTGenerator.applyMonotonicToneCurve(
            appleMonoTone,
            contrast: c.contrast,
            shadowToe: c.shadowToe,
            highlightAdjust: -c.highlightRollOff,
            whitePoint: c.whitePoint,
            blackFloorLift: c.blackFloorLift
        )

        guard c.hasSplitTone else {
            return SIMD3<Float>(repeating: mapped)
        }

        let mappedL = cbrtf(max(0.0, CubeLUTGenerator.decodeTransferScalar(mapped)))
        let (a, b) = CubeLUTGenerator.applySplitToning(a: 0.0, b: 0.0, mappedPercL: mapped, compiled: c)
        let mappedLinear = CubeLUTGenerator.oklabToGamutMappedLinear(SIMD3<Float>(mappedL, a, b), space: c.space)
        return CubeLUTGenerator.linearToSRGB(mappedLinear)
    }

    private static func clampUnitRange(_ image: CIImage, extent: CGRect) -> CIImage {
        let clamp = CIFilter.colorClamp()
        clamp.inputImage = image
        clamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        clamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        return (clamp.outputImage ?? image).cropped(to: extent)
    }

    private static func applyHighlightShadow(
        to image: CIImage,
        shadowAmount: Float,
        highlightAmount: Float
    ) -> CIImage {
        let filter = CIFilter.highlightShadowAdjust()
        filter.inputImage = image
        filter.shadowAmount = shadowAmount
        filter.highlightAmount = highlightAmount
        filter.radius = 0.0
        return filter.outputImage ?? image
    }

    private static func applyVibrance(to image: CIImage, amount: Float) -> CIImage {
        let filter = CIFilter.vibrance()
        filter.inputImage = image
        filter.amount = amount
        return filter.outputImage ?? image
    }

    private static func applyToneCurve(
        to image: CIImage,
        p0: CGPoint,
        p1: CGPoint,
        p2: CGPoint,
        p3: CGPoint,
        p4: CGPoint
    ) -> CIImage {
        let filter = CIFilter.toneCurve()
        filter.inputImage = image
        filter.point0 = p0
        filter.point1 = p1
        filter.point2 = p2
        filter.point3 = p3
        filter.point4 = p4
        return filter.outputImage ?? image
    }

    private static func applySharpenLuminance(
        to image: CIImage,
        extent: CGRect,
        sharpness: Float,
        radius: Float
    ) -> CIImage {
        let filter = CIFilter.sharpenLuminance()
        filter.inputImage = image.clampedToExtent()
        filter.sharpness = sharpness
        filter.radius = radius
        return (filter.outputImage ?? image).cropped(to: extent)
    }

    private static func makeAnalysisProxy(from image: CIImage, extent: CGRect, maxEdge: CGFloat) -> CIImage {
        let normalized = extent.origin == .zero
            ? image
            : image.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
        let longest = max(extent.width, extent.height)
        guard longest > maxEdge else {
            return normalized.cropped(to: CGRect(origin: .zero, size: extent.size))
        }
        let scale = maxEdge / longest
        let outW = max(8.0, (extent.width * scale).rounded())
        let outH = max(8.0, (extent.height * scale).rounded())
        return normalized
            .transformed(by: CGAffineTransform(scaleX: outW / extent.width, y: outH / extent.height))
            .cropped(to: CGRect(x: 0, y: 0, width: outW, height: outH))
    }
}
