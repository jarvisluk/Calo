import Foundation
import simd

/// 行和归一化的 3x3 色彩矩阵（确保中性灰 R=G=B 经过矩阵后仍严格保持白平衡不偏色）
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

    /// 对单个像素做矩阵乘法（单点调用会自动行归一化；批量烘焙 LUT 时请先取 `rowNormalized` 再调用 `applyNormalized(to:)`）
    @inline(__always)
    public func apply(to rgb: SIMD3<Float>) -> SIMD3<Float> {
        rowNormalized.applyNormalized(to: rgb)
    }

    /// 假定矩阵已行归一化后的极速乘法（避免 33³ 循环内重复计算归一化）
    @inline(__always)
    public func applyNormalized(to rgb: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(
            simd_dot(rRow, rgb),
            simd_dot(gRow, rgb),
            simd_dot(bRow, rgb)
        )
    }
}

/// 胶片色彩科学与质感配方（由专属 `FilmColorPipeline` 驱动核心色彩管线烘焙进 33³ 3D LUT，并在统一 Metal/Core Image 中叠加对应流派的空间光学阶段）
public struct FilmRecipe: Codable, Equatable, Sendable {
    // MARK: - 0. 色彩科学与空间光学渲染管线类型
    public var pipeline: FilmColorPipeline

    // MARK: - 1. 线性曝光与亮度守恒白平衡偏移 (LB / CC)
    public var exposureEV: Float
    /// 色温偏移（-1.0 冷蓝 <-> +1.0 暖琥珀）
    public var wbTemperatureShift: Float
    /// 色调偏移（-1.0 青绿 <-> +1.0 洋红）
    public var wbTintShift: Float

    // MARK: - 2. 3x3 基底矩阵、OKLab 三原色平滑色相校准与色彩密度
    public var colorMatrix: ColorMatrix3x3
    /// 红色色相偏移（-1.0 偏品红/深红 <-> +1.0 偏暖橙红）
    public var redHueShift: Float
    /// 绿色色相偏移（-1.0 偏冷翠青绿 <-> +1.0 偏暖黄绿）
    public var greenHueShift: Float
    /// 蓝色色相偏移（-1.0 偏深钴紫蓝 <-> +1.0 偏理光/富士青蓝）
    public var blueHueShift: Float
    /// 层间色彩纯度（OKLab 软上限增艳，提升中低纯度色彩而不砸穿高饱和色域）
    public var dirCouplerPurity: Float
    /// 高饱和色彩密度（富士 Color Chrome 原理：压实高饱和色块明度，消除数码荧光感）
    public var colorChromeDensity: Float

    // MARK: - 3. 严格单调影调曲线与亮度耦合饱和度
    public var contrast: Float
    /// 白点锚点（负值压低纸白上限更柔和，正值拉伸亮部至通透纯白，范围 -0.25 ~ +0.25）
    public var whitePoint: Float
    /// 黑点锚点（负值压实黑场增加通透度而不死黑，正值轻抬胶片柔黑 D_min，范围 -0.12 ~ +0.12）
    public var blackFloorLift: Float
    /// 双向高光调节（正值压缩/找回过曝高光肩部，负值柔和提亮高光通透度，范围 -0.85 ~ +0.85）
    public var highlightRollOff: Float
    /// 双向暗部调节（正值压深暗部反差，负值提亮暗部细节，范围 -0.50 ~ +0.50）
    public var shadowToe: Float
    /// 基础全局饱和度
    public var baseSaturation: Float
    /// Luma 中间调饱和度增益（中间调浓郁，高光与暗部自然收敛）
    public var midtoneSaturationBoost: Float

    // MARK: - 4. 冷暖分离色调（纯黑与纯白两端收敛至 0）
    public var shadowTint: SIMD3<Float>
    public var highlightTint: SIMD3<Float>
    public var splitBalance: Float

    // MARK: - 5. 黑白模式与线性光学滤镜通道权重
    public var isMonochrome: Bool
    public var monoChannelWeights: SIMD3<Float>

    // MARK: - 6. 可选空间光学胶片质感（默认 0.0 保持纯净直出，按需开启）
    /// 红光片基高光晕染（仅作用于极高光 > 0.90 区域，绝不导致全图发灰起雾）
    public var halationAmount: Float
    public var halationRadius: Float
    /// 单色亮度胶片颗粒（钟形中间调权重，纯灰度零彩噪）
    public var grainIntensity: Float
    public var grainSize: Float
    /// 光学暗角（干净的镜头边角衰减）
    public var vignetteAmount: Float

    public var hasSpatialEffects: Bool {
        halationAmount > 0.005 || grainIntensity > 0.005 || vignetteAmount > 0.005
    }

    /// 是否需要执行 GPU 空间光学阶段（用户开启了光晕/颗粒/暗角，或当前管线具备固有光学特征）
    public var requiresSpatialPass: Bool {
        hasSpatialEffects || pipeline.hasIntrinsicSpatialOptics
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
        vignetteAmount: Float = 0.0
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
    }

    public static let neutral = FilmRecipe()
}

/// 2D 色调分离色轮坐标工具（极坐标色相 0~2π + 强度 0~1 与亮度中性 RGB 偏移双向无损映射）
public enum SplitToneWheelMapper {
    public static let maxAmplitude: Float = 0.058

    /// 从色轮单位圆坐标 (x, y)（r = hypot(x, y) ∈ [0, 1]）生成亮度中性的 RGB 色调偏移向量
    public static func rgbTint(fromWheelPoint point: SIMD2<Float>) -> SIMD3<Float> {
        let strength = min(1.0, hypotf(point.x, point.y))
        guard strength > 1e-4 else { return .zero }
        let angle = atan2f(point.y, point.x) // 0=红, 60°=黄, 120°=绿, 180°=青, -120°=蓝, -60°=品红
        let hueDeg = (angle * 180.0 / .pi).truncatingRemainder(dividingBy: 360.0)
        let h = hueDeg < 0 ? hueDeg + 360.0 : hueDeg

        // 纯色相角 -> 饱和基准 RGB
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

        // 扣除 Display P3 亮度分量，保证纯色度分离色调不改变暗部/高光亮度
        let luma = 0.22897456 * pure.x + 0.69173852 * pure.y + 0.07928691 * pure.z
        let zeroLuma = pure - SIMD3<Float>(repeating: luma)
        let norm = max(1e-4, simd_length(zeroLuma))
        return (zeroLuma / norm) * (maxAmplitude * strength)
    }

    /// 从 RGB 色调偏移向量反推色轮单位圆坐标 (x, y)（用于内置预设在色轮上精准回显）
    public static func wheelPoint(fromRGBTint tint: SIMD3<Float>) -> SIMD2<Float> {
        let len = simd_length(tint)
        guard len > 1e-5 else { return .zero }
        // 对立色平面投影（与 0°=红、120°=绿、240°=蓝 精确对齐）
        let oppX = tint.x - 0.5 * tint.y - 0.5 * tint.z
        let oppY = 0.8660254 * (tint.y - tint.z)
        let angle = atan2f(oppY, oppX)
        let strength = min(1.0, len / maxAmplitude)
        return SIMD2<Float>(strength * cosf(angle), strength * sinf(angle))
    }

    /// 返回本地化的色相角度与强度读数（如 "Amber 42%" / "暖琥珀 42%"）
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
