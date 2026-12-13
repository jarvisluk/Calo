import Foundation
import simd

public struct ColorMatrix3x3: Codable, Equatable, Sendable {
    public var rRow: SIMD3<Float>
    public var gRow: SIMD3<Float>
    public var bRow: SIMD3<Float>

    public static let identity = ColorMatrix3x3(
        rRow: SIMD3<Float>(1, 0, 0),
        gRow: SIMD3<Float>(0, 1, 0),
        bRow: SIMD3<Float>(0, 0, 1)
    )

    public init(rRow: SIMD3<Float>, gRow: SIMD3<Float>, bRow: SIMD3<Float>) {
        self.rRow = rRow
        self.gRow = gRow
        self.bRow = bRow
    }

    public var rowNormalized: ColorMatrix3x3 {
        func normalizeRow(_ row: SIMD3<Float>) -> SIMD3<Float> {
            let sum = row.x + row.y + row.z
            guard abs(sum) > 1e-5 else { return row }
            return row / sum
        }
        return ColorMatrix3x3(
            rRow: normalizeRow(rRow),
            gRow: normalizeRow(gRow),
            bRow: normalizeRow(bRow)
        )
    }

    @inline(__always)
    public func apply(to rgb: SIMD3<Float>) -> SIMD3<Float> {
        rowNormalized.applyNormalized(to: rgb)
    }

    @inline(__always)
    public func applyNormalized(to rgb: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(
            simd_dot(rRow, rgb),
            simd_dot(gRow, rgb),
            simd_dot(bRow, rgb)
        )
    }
}

public struct FilmRecipe: Codable, Equatable, Sendable {
    public var pipeline: FilmColorPipeline

    public var exposureEV: Float
    public var wbTemperatureShift: Float
    public var wbTintShift: Float

    public var colorMatrix: ColorMatrix3x3
    public var redHueShift: Float
    public var greenHueShift: Float
    public var blueHueShift: Float
    public var dirCouplerPurity: Float
    public var colorChromeDensity: Float

    public var contrast: Float
    public var whitePoint: Float
    public var blackFloorLift: Float
    public var highlightRollOff: Float
    public var shadowToe: Float
    public var baseSaturation: Float
    public var midtoneSaturationBoost: Float

    public var shadowTint: SIMD3<Float>
    public var highlightTint: SIMD3<Float>
    public var splitBalance: Float

    public var isMonochrome: Bool
    public var monoChannelWeights: SIMD3<Float>

    public var halationAmount: Float
    public var halationRadius: Float
    public var grainIntensity: Float
    public var grainSize: Float
    public var vignetteAmount: Float
    public var appleFusionStrength: Float

    public var hasSpatialEffects: Bool {
        halationAmount > 0.005 || grainIntensity > 0.005 || vignetteAmount > 0.005
    }

    public var requiresSpatialPass: Bool {
        hasSpatialEffects || pipeline.hasIntrinsicSpatialOptics
    }

    public var appleUserAdjustmentDeltaRecipe: FilmRecipe? {
        guard pipeline.isAppleNative else { return nil }
        var delta = self
        delta.pipeline = .standard
        delta.halationAmount = 0.0
        delta.halationRadius = 0.018
        delta.grainIntensity = 0.0
        delta.grainSize = 1.0
        delta.vignetteAmount = 0.0
        delta.appleFusionStrength = FilmRecipe.neutral.appleFusionStrength
        if pipeline.isInherentMonochrome {
            delta.isMonochrome = false
            delta.monoChannelWeights = FilmRecipe.neutral.monoChannelWeights
            delta.baseSaturation = 1.0
            delta.midtoneSaturationBoost = 0.0
            delta.colorMatrix = .identity
            delta.redHueShift = 0.0
            delta.greenHueShift = 0.0
            delta.blueHueShift = 0.0
            delta.dirCouplerPurity = 0.0
            delta.colorChromeDensity = 0.0
        }
        return delta == .neutral ? nil : delta
    }

    public init(
        pipeline: FilmColorPipeline = .standard,
        exposureEV: Float = 0.0,
        wbTemperatureShift: Float = 0.0,
        wbTintShift: Float = 0.0,
        colorMatrix: ColorMatrix3x3 = .identity,
        redHueShift: Float = 0.0,
        greenHueShift: Float = 0.0,
        blueHueShift: Float = 0.0,
        dirCouplerPurity: Float = 0.0,
        colorChromeDensity: Float = 0.0,
        contrast: Float = 0.0,
        whitePoint: Float = 0.0,
        blackFloorLift: Float = 0.0,
        highlightRollOff: Float = 0.0,
        shadowToe: Float = 0.0,
        baseSaturation: Float = 1.0,
        midtoneSaturationBoost: Float = 0.0,
        shadowTint: SIMD3<Float> = .zero,
        highlightTint: SIMD3<Float> = .zero,
        splitBalance: Float = 0.5,
        isMonochrome: Bool = false,
        monoChannelWeights: SIMD3<Float> = SIMD3<Float>(0.299, 0.587, 0.114),
        halationAmount: Float = 0.0,
        halationRadius: Float = 0.018,
        grainIntensity: Float = 0.0,
        grainSize: Float = 1.0,
        vignetteAmount: Float = 0.0,
        appleFusionStrength: Float = 0.65
    ) {
        self.pipeline = pipeline
        self.exposureEV = exposureEV
        self.wbTemperatureShift = wbTemperatureShift
        self.wbTintShift = wbTintShift
        self.colorMatrix = colorMatrix
        self.redHueShift = redHueShift
        self.greenHueShift = greenHueShift
        self.blueHueShift = blueHueShift
        self.dirCouplerPurity = dirCouplerPurity
        self.colorChromeDensity = colorChromeDensity
        self.contrast = contrast
        self.whitePoint = whitePoint
        self.blackFloorLift = blackFloorLift
        self.highlightRollOff = highlightRollOff
        self.shadowToe = shadowToe
        self.baseSaturation = baseSaturation
        self.midtoneSaturationBoost = midtoneSaturationBoost
        self.shadowTint = shadowTint
        self.highlightTint = highlightTint
        self.splitBalance = splitBalance
        self.isMonochrome = isMonochrome
        self.monoChannelWeights = monoChannelWeights
        self.halationAmount = halationAmount
        self.halationRadius = halationRadius
        self.grainIntensity = grainIntensity
        self.grainSize = grainSize
        self.vignetteAmount = vignetteAmount
        self.appleFusionStrength = min(1.0, max(0.0, appleFusionStrength))
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedMono = try c.decodeIfPresent(Bool.self, forKey: .isMonochrome) ?? false
        pipeline = try c.decodeIfPresent(FilmColorPipeline.self, forKey: .pipeline) ?? (decodedMono ? .ricohHiBW : .standard)
        exposureEV = try c.decodeIfPresent(Float.self, forKey: .exposureEV) ?? 0.0
        wbTemperatureShift = try c.decodeIfPresent(Float.self, forKey: .wbTemperatureShift) ?? 0.0
        wbTintShift = try c.decodeIfPresent(Float.self, forKey: .wbTintShift) ?? 0.0
        colorMatrix = try c.decodeIfPresent(ColorMatrix3x3.self, forKey: .colorMatrix) ?? .identity
        redHueShift = try c.decodeIfPresent(Float.self, forKey: .redHueShift) ?? 0.0
        greenHueShift = try c.decodeIfPresent(Float.self, forKey: .greenHueShift) ?? 0.0
        blueHueShift = try c.decodeIfPresent(Float.self, forKey: .blueHueShift) ?? 0.0
        dirCouplerPurity = try c.decodeIfPresent(Float.self, forKey: .dirCouplerPurity) ?? 0.0
        colorChromeDensity = try c.decodeIfPresent(Float.self, forKey: .colorChromeDensity) ?? 0.0
        contrast = try c.decodeIfPresent(Float.self, forKey: .contrast) ?? 0.0
        whitePoint = try c.decodeIfPresent(Float.self, forKey: .whitePoint) ?? 0.0
        blackFloorLift = try c.decodeIfPresent(Float.self, forKey: .blackFloorLift) ?? 0.0
        highlightRollOff = try c.decodeIfPresent(Float.self, forKey: .highlightRollOff) ?? 0.0
        shadowToe = try c.decodeIfPresent(Float.self, forKey: .shadowToe) ?? 0.0
        baseSaturation = try c.decodeIfPresent(Float.self, forKey: .baseSaturation) ?? 1.0
        midtoneSaturationBoost = try c.decodeIfPresent(Float.self, forKey: .midtoneSaturationBoost) ?? 0.0
        shadowTint = try c.decodeIfPresent(SIMD3<Float>.self, forKey: .shadowTint) ?? .zero
        highlightTint = try c.decodeIfPresent(SIMD3<Float>.self, forKey: .highlightTint) ?? .zero
        splitBalance = try c.decodeIfPresent(Float.self, forKey: .splitBalance) ?? 0.5
        isMonochrome = decodedMono
        monoChannelWeights = try c.decodeIfPresent(SIMD3<Float>.self, forKey: .monoChannelWeights) ?? SIMD3<Float>(0.299, 0.587, 0.114)
        halationAmount = try c.decodeIfPresent(Float.self, forKey: .halationAmount) ?? 0.0
        halationRadius = try c.decodeIfPresent(Float.self, forKey: .halationRadius) ?? 0.018
        grainIntensity = try c.decodeIfPresent(Float.self, forKey: .grainIntensity) ?? 0.0
        grainSize = try c.decodeIfPresent(Float.self, forKey: .grainSize) ?? 1.0
        vignetteAmount = try c.decodeIfPresent(Float.self, forKey: .vignetteAmount) ?? 0.0
        appleFusionStrength = min(1.0, max(0.0, try c.decodeIfPresent(Float.self, forKey: .appleFusionStrength) ?? 0.65))
    }

    public static let neutral = FilmRecipe()
}

public enum SplitToneWheelMapper {
    public static let maxAmplitude: Float = 0.058

    public static func rgbTint(fromWheelPoint point: SIMD2<Float>) -> SIMD3<Float> {
        let strength = min(1.0, hypotf(point.x, point.y))
        guard strength > 1e-4 else { return .zero }
        let angle = atan2f(point.y, point.x)
        let hueDeg = (angle * 180.0 / .pi).truncatingRemainder(dividingBy: 360.0)
        let h = hueDeg < 0 ? hueDeg + 360.0 : hueDeg

        let c: Float = 1.0
        let x: Float = c * (1.0 - abs(((h / 60.0).truncatingRemainder(dividingBy: 2.0)) - 1.0))
        let pure: SIMD3<Float>
        switch h {
        case 0..<60:    pure = SIMD3<Float>(c, x, 0)
        case 60..<120:  pure = SIMD3<Float>(x, c, 0)
        case 120..<180: pure = SIMD3<Float>(0, c, x)
        case 180..<240: pure = SIMD3<Float>(0, x, c)
        case 240..<300: pure = SIMD3<Float>(x, 0, c)
        default:        pure = SIMD3<Float>(c, 0, x)
        }

        let luma = 0.22897456 * pure.x + 0.69173852 * pure.y + 0.07928691 * pure.z
        let zeroLuma = pure - SIMD3<Float>(repeating: luma)
        let norm = max(1e-4, simd_length(zeroLuma))
        return (zeroLuma / norm) * (maxAmplitude * strength)
    }

    public static func wheelPoint(fromRGBTint tint: SIMD3<Float>) -> SIMD2<Float> {
        let len = simd_length(tint)
        guard len > 1e-5 else { return .zero }
        let oppX = tint.x - 0.5 * tint.y - 0.5 * tint.z
        let oppY = 0.8660254 * (tint.y - tint.z)
        let angle = atan2f(oppY, oppX)
        let strength = min(1.0, len / maxAmplitude)
        return SIMD2<Float>(strength * cosf(angle), strength * sinf(angle))
    }

    public static func describe(tint: SIMD3<Float>) -> String {
        let pt = wheelPoint(fromRGBTint: tint)
        let strength = min(1.0, hypotf(pt.x, pt.y))
        guard strength > 0.02 else { return CoreL10n.tr("split.neutral") }
        var deg = atan2f(pt.y, pt.x) * 180.0 / .pi
        if deg < 0 { deg += 360.0 }
        let key: String
        switch deg {
        case 0..<25, 335...360: key = "split.red"
        case 25..<65:           key = "split.amber"
        case 65..<105:          key = "split.yellow"
        case 105..<155:         key = "split.green"
        case 155..<205:         key = "split.cyan"
        case 205..<255:         key = "split.blue"
        case 255..<295:         key = "split.violet"
        default:                key = "split.magenta"
        }
        return String(format: "%@ %.0f%%", CoreL10n.tr(key), strength * 100.0)
    }
}
