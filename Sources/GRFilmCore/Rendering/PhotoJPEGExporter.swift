import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers

extension FilmRenderPipeline {
    /// 将任意已编码照片字节（如 HEIC / SDR / HDR Gain Map）转码或直通导出为标准 Display P3 JPEG，
    /// 完整保留 EXIF / TIFF / GPS / IPTC 与自适应 HDR 增益图；若源图已为 JPEG 且无需剥离 Gain Map 则零重压缩原样直通。
    public func exportImageDataAsJPEG(
        from data: Data,
        quality: Float = 0.92,
        preserveHDRGainMap: Bool = true
    ) -> Data? {
        guard !data.isEmpty else { return nil }

        if let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
           let typeStr = CGImageSourceGetType(src) as String?,
           let utType = UTType(typeStr),
           utType.conforms(to: .jpeg) {
            if preserveHDRGainMap || !HDRPipelineHelper.hasEmbeddedGainMap(in: src) {
                return data
            }
        }

        let hdrMode: PhotoHDRMode = preserveHDRGainMap ? .standard : .off
        guard let sources = decodeSourceImages(
            data: data,
            isRAW: false,
            isProRAW: false,
            hdrMode: hdrMode
        ) else {
            return nil
        }

        let extent = sources.sdr.extent
        guard !extent.isEmpty, !extent.isInfinite else { return nil }

        let targetRect = CGRect(origin: .zero, size: extent.size)
        let sdrNormalized = normalizeOrigin(sources.sdr)
        let rawMeta = extractMetadataProperties(from: data, fallbackCIImage: sources.sdr)
        var sanitizedMeta = sanitizeOrientationMetadata(rawMeta)
        if var exif = sanitizedMeta[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            exif[kCGImagePropertyExifPixelXDimension as String] = Int(targetRect.width.rounded())
            exif[kCGImagePropertyExifPixelYDimension as String] = Int(targetRect.height.rounded())
            sanitizedMeta[kCGImagePropertyExifDictionary as String] = exif
        }

        if preserveHDRGainMap,
           sources.hasOpticalHDR,
           let hdrRaw = sources.hdr {
            let hdrNormalized = normalizeOrigin(hdrRaw)
            let peak = HDRPipelineHelper.measureLinearPeak(
                of: hdrNormalized,
                using: ciContext,
                workingColorSpace: workingColorSpace
            )
            if peak > 1.03,
               let encoded = encodeAdaptiveHDRImage(
                   sdr: sdrNormalized,
                   hdr: hdrNormalized,
                   achievedHeadroom: peak,
                   legacyGainMap: sources.legacyGainMap,
                   extent: targetRect,
                   metadata: sanitizedMeta,
                   quality: quality,
                   preferHEIC: false
               ),
               encoded.fileExtension == "jpg" {
                return encoded.data
            }
        }

        guard let sdrEncoded = encodeOpaqueImage(
            sdrNormalized,
            extent: targetRect,
            metadata: sanitizedMeta,
            quality: quality,
            preferHEIC: false
        ),
        sdrEncoded.fileExtension == "jpg" else {
            return nil
        }
        return sdrEncoded.data
    }

    /// 从磁盘图像文件读取并导出为标准 Display P3 JPEG（保留 EXIF/GPS 与可选 HDR Gain Map）
    public func exportImageFileAsJPEG(
        from url: URL,
        quality: Float = 0.92,
        preserveHDRGainMap: Bool = true
    ) -> Data? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return exportImageDataAsJPEG(from: data, quality: quality, preserveHDRGainMap: preserveHDRGainMap)
    }
}
