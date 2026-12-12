import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// 单张照片的完整解析元数据快照（零像素解码、仅读图像头 EXIF / TIFF / GPS / IPTC 与磁盘体积）
public struct PhotoDetailedInfo: Equatable, Sendable {
    // MARK: - 文件与像素属性
    public var fileName: String
    public var formatBadge: String
    public var fileSizeBytes: Int64?
    public var masterFileSizeBytes: Int64?
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    public var colorProfileName: String?
    public var colorModel: String?
    public var bitDepth: Int?

    // MARK: - 拍摄时间
    public var dateTimeOriginal: Date?
    public var timeZoneOffset: String?

    // MARK: - 机身与镜头
    public var deviceMake: String?
    public var deviceModel: String?
    public var lensMake: String?
    public var lensModel: String?
    public var software: String?

    // MARK: - 曝光与光学参数
    public var iso: Int?
    public var aperture: Double?
    public var shutterSpeedSeconds: Double?
    public var focalLengthMM: Double?
    public var focalLength35mm: Int?
    public var exposureBiasEV: Double?
    public var whiteBalanceMode: String?
    public var flashDescription: String?
    public var meteringModeDescription: String?
    public var digitalZoomRatio: Double?

    // MARK: - GPS 地理信息
    public var latitude: Double?
    public var longitude: Double?
    public var altitudeMeters: Double?
    public var horizontalAccuracyMeters: Double?
    public var headingDegrees: Double?
    public var headingIsTrueNorth: Bool?

    // MARK: - 胶片说明与注释
    public var caption: String?
    public var userComment: String?
    public var keywords: [String]

    // MARK: - 动态范围与 HDR 增益图
    public var hasHDRGainMap: Bool
    public var hdrGainMapFormat: String?
    public var hdrHeadroom: Double?

    public init(
        fileName: String = "",
        formatBadge: String = "HEIC",
        fileSizeBytes: Int64? = nil,
        masterFileSizeBytes: Int64? = nil,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        colorProfileName: String? = nil,
        colorModel: String? = nil,
        bitDepth: Int? = nil,
        dateTimeOriginal: Date? = nil,
        timeZoneOffset: String? = nil,
        deviceMake: String? = nil,
        deviceModel: String? = nil,
        lensMake: String? = nil,
        lensModel: String? = nil,
        software: String? = nil,
        iso: Int? = nil,
        aperture: Double? = nil,
        shutterSpeedSeconds: Double? = nil,
        focalLengthMM: Double? = nil,
        focalLength35mm: Int? = nil,
        exposureBiasEV: Double? = nil,
        whiteBalanceMode: String? = nil,
        flashDescription: String? = nil,
        meteringModeDescription: String? = nil,
        digitalZoomRatio: Double? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        altitudeMeters: Double? = nil,
        horizontalAccuracyMeters: Double? = nil,
        headingDegrees: Double? = nil,
        headingIsTrueNorth: Bool? = nil,
        caption: String? = nil,
        userComment: String? = nil,
        keywords: [String] = [],
        hasHDRGainMap: Bool = false,
        hdrGainMapFormat: String? = nil,
        hdrHeadroom: Double? = nil
    ) {
        self.fileName = fileName
        self.formatBadge = formatBadge
        self.fileSizeBytes = fileSizeBytes
        self.masterFileSizeBytes = masterFileSizeBytes
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.colorProfileName = colorProfileName
        self.colorModel = colorModel
        self.bitDepth = bitDepth
        self.dateTimeOriginal = dateTimeOriginal
        self.timeZoneOffset = timeZoneOffset
        self.deviceMake = deviceMake
        self.deviceModel = deviceModel
        self.lensMake = lensMake
        self.lensModel = lensModel
        self.software = software
        self.iso = iso
        self.aperture = aperture
        self.shutterSpeedSeconds = shutterSpeedSeconds
        self.focalLengthMM = focalLengthMM
        self.focalLength35mm = focalLength35mm
        self.exposureBiasEV = exposureBiasEV
        self.whiteBalanceMode = whiteBalanceMode
        self.flashDescription = flashDescription
        self.meteringModeDescription = meteringModeDescription
        self.digitalZoomRatio = digitalZoomRatio
        self.latitude = latitude
        self.longitude = longitude
        self.altitudeMeters = altitudeMeters
        self.horizontalAccuracyMeters = horizontalAccuracyMeters
        self.headingDegrees = headingDegrees
        self.headingIsTrueNorth = headingIsTrueNorth
        self.caption = caption
        self.userComment = userComment
        self.keywords = keywords
        self.hasHDRGainMap = hasHDRGainMap
        self.hdrGainMapFormat = hdrGainMapFormat
        self.hdrHeadroom = hdrHeadroom
    }

    // MARK: - 易读格式化属性

    public var hasValidLocation: Bool {
        guard let lat = latitude, let lon = longitude else { return false }
        return lat.isFinite && lon.isFinite && abs(lat) <= 90.0 && abs(lon) <= 180.0
    }

    public var isHDR: Bool {
        hasHDRGainMap || (hdrHeadroom ?? 1.0) > 1.03
    }

    public var formattedHDRHeadroom: String? {
        guard let headroom = hdrHeadroom, headroom.isFinite, headroom > 1.03 else { return nil }
        let evStops = log2(headroom)
        return String(format: "+%.1f EV (%.1f×)", evStops, headroom)
    }

    public var formattedDynamicRangeSummary: String {
        if isHDR {
            var parts = ["HDR"]
            if let hr = formattedHDRHeadroom {
                parts.append(hr)
            }
            if let fmt = hdrGainMapFormat, !fmt.isEmpty {
                parts.append(fmt)
            }
            return parts.joined(separator: " · ")
        }
        return CoreL10n.tr("dynamic_range.sdr")
    }

    public var cameraDisplayName: String? {
        let make = deviceMake?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = deviceModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (make, model) {
        case let (m?, mod?) where !m.isEmpty && !mod.isEmpty:
            if mod.lowercased().hasPrefix(m.lowercased()) {
                return mod
            }
            return "\(m) \(mod)"
        case let (_, mod?) where !mod.isEmpty:
            return mod
        case let (m?, _) where !m.isEmpty:
            return m
        default:
            return nil
        }
    }

    public var dimensionsText: String? {
        guard let w = pixelWidth, let h = pixelHeight, w > 0, h > 0 else { return nil }
        return "\(w) × \(h)"
    }

    public var megapixelsText: String? {
        guard let w = pixelWidth, let h = pixelHeight, w > 0, h > 0 else { return nil }
        let mp = Double(w * h) / 1_000_000.0
        if mp >= 10.0 {
            return String(format: "%.1f MP", mp)
        } else if mp >= 0.1 {
            return String(format: "%.2f MP", mp)
        } else {
            return "\(w * h / 1000) KP"
        }
    }

    public var formattedFileSize: String? {
        guard let bytes = fileSizeBytes, bytes >= 0 else { return nil }
        return Self.formatByteCount(bytes)
    }

    public var formattedMasterFileSize: String? {
        guard let bytes = masterFileSizeBytes, bytes >= 0 else { return nil }
        return Self.formatByteCount(bytes)
    }

    public var formattedISO: String? {
        guard let iso, iso > 0 else { return nil }
        return "ISO \(iso)"
    }

    public var formattedAperture: String? {
        guard let aperture, aperture.isFinite, aperture > 0 else { return nil }
        let twoDec = String(format: "%.2f", aperture)
        if twoDec.hasSuffix(".00") {
            return "ƒ/\(Int(aperture.rounded()))"
        } else if twoDec.hasSuffix("0") {
            return "ƒ/\(String(format: "%.1f", aperture))"
        }
        return "ƒ/\(twoDec)"
    }

    public var formattedShutterSpeed: String? {
        guard let sec = shutterSpeedSeconds, sec.isFinite, sec > 0 else { return nil }
        if sec >= 0.995 {
            let rounded = (sec * 10.0).rounded() / 10.0
            if abs(rounded - rounded.rounded()) < 0.05 {
                return "\(Int(rounded.rounded())) s"
            }
            return String(format: "%.1f s", rounded)
        } else if sec >= 0.25 {
            return String(format: "%.2g s", sec)
        } else {
            let denom = max(1, Int((1.0 / sec).rounded()))
            return "1/\(denom) s"
        }
    }

    public var formattedFocalLength35mm: String? {
        guard let f35 = focalLength35mm, f35 > 0 else { return nil }
        return "\(f35) mm"
    }

    public var formattedFocalLengthPhysical: String? {
        guard let fl = focalLengthMM, fl.isFinite, fl > 0 else { return nil }
        let text = String(format: "%.2f", fl)
        if text.hasSuffix(".00") {
            return "\(Int(fl.rounded())) mm"
        } else if text.hasSuffix("0") {
            return "\(String(format: "%.1f", fl)) mm"
        }
        return "\(text) mm"
    }

    public var formattedExposureBias: String? {
        guard let ev = exposureBiasEV, ev.isFinite else { return nil }
        if abs(ev) < 0.05 {
            return "0 EV"
        }
        return String(format: "%+.1f EV", ev)
    }

    public var formattedCoordinates: String? {
        guard hasValidLocation, let lat = latitude, let lon = longitude else { return nil }
        let latRef = lat >= 0 ? "N" : "S"
        let lonRef = lon >= 0 ? "E" : "W"
        return String(format: "%.4f° %@, %.4f° %@", abs(lat), latRef, abs(lon), lonRef)
    }

    public var formattedAltitude: String? {
        guard let alt = altitudeMeters, alt.isFinite else { return nil }
        return String(format: "%.1f m", alt)
    }

    public var formattedAccuracy: String? {
        guard let acc = horizontalAccuracyMeters, acc.isFinite, acc >= 0 else { return nil }
        return String(format: "±%.1f m", acc)
    }

    public var formattedHeading: String? {
        guard let deg = headingDegrees, deg.isFinite else { return nil }
        let norm = ((deg.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let sectorKeys = [
            "compass.n", "compass.ne", "compass.e", "compass.se",
            "compass.s", "compass.sw", "compass.w", "compass.nw"
        ]
        let idx = Int(((norm + 22.5) / 45.0).rounded(.down)) % 8
        let northRef = CoreL10n.tr((headingIsTrueNorth ?? true) ? "compass.true_north" : "compass.mag_north")
        return String(format: "%.0f° %@ (%@)", norm, CoreL10n.tr(sectorKeys[idx]), northRef)
    }

    public var shortColorProfileName: String? {
        guard let name = colorProfileName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return nil
        }
        if name.localizedCaseInsensitiveContains("Display P3") {
            return "Display P3"
        }
        if name.localizedCaseInsensitiveContains("sRGB") {
            return "sRGB"
        }
        return name
    }

    /// 从支持完整 UTF-8 的 IPTC/TIFF Caption 中提取变焦超采策略说明
    public var zoomStrategyFromCaption: String? {
        guard let caption, !caption.isEmpty else { return nil }
        let tokens = [
            "Super", "Native", "Crop", "Standard", "Linear", "MetalFX", "RAW",
            "超", "原生", "裁切", "标准", "標準", "変焦", "變焦",
            "ネイティブ", "クロップ", "ズーム", "リニア"
        ]
        for part in caption.components(separatedBy: " · ") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.contains("×") && (tokens.contains(where: { trimmed.contains($0) }) || trimmed.hasSuffix("×")) {
                return trimmed
            }
        }
        return nil
    }

    /// 从 GR Film Cam 写入的 `EXIF UserComment` 中提取结构化字段（如 WB / Zoom / Format）
    public func userCommentField(named key: String) -> String? {
        guard let comment = userComment, !comment.isEmpty else { return nil }
        let prefix = "\(key):"
        for segment in comment.split(separator: "|") {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix(prefix.lowercased()) {
                let value = trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    private static func formatByteCount(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: bytes)
    }
}

/// 零解码高速图像头元数据读取器（兼容 HEIC / JPEG / PNG / DNG，支持 macOS 与 iOS 跨平台单测）
public enum PhotoFileInspector {
    public static func inspect(
        url: URL,
        masterURL: URL? = nil,
        fallbackDate: Date? = nil
    ) -> PhotoDetailedInfo {
        let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) }
        let masterSize = masterURL.flatMap {
            (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) }
        }
        let fileName = url.lastPathComponent
        let fallbackExt = normalizeFormatBadge(url.pathExtension)

        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return PhotoDetailedInfo(
                fileName: fileName,
                formatBadge: fallbackExt,
                fileSizeBytes: fileSize,
                masterFileSizeBytes: masterSize,
                dateTimeOriginal: fallbackDate
            )
        }

        return inspect(
            source: src,
            fileName: fileName,
            fileSizeBytes: fileSize,
            masterFileSizeBytes: masterSize,
            fallbackFormatBadge: fallbackExt,
            fallbackDate: fallbackDate
        )
    }

    public static func inspect(
        data: Data,
        fileName: String = "",
        fallbackDate: Date? = nil
    ) -> PhotoDetailedInfo {
        let fallbackExt = normalizeFormatBadge((fileName as NSString).pathExtension)
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return PhotoDetailedInfo(
                fileName: fileName,
                formatBadge: fallbackExt,
                fileSizeBytes: Int64(data.count),
                dateTimeOriginal: fallbackDate
            )
        }

        return inspect(
            source: src,
            fileName: fileName,
            fileSizeBytes: Int64(data.count),
            masterFileSizeBytes: nil,
            fallbackFormatBadge: fallbackExt,
            fallbackDate: fallbackDate
        )
    }

    private static func inspect(
        source: CGImageSource,
        fileName: String,
        fileSizeBytes: Int64?,
        masterFileSizeBytes: Int64?,
        fallbackFormatBadge: String,
        fallbackDate: Date?
    ) -> PhotoDetailedInfo {
        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        let tiff = (props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]) ?? [:]
        let exif = (props[kCGImagePropertyExifDictionary as String] as? [String: Any]) ?? [:]
        let gps = (props[kCGImagePropertyGPSDictionary as String] as? [String: Any]) ?? [:]
        let iptc = (props[kCGImagePropertyIPTCDictionary as String] as? [String: Any]) ?? [:]

        // 1. 格式徽章（优先依据 ImageIO 容器 UTI）
        let formatBadge: String = {
            if let utiStr = CGImageSourceGetType(source) as String?,
               let utType = UTType(utiStr) {
                if utType.conforms(to: .heic) || utType.conforms(to: .heif) {
                    return "HEIC"
                }
                if utType.conforms(to: .jpeg) {
                    return "JPEG"
                }
                if utType.conforms(to: .png) {
                    return "PNG"
                }
                if utType.conforms(to: .rawImage) {
                    return "RAW"
                }
                if let ext = utType.preferredFilenameExtension, !ext.isEmpty {
                    return normalizeFormatBadge(ext)
                }
            }
            return fallbackFormatBadge
        }()

        // 2. 像素尺寸（自动修正 EXIF Orientation 5~8 的宽高交换）
        var width = intValue(props[kCGImagePropertyPixelWidth as String])
            ?? intValue(exif[kCGImagePropertyExifPixelXDimension as String])
        var height = intValue(props[kCGImagePropertyPixelHeight as String])
            ?? intValue(exif[kCGImagePropertyExifPixelYDimension as String])
        let orientation = intValue(props[kCGImagePropertyOrientation as String])
            ?? intValue(tiff[kCGImagePropertyTIFFOrientation as String])
            ?? 1
        if (5...8).contains(orientation), let w = width, let h = height {
            width = h
            height = w
        }

        // 3. 色彩配置文件与位深
        let colorProfile = stringValue(props[kCGImagePropertyProfileName as String])
        let colorModel = stringValue(props[kCGImagePropertyColorModel as String])
        let bitDepth = intValue(props[kCGImagePropertyDepth as String])

        // 4. 拍摄时间与时区
        let offsetStr = stringValue(exif[kCGImagePropertyExifOffsetTimeOriginal as String])
            ?? stringValue(exif[kCGImagePropertyExifOffsetTimeDigitized as String])
            ?? stringValue(exif[kCGImagePropertyExifOffsetTime as String])
        let exifDateStr = stringValue(exif[kCGImagePropertyExifDateTimeOriginal as String])
            ?? stringValue(exif[kCGImagePropertyExifDateTimeDigitized as String])
            ?? stringValue(tiff[kCGImagePropertyTIFFDateTime as String])
        let parsedDate = exifDateStr.flatMap { parseExifDate($0, offsetString: offsetStr) } ?? fallbackDate

        // 5. 相机、镜头与软件
        let deviceMake = stringValue(tiff[kCGImagePropertyTIFFMake as String])
        let deviceModel = stringValue(tiff[kCGImagePropertyTIFFModel as String])
        let lensMake = stringValue(exif[kCGImagePropertyExifLensMake as String])
        let lensModel = stringValue(exif[kCGImagePropertyExifLensModel as String])
        let software = stringValue(tiff[kCGImagePropertyTIFFSoftware as String])

        // 6. 曝光与光学参数
        let iso: Int? = {
            if let arr = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Any],
               let first = arr.first {
                return intValue(first)
            }
            return intValue(exif[kCGImagePropertyExifISOSpeedRatings as String])
        }()
        let aperture = doubleValue(exif[kCGImagePropertyExifFNumber as String])
        let shutter = doubleValue(exif[kCGImagePropertyExifExposureTime as String])
        let focalMM = doubleValue(exif[kCGImagePropertyExifFocalLength as String])
        let focal35 = intValue(exif[kCGImagePropertyExifFocalLenIn35mmFilm as String])
        let exposureBias = doubleValue(exif[kCGImagePropertyExifExposureBiasValue as String])
        let digitalZoom = doubleValue(exif[kCGImagePropertyExifDigitalZoomRatio as String])

        let wbMode: String? = {
            guard let rawWB = intValue(exif[kCGImagePropertyExifWhiteBalance as String]) else { return nil }
            return CoreL10n.tr(rawWB == 0 ? "exif.wb_auto" : "exif.wb_manual")
        }()

        let flashDesc: String? = {
            guard let rawFlash = intValue(exif[kCGImagePropertyExifFlash as String]) else { return nil }
            return CoreL10n.tr((rawFlash & 0x1) != 0 ? "exif.flash_fired" : "exif.flash_off")
        }()

        let meteringDesc: String? = {
            guard let mode = intValue(exif[kCGImagePropertyExifMeteringMode as String]) else { return nil }
            switch mode {
            case 1: return CoreL10n.tr("exif.metering_average")
            case 2: return CoreL10n.tr("exif.metering_center")
            case 3: return CoreL10n.tr("exif.metering_spot")
            case 4: return CoreL10n.tr("exif.metering_multispot")
            case 5: return CoreL10n.tr("exif.metering_pattern")
            case 6: return CoreL10n.tr("exif.metering_partial")
            default: return nil
            }
        }()

        // 7. GPS 坐标、海拔、朝向与精度
        let latitude: Double? = {
            guard let absLat = doubleValue(gps[kCGImagePropertyGPSLatitude as String]) else { return nil }
            let ref = stringValue(gps[kCGImagePropertyGPSLatitudeRef as String])?.uppercased()
            return ref == "S" ? -abs(absLat) : abs(absLat)
        }()
        let longitude: Double? = {
            guard let absLon = doubleValue(gps[kCGImagePropertyGPSLongitude as String]) else { return nil }
            let ref = stringValue(gps[kCGImagePropertyGPSLongitudeRef as String])?.uppercased()
            return ref == "W" ? -abs(absLon) : abs(absLon)
        }()
        let altitude: Double? = {
            guard let absAlt = doubleValue(gps[kCGImagePropertyGPSAltitude as String]) else { return nil }
            let ref = intValue(gps[kCGImagePropertyGPSAltitudeRef as String]) ?? 0
            return ref == 1 ? -abs(absAlt) : abs(absAlt)
        }()
        let accuracy = doubleValue(gps[kCGImagePropertyGPSHPositioningError as String])
        let heading = doubleValue(gps[kCGImagePropertyGPSImgDirection as String])
        let headingIsTrueNorth: Bool? = {
            guard heading != nil else { return nil }
            let ref = stringValue(gps[kCGImagePropertyGPSImgDirectionRef as String])?.uppercased()
            return ref != "M"
        }()

        // 8. 说明、注释与关键词
        let caption = stringValue(iptc[kCGImagePropertyIPTCCaptionAbstract as String])
            ?? stringValue(tiff[kCGImagePropertyTIFFImageDescription as String])
        let userComment = stringValue(exif[kCGImagePropertyExifUserComment as String])
        let keywords: [String] = {
            if let list = iptc[kCGImagePropertyIPTCKeywords as String] as? [String] {
                return list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            }
            if let single = stringValue(iptc[kCGImagePropertyIPTCKeywords as String]) {
                return [single]
            }
            return []
        }()

        // 9. HDR 增益图与动态范围余量检测（零全图像素解码）
        let (hasHDRGainMap, hdrGainMapFormat, hdrHeadroom) = inspectHDRInfo(
            source: source,
            props: props,
            colorProfile: colorProfile
        )

        return PhotoDetailedInfo(
            fileName: fileName,
            formatBadge: formatBadge,
            fileSizeBytes: fileSizeBytes,
            masterFileSizeBytes: masterFileSizeBytes,
            pixelWidth: width,
            pixelHeight: height,
            colorProfileName: colorProfile,
            colorModel: colorModel,
            bitDepth: bitDepth,
            dateTimeOriginal: parsedDate,
            timeZoneOffset: offsetStr,
            deviceMake: deviceMake,
            deviceModel: deviceModel,
            lensMake: lensMake,
            lensModel: lensModel,
            software: software,
            iso: iso,
            aperture: aperture,
            shutterSpeedSeconds: shutter,
            focalLengthMM: focalMM,
            focalLength35mm: focal35,
            exposureBiasEV: exposureBias,
            whiteBalanceMode: wbMode,
            flashDescription: flashDesc,
            meteringModeDescription: meteringDesc,
            digitalZoomRatio: digitalZoom,
            latitude: latitude,
            longitude: longitude,
            altitudeMeters: altitude,
            horizontalAccuracyMeters: accuracy,
            headingDegrees: heading,
            headingIsTrueNorth: headingIsTrueNorth,
            caption: caption,
            userComment: userComment,
            keywords: keywords,
            hasHDRGainMap: hasHDRGainMap,
            hdrGainMapFormat: hdrGainMapFormat,
            hdrHeadroom: hdrHeadroom
        )
    }

    // MARK: - 内部解析工具

    private static func inspectHDRInfo(
        source: CGImageSource,
        props: [String: Any],
        colorProfile: String?
    ) -> (hasGainMap: Bool, format: String?, headroom: Double?) {
        var isoGainInfo: [String: Any]?
        if #available(iOS 18.0, macOS 15.0, *) {
            isoGainInfo = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeISOGainMap) as? [String: Any]
        }
        let appleGainInfo = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) as? [String: Any]

        var hasGainMap = false
        var format: String?
        var headroom: Double?

        if let isoGainInfo {
            hasGainMap = true
            format = "ISO 21496-1"
            headroom = extractISOGainMapHeadroom(from: isoGainInfo)
        } else if appleGainInfo != nil {
            hasGainMap = true
            format = "Apple Gain Map"
        }

        if hasGainMap, (headroom ?? 1.0) <= 1.03, #available(iOS 18.0, macOS 15.0, *) {
            let ci = CIImage(cgImageSource: source, index: 0, options: [.expandToHDR: true])
            let ch = Double(ci.contentHeadroom)
            if ch.isFinite && ch > 1.03 {
                headroom = ch
            }
        }

        if !hasGainMap, let profile = colorProfile {
            if profile.localizedCaseInsensitiveContains("PQ")
                || profile.localizedCaseInsensitiveContains("HLG")
                || profile.localizedCaseInsensitiveContains("2100") {
                format = "10-bit PQ/HLG"
                headroom = 2.0
            }
        }

        if hasGainMap, headroom == nil {
            if let makerApple = props[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any],
               let appleHeadroom = doubleValue(makerApple["33"]), appleHeadroom > 0 {
                // MakerApple[33] 通常在 [0, 8] 范围内表示对数或线性增益参考
                headroom = appleHeadroom > 1.05 ? appleHeadroom : pow(2.0, appleHeadroom)
            }
        }

        return (hasGainMap, format, headroom)
    }

    private static func extractISOGainMapHeadroom(from auxInfo: [String: Any]) -> Double? {
        guard let rawMeta = auxInfo[kCGImageAuxiliaryDataInfoMetadata as String] else { return nil }
        let meta = rawMeta as! CGImageMetadata
        guard let tags = CGImageMetadataCopyTags(meta) as? [CGImageMetadataTag] else { return nil }
        for tag in tags {
            let name = CGImageMetadataTagCopyName(tag) as String?
            if name == "AlternateHeadroom",
               let val = CGImageMetadataTagCopyValue(tag),
               let stops = doubleValue(val), stops > 0.02 {
                return pow(2.0, stops)
            }
        }
        return nil
    }

    private static func normalizeFormatBadge(_ ext: String) -> String {
        let upper = ext.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch upper {
        case "", "HEIF": return "HEIC"
        case "JPG": return "JPEG"
        default: return upper
        }
    }

    private static func stringValue(_ raw: Any?) -> String? {
        guard let str = raw as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        if let num = raw as? NSNumber {
            let v = num.doubleValue
            return v.isFinite ? v : nil
        }
        if let str = raw as? String, let v = Double(str), v.isFinite {
            return v
        }
        return nil
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let num = raw as? NSNumber {
            return num.intValue
        }
        if let str = raw as? String {
            return Int(str)
        }
        return nil
    }

    private static func parseExifDate(_ dateString: String, offsetString: String?) -> Date? {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy:MM:dd HH:mm:ss"

        if let offsetString, let tz = parseOffsetTimeZone(offsetString) {
            df.timeZone = tz
        } else {
            df.timeZone = .current
        }
        return df.date(from: dateString)
    }

    private static func parseOffsetTimeZone(_ offset: String) -> TimeZone? {
        let trimmed = offset.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 6 else { return nil }
        let signChar = trimmed.first
        guard signChar == "+" || signChar == "-" else { return nil }
        let parts = trimmed.dropFirst().split(separator: ":")
        guard parts.count == 2,
              let hours = Int(parts[0]),
              let minutes = Int(parts[1]),
              hours >= 0, hours <= 14, minutes >= 0, minutes < 60 else {
            return nil
        }
        let total = (hours * 3600 + minutes * 60) * (signChar == "-" ? -1 : 1)
        return TimeZone(secondsFromGMT: total)
    }
}
