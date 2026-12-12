import Foundation
import CoreGraphics
import CoreImage
import ImageIO

/// 直方图显示模式（RGB 彩色通道叠加 vs 单通道亮度）
public enum HistogramDisplayMode: String, Codable, CaseIterable, Sendable {
    case rgbOverlay = "RGB"
    case luminance = "LUMA"

    public var displayTitle: String {
        switch self {
        case .rgbOverlay: return CoreL10n.tr("histogram.rgb")
        case .luminance: return CoreL10n.tr("histogram.luma")
        }
    }

    public var shortBadge: String {
        switch self {
        case .rgbOverlay: return "RGB"
        case .luminance: return "L"
        }
    }
}

/// 图像 RGB + 亮度直方图与高光溢出 / HDR 动态范围余量统计快照（跨平台纯值类型）
public struct ImageHistogram: Equatable, Sendable {
    public static let defaultBinCount: Int = 64

    public let binCount: Int
    public let red: [Float]
    public let green: [Float]
    public let blue: [Float]
    public let luminance: [Float]
    /// 极暗部接近死黑像素比例（感知亮度 < 0.015）
    public let shadowClipFraction: Float
    /// 高光接近溢出比例（感知亮度 > 0.985 或峰值通道 >= 0.992）
    public let highlightClipFraction: Float
    /// 全局平均感知亮度 [0, 1]
    public let meanLuminance: Float
    /// HDR 线性高光峰值倍率（>= 1.0；纯 SDR 为 1.0）
    public let hdrPeakHeadroom: Float
    /// 线性通道超过 SDR 白点（> 1.02）的 HDR 高光像素比例
    public let hdrHighlightFraction: Float

    public var hasHDRHeadroom: Bool {
        hdrPeakHeadroom > 1.05
    }

    public static let empty = ImageHistogram(
        binCount: defaultBinCount,
        red: Array(repeating: 0, count: defaultBinCount),
        green: Array(repeating: 0, count: defaultBinCount),
        blue: Array(repeating: 0, count: defaultBinCount),
        luminance: Array(repeating: 0, count: defaultBinCount),
        shadowClipFraction: 0,
        highlightClipFraction: 0,
        meanLuminance: 0,
        hdrPeakHeadroom: 1.0,
        hdrHighlightFraction: 0
    )

    public init(
        binCount: Int,
        red: [Float],
        green: [Float],
        blue: [Float],
        luminance: [Float],
        shadowClipFraction: Float,
        highlightClipFraction: Float,
        meanLuminance: Float,
        hdrPeakHeadroom: Float = 1.0,
        hdrHighlightFraction: Float = 0.0
    ) {
        self.binCount = binCount
        self.red = red
        self.green = green
        self.blue = blue
        self.luminance = luminance
        self.shadowClipFraction = shadowClipFraction
        self.highlightClipFraction = highlightClipFraction
        self.meanLuminance = meanLuminance
        self.hdrPeakHeadroom = max(1.0, hdrPeakHeadroom)
        self.hdrHighlightFraction = max(0.0, hdrHighlightFraction)
    }
}

/// 高性能 RGB / 亮度直方图与 HDR 余量计算器（支持 8-bit 像素、HDR 线性浮点与 ImageIO 零全图解码采样）
public enum HistogramCalculator {
    // Display P3 亮度权重（与 Core Image / CubeLUTGenerator 严格一致）
    private static let lumaWeightR: Float = 0.22897456
    private static let lumaWeightG: Float = 0.69173852
    private static let lumaWeightB: Float = 0.07928691

    // 用于快速 8-bit 亮度统计的定点数权重（和 = 1024）
    private static let fixedWeightR: Int = 234
    private static let fixedWeightG: Int = 708
    private static let fixedWeightB: Int = 82

    /// 从 8-bit RGBA 或 BGRA 像素缓冲区单遍统计直方图
    public static func compute(
        fromRGBA8 bytes: UnsafePointer<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        binCount: Int = ImageHistogram.defaultBinCount,
        isBGRA: Bool = false
    ) -> ImageHistogram {
        let bins = max(8, binCount)
        guard width > 0, height > 0, bytesPerRow >= width * 4 else {
            return .empty
        }

        var rawR = [Float](repeating: 0, count: bins)
        var rawG = [Float](repeating: 0, count: bins)
        var rawB = [Float](repeating: 0, count: bins)
        var rawL = [Float](repeating: 0, count: bins)

        var shadowClipCount = 0
        var highlightClipCount = 0
        var lumaSum: Double = 0
        let totalPixels = width * height
        let maxBin = bins - 1

        for y in 0..<height {
            let rowPtr = bytes.advanced(by: y * bytesPerRow)
            for x in 0..<width {
                let offset = x * 4
                let r: Int
                let g: Int
                let b: Int
                if isBGRA {
                    b = Int(rowPtr[offset])
                    g = Int(rowPtr[offset + 1])
                    r = Int(rowPtr[offset + 2])
                } else {
                    r = Int(rowPtr[offset])
                    g = Int(rowPtr[offset + 1])
                    b = Int(rowPtr[offset + 2])
                }

                // 定点 Display P3 亮度：结果落在 0...255
                let lumaByte = (r * fixedWeightR + g * fixedWeightG + b * fixedWeightB + 512) >> 10
                let clampedLuma = min(255, max(0, lumaByte))

                let rIdx = min(maxBin, (r * maxBin + 127) / 255)
                let gIdx = min(maxBin, (g * maxBin + 127) / 255)
                let bIdx = min(maxBin, (b * maxBin + 127) / 255)
                let lIdx = min(maxBin, (clampedLuma * maxBin + 127) / 255)

                rawR[rIdx] += 1
                rawG[gIdx] += 1
                rawB[bIdx] += 1
                rawL[lIdx] += 1

                if clampedLuma < 4 { // < ~0.015
                    shadowClipCount += 1
                }
                if clampedLuma > 251 || max(r, max(g, b)) >= 253 { // > ~0.985 / >= ~0.992
                    highlightClipCount += 1
                }
                lumaSum += Double(clampedLuma) / 255.0
            }
        }

        return finalizeHistogram(
            rawR: rawR,
            rawG: rawG,
            rawB: rawB,
            rawL: rawL,
            totalPixels: totalPixels,
            shadowClipCount: shadowClipCount,
            highlightClipCount: highlightClipCount,
            lumaSum: lumaSum,
            hdrPeakHeadroom: 1.0,
            hdrHighlightCount: 0
        )
    }

    /// 从 32-bit 浮点像素缓冲区统计直方图与 HDR 高光余量
    public static func compute(
        fromRGBAFloat pixels: UnsafePointer<Float>,
        width: Int,
        height: Int,
        floatsPerRow: Int,
        binCount: Int = ImageHistogram.defaultBinCount,
        isLinearDisplayP3: Bool = true
    ) -> ImageHistogram {
        let bins = max(8, binCount)
        guard width > 0, height > 0, floatsPerRow >= width * 4 else {
            return .empty
        }

        var rawR = [Float](repeating: 0, count: bins)
        var rawG = [Float](repeating: 0, count: bins)
        var rawB = [Float](repeating: 0, count: bins)
        var rawL = [Float](repeating: 0, count: bins)

        var shadowClipCount = 0
        var highlightClipCount = 0
        var hdrHighlightCount = 0
        var maxLinearPeak: Float = 1.0
        var lumaSum: Double = 0
        let totalPixels = width * height
        let maxBinFloat = Float(bins - 1)

        for y in 0..<height {
            let rowPtr = pixels.advanced(by: y * floatsPerRow)
            for x in 0..<width {
                let idx = x * 4
                let rRaw = max(0.0, rowPtr[idx])
                let gRaw = max(0.0, rowPtr[idx + 1])
                let bRaw = max(0.0, rowPtr[idx + 2])

                let peak = max(rRaw, max(gRaw, bRaw))
                if peak.isFinite && peak > maxLinearPeak {
                    maxLinearPeak = peak
                }

                let rEnc: Float
                let gEnc: Float
                let bEnc: Float
                let linLuma: Float
                if isLinearDisplayP3 {
                    linLuma = rRaw * lumaWeightR + gRaw * lumaWeightG + bRaw * lumaWeightB
                    if peak > 1.02 || linLuma > 1.02 {
                        hdrHighlightCount += 1
                    }
                    rEnc = encodeDisplayP3Transfer(min(1.0, rRaw))
                    gEnc = encodeDisplayP3Transfer(min(1.0, gRaw))
                    bEnc = encodeDisplayP3Transfer(min(1.0, bRaw))
                } else {
                    if peak > 1.02 {
                        hdrHighlightCount += 1
                    }
                    rEnc = min(1.0, rRaw)
                    gEnc = min(1.0, gRaw)
                    bEnc = min(1.0, bRaw)
                    linLuma = 0
                }

                let lEnc: Float = {
                    if isLinearDisplayP3 {
                        return encodeDisplayP3Transfer(min(1.0, linLuma))
                    } else {
                        return min(1.0, max(0.0, rEnc * lumaWeightR + gEnc * lumaWeightG + bEnc * lumaWeightB))
                    }
                }()

                let rIdx = min(bins - 1, max(0, Int((rEnc * maxBinFloat).rounded())))
                let gIdx = min(bins - 1, max(0, Int((gEnc * maxBinFloat).rounded())))
                let bIdx = min(bins - 1, max(0, Int((bEnc * maxBinFloat).rounded())))
                let lIdx = min(bins - 1, max(0, Int((lEnc * maxBinFloat).rounded())))

                rawR[rIdx] += 1
                rawG[gIdx] += 1
                rawB[bIdx] += 1
                rawL[lIdx] += 1

                if lEnc < 0.015 {
                    shadowClipCount += 1
                }
                if lEnc > 0.985 || max(rEnc, max(gEnc, bEnc)) >= 0.992 {
                    highlightClipCount += 1
                }
                lumaSum += Double(lEnc)
            }
        }

        return finalizeHistogram(
            rawR: rawR,
            rawG: rawG,
            rawB: rawB,
            rawL: rawL,
            totalPixels: totalPixels,
            shadowClipCount: shadowClipCount,
            highlightClipCount: highlightClipCount,
            lumaSum: lumaSum,
            hdrPeakHeadroom: maxLinearPeak,
            hdrHighlightCount: hdrHighlightCount
        )
    }

    /// 从任意 CGImage（自动识别 8-bit SDR 与 10/16-bit HDR PQ/Extended-Linear）计算直方图
    public static func compute(
        from cgImage: CGImage,
        binCount: Int = ImageHistogram.defaultBinCount
    ) -> ImageHistogram {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return .empty }

        let maxEdge = 160
        let scale = min(1.0, Double(maxEdge) / Double(max(w, h)))
        let targetW = max(1, Int((Double(w) * scale).rounded()))
        let targetH = max(1, Int((Double(h) * scale).rounded()))

        let hasHDRSignal: Bool = {
            if cgImage.bitsPerComponent > 8 {
                return true
            }
            if let cs = cgImage.colorSpace, CGColorSpaceUsesITUR_2100TF(cs) || cs.isHDR() {
                return true
            }
            if #available(iOS 18.0, macOS 15.0, *) {
                if cgImage.contentHeadroom > 1.02 {
                    return true
                }
            }
            return false
        }()

        if hasHDRSignal {
            let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
                ?? CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
                ?? CGColorSpaceCreateDeviceRGB()
            let ciContext = CIContext(options: [
                .workingColorSpace: linearP3,
                .workingFormat: CIFormat.RGBAh,
                .cacheIntermediates: false
            ])
            let ciInput = CIImage(cgImage: cgImage)
            return compute(
                from: ciInput,
                using: ciContext,
                workingColorSpace: linearP3,
                outputColorSpace: CGColorSpace(name: CGColorSpace.displayP3) ?? linearP3,
                binCount: binCount,
                includeHDR: true
            )
        }

        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var buffer = [UInt8](repeating: 0, count: targetW * targetH * 4)
        guard let ctx = CGContext(
            data: &buffer,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW * 4,
            space: p3,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return .empty
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

        return buffer.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return .empty }
            return compute(
                fromRGBA8: base,
                width: targetW,
                height: targetH,
                bytesPerRow: targetW * 4,
                binCount: binCount,
                isBGRA: false
            )
        }
    }

    /// 从 Core Image 图像管线直接计算直方图（支持 HDR 线性浮点统计与 SDR 快速统计）
    public static func compute(
        from ciImage: CIImage,
        using ciContext: CIContext,
        workingColorSpace: CGColorSpace,
        outputColorSpace: CGColorSpace,
        binCount: Int = ImageHistogram.defaultBinCount,
        includeHDR: Bool = false
    ) -> ImageHistogram {
        let extent = ciImage.extent
        guard !extent.isEmpty, !extent.isInfinite else { return .empty }

        let normalized = extent.origin == .zero
            ? ciImage
            : ciImage.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))

        let maxEdge: CGFloat = 160.0
        let longest = max(extent.width, extent.height)
        let scale = min(1.0, maxEdge / max(1.0, longest))
        let targetW = max(1, Int((extent.width * scale).rounded()))
        let targetH = max(1, Int((extent.height * scale).rounded()))
        let scaled = normalized.transformed(by: CGAffineTransform(
            scaleX: CGFloat(targetW) / max(1.0, extent.width),
            y: CGFloat(targetH) / max(1.0, extent.height)
        ))
        let bounds = CGRect(x: 0, y: 0, width: targetW, height: targetH)

        if includeHDR {
            var floatBuffer = [Float](repeating: 0, count: targetW * targetH * 4)
            let rowBytes = targetW * 4 * MemoryLayout<Float>.size
            floatBuffer.withUnsafeMutableBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                ciContext.render(
                    scaled.cropped(to: bounds),
                    toBitmap: base,
                    rowBytes: rowBytes,
                    bounds: bounds,
                    format: .RGBAf,
                    colorSpace: workingColorSpace
                )
            }
            return floatBuffer.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return .empty }
                return compute(
                    fromRGBAFloat: base,
                    width: targetW,
                    height: targetH,
                    floatsPerRow: targetW * 4,
                    binCount: binCount,
                    isLinearDisplayP3: true
                )
            }
        } else {
            var byteBuffer = [UInt8](repeating: 0, count: targetW * targetH * 4)
            let rowBytes = targetW * 4
            byteBuffer.withUnsafeMutableBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                ciContext.render(
                    scaled.cropped(to: bounds),
                    toBitmap: base,
                    rowBytes: rowBytes,
                    bounds: bounds,
                    format: .RGBA8,
                    colorSpace: outputColorSpace
                )
            }
            return byteBuffer.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return .empty }
                return compute(
                    fromRGBA8: base,
                    width: targetW,
                    height: targetH,
                    bytesPerRow: rowBytes,
                    binCount: binCount,
                    isBGRA: false
                )
            }
        }
    }

    /// 从磁盘照片（HEIC / JPEG / DNG，自动请求 HDR 解码）降采样统计直方图
    public static func compute(
        fromImageURL url: URL,
        binCount: Int = 128
    ) -> ImageHistogram? {
        guard let src = CGImageSourceCreateWithURL(
            url as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ) else {
            return nil
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else {
            return nil
        }
        return compute(from: cg, binCount: binCount)
    }

    // MARK: - 内部归一化与平滑工具

    private static func finalizeHistogram(
        rawR: [Float],
        rawG: [Float],
        rawB: [Float],
        rawL: [Float],
        totalPixels: Int,
        shadowClipCount: Int,
        highlightClipCount: Int,
        lumaSum: Double,
        hdrPeakHeadroom: Float,
        hdrHighlightCount: Int
    ) -> ImageHistogram {
        let count = max(1, totalPixels)
        let bins = rawL.count

        let smoothR = smoothInteriorBins(rawR)
        let smoothG = smoothInteriorBins(rawG)
        let smoothB = smoothInteriorBins(rawB)
        let smoothL = smoothInteriorBins(rawL)

        // 稳健峰值归一化：优先取中间调 [1 ..< bins - 1] 的最大值，避免纯黑/纯白边界尖峰把中间调曲线压扁
        var interiorPeak: Float = 0
        if bins > 2 {
            for i in 1..<(bins - 1) {
                interiorPeak = max(interiorPeak, max(smoothR[i], max(smoothG[i], max(smoothB[i], smoothL[i]))))
            }
        }
        var fullPeak = interiorPeak
        if fullPeak <= 0 {
            for i in 0..<bins {
                fullPeak = max(fullPeak, max(smoothR[i], max(smoothG[i], max(smoothB[i], smoothL[i]))))
            }
        }
        let normDivisor = max(1.0, fullPeak)

        func normalize(_ arr: [Float]) -> [Float] {
            arr.map { min(1.0, max(0.0, $0 / normDivisor)) }
        }

        return ImageHistogram(
            binCount: bins,
            red: normalize(smoothR),
            green: normalize(smoothG),
            blue: normalize(smoothB),
            luminance: normalize(smoothL),
            shadowClipFraction: Float(shadowClipCount) / Float(count),
            highlightClipFraction: Float(highlightClipCount) / Float(count),
            meanLuminance: Float(lumaSum / Double(count)),
            hdrPeakHeadroom: max(1.0, hdrPeakHeadroom),
            hdrHighlightFraction: Float(hdrHighlightCount) / Float(count)
        )
    }

    /// 轻量 3-tap 内部平滑（边界 bin 0 与 bin N-1 不外溢到内部 bin，既消除量化锯齿又保持纯黑/纯白/纯色通道隔离）
    private static func smoothInteriorBins(_ raw: [Float]) -> [Float] {
        let n = raw.count
        guard n > 4 else { return raw }
        var out = raw
        for i in 1..<(n - 1) {
            let prev = i > 1 ? raw[i - 1] : raw[i]
            let next = i < n - 2 ? raw[i + 1] : raw[i]
            out[i] = 0.2 * prev + 0.6 * raw[i] + 0.2 * next
        }
        return out
    }

    @inline(__always)
    private static func encodeDisplayP3Transfer(_ v: Float) -> Float {
        let x = max(0.0, min(1.0, v))
        return x <= 0.0031308 ? (12.92 * x) : (1.055 * powf(x, 1.0 / 2.4) - 0.055)
    }
}
