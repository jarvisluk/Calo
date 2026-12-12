import Foundation
import CoreGraphics
import ImageIO

/// 照片 GPS 地理与方位元数据（平台无关纯值类型，直接生成标准 EXIF `{GPS}` 字典）
public struct PhotoLocationMetadata: Equatable, Codable, Sendable {
    public let latitude: Double
    public let longitude: Double
    public let altitude: Double?
    public let horizontalAccuracy: Double?
    public let speedMetersPerSecond: Double?
    public let headingDegrees: Double?
    public let headingIsTrueNorth: Bool
    public let timestamp: Date

    public init(
        latitude: Double,
        longitude: Double,
        altitude: Double? = nil,
        horizontalAccuracy: Double? = nil,
        speedMetersPerSecond: Double? = nil,
        headingDegrees: Double? = nil,
        headingIsTrueNorth: Bool = true,
        timestamp: Date = Date()
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.horizontalAccuracy = horizontalAccuracy
        self.speedMetersPerSecond = speedMetersPerSecond
        self.headingDegrees = headingDegrees
        self.headingIsTrueNorth = headingIsTrueNorth
        self.timestamp = timestamp
    }

    public var isValidCoordinate: Bool {
        latitude.isFinite && longitude.isFinite
            && abs(latitude) <= 90.0
            && abs(longitude) <= 180.0
    }

    /// 构造标准 ImageIO `{GPS}` 字典（WGS-84，严格遵循 EXIF 2.32 与 Apple Photos 索引规范）
    public func makeGPSDictionary() -> [String: Any] {
        guard isValidCoordinate else { return [:] }

        var gps: [String: Any] = [
            kCGImagePropertyGPSLatitude as String: abs(latitude),
            kCGImagePropertyGPSLatitudeRef as String: latitude >= 0 ? "N" : "S",
            kCGImagePropertyGPSLongitude as String: abs(longitude),
            kCGImagePropertyGPSLongitudeRef as String: longitude >= 0 ? "E" : "W",
            kCGImagePropertyGPSMapDatum as String: "WGS-84"
        ]

        if let altitude, altitude.isFinite {
            gps[kCGImagePropertyGPSAltitude as String] = abs(altitude)
            gps[kCGImagePropertyGPSAltitudeRef as String] = altitude >= 0 ? 0 : 1
        }

        if let accuracy = horizontalAccuracy, accuracy.isFinite, accuracy >= 0 {
            gps[kCGImagePropertyGPSHPositioningError as String] = accuracy
        }

        if let speed = speedMetersPerSecond, speed.isFinite, speed >= 0 {
            gps[kCGImagePropertyGPSSpeed as String] = speed * 3.6
            gps[kCGImagePropertyGPSSpeedRef as String] = "K"
        }

        if let heading = headingDegrees, heading.isFinite, heading >= 0 {
            let normalized = heading.truncatingRemainder(dividingBy: 360.0)
            gps[kCGImagePropertyGPSImgDirection as String] = normalized < 0 ? normalized + 360.0 : normalized
            gps[kCGImagePropertyGPSImgDirectionRef as String] = headingIsTrueNorth ? "T" : "M"
        }

        let utcCalendar = Calendar(identifier: .gregorian)
        let utcZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let dateFormatter = DateFormatter()
        dateFormatter.calendar = utcCalendar
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = utcZone
        dateFormatter.dateFormat = "yyyy:MM:dd"
        gps[kCGImagePropertyGPSDateStamp as String] = dateFormatter.string(from: timestamp)

        let timeFormatter = DateFormatter()
        timeFormatter.calendar = utcCalendar
        timeFormatter.locale = Locale(identifier: "en_US_POSIX")
        timeFormatter.timeZone = utcZone
        timeFormatter.dateFormat = "HH:mm:ss"
        gps[kCGImagePropertyGPSTimeStamp as String] = timeFormatter.string(from: timestamp)

        return gps
    }
}

/// 单次拍照/重冲的完整摄影元数据上下文（统一写入 EXIF / TIFF / GPS / IPTC，保留传感器原生参数并补充位置与胶片配方）
public struct PhotoCaptureMetadata: Equatable, Sendable {
    public var capturedAt: Date
    public var timeZoneIdentifier: String
    public var location: PhotoLocationMetadata?
    public var softwareName: String
    public var softwareVersion: String
    public var deviceMake: String?
    public var deviceModel: String?
    public var presetName: String
    public var recipe: FilmRecipe
    public var captureFormat: CaptureFormatMode
    public var rawDevelopMode: RAWDevelopMode?
    public var qualityMode: PhotoQualityMode
    public var requestedZoomFactor: CGFloat
    public var softwareCropFactor: CGFloat
    public var zoomStrategyDescription: String?
    public var isAutoWhiteBalance: Bool
    public var whiteBalanceTemperature: Float?
    public var whiteBalanceTint: Float?
    public var exposureBias: Float?
    public var oisStatus: String?
    public var colorSpaceName: String
    public var hdrMode: PhotoHDRMode
    public var hdrHeadroom: Float?
    public var extraKeywords: [String]

    public init(
        capturedAt: Date = Date(),
        timeZone: TimeZone = .current,
        location: PhotoLocationMetadata? = nil,
        softwareName: String = "GR Film Cam",
        softwareVersion: String = "0.1.0",
        deviceMake: String? = "Apple",
        deviceModel: String? = nil,
        presetName: String,
        recipe: FilmRecipe,
        captureFormat: CaptureFormatMode = .heif,
        rawDevelopMode: RAWDevelopMode? = nil,
        qualityMode: PhotoQualityMode = .balanced,
        requestedZoomFactor: CGFloat = 1.0,
        softwareCropFactor: CGFloat = 1.0,
        zoomStrategyDescription: String? = nil,
        isAutoWhiteBalance: Bool = true,
        whiteBalanceTemperature: Float? = nil,
        whiteBalanceTint: Float? = nil,
        exposureBias: Float? = nil,
        oisStatus: String? = nil,
        colorSpaceName: String = "Display P3",
        hdrMode: PhotoHDRMode = .off,
        hdrHeadroom: Float? = nil,
        extraKeywords: [String] = []
    ) {
        self.capturedAt = capturedAt
        self.timeZoneIdentifier = timeZone.identifier
        self.location = location
        self.softwareName = softwareName
        self.softwareVersion = softwareVersion
        self.deviceMake = deviceMake
        self.deviceModel = deviceModel
        self.presetName = presetName
        self.recipe = recipe
        self.captureFormat = captureFormat
        self.rawDevelopMode = rawDevelopMode
        self.qualityMode = qualityMode
        self.requestedZoomFactor = requestedZoomFactor
        self.softwareCropFactor = softwareCropFactor
        self.zoomStrategyDescription = zoomStrategyDescription
        self.isAutoWhiteBalance = isAutoWhiteBalance
        self.whiteBalanceTemperature = whiteBalanceTemperature
        self.whiteBalanceTint = whiteBalanceTint
        self.exposureBias = exposureBias
        self.oisStatus = oisStatus
        self.colorSpaceName = colorSpaceName
        self.hdrMode = hdrMode
        self.hdrHeadroom = hdrHeadroom
        self.extraKeywords = extraKeywords
    }

    /// 生成易读的胶片与拍摄说明（写入 TIFF ImageDescription 与 IPTC CaptionAbstract，iOS 系统相册信息页直接可见）
    public func makeCaptionSummary() -> String {
        var parts: [String] = []
        parts.append(presetName)
        if let strategy = zoomStrategyDescription, !strategy.isEmpty {
            parts.append(strategy)
        } else if requestedZoomFactor > 1.02 {
            parts.append(ZoomSuperSamplingPlan.formatZoomLabel(requestedZoomFactor))
        }
        parts.append(captureFormat.shortBadge)
        if hdrMode.isEnabled {
            parts.append("HDR")
        }
        parts.append(colorSpaceName)
        return parts.joined(separator: " · ")
    }

    /// 生成详细结构化拍摄注释（写入 EXIF UserComment，供 Lightroom / ExifTool / 照片详情检索）
    public func makeUserComment() -> String {
        var segments: [String] = [
            "\(softwareName) \(softwareVersion)",
            "Preset: \(presetName)",
            "Engine: \(recipe.pipeline.asciiIdentifier)",
            "Format: \(captureFormat.shortBadge) (\(qualityMode.shortBadge))"
        ]
        if captureFormat != .heif, let rawMode = rawDevelopMode {
            segments.append("RAW: \(rawMode.asciiIdentifier)")
        }

        let asciiZoom = ZoomSuperSamplingPlan.formatZoomLabel(requestedZoomFactor)
            .replacingOccurrences(of: "×", with: "x")
        if let strategy = zoomStrategyDescription, !strategy.isEmpty {
            let asciiStrategy = Self.asciiSafeCommentFragment(strategy)
            if !asciiStrategy.isEmpty {
                segments.append("Zoom: \(asciiZoom) [\(asciiStrategy)]")
            } else {
                segments.append("Zoom: \(asciiZoom)")
            }
        } else {
            segments.append("Zoom: \(asciiZoom)")
        }

        if isAutoWhiteBalance {
            if let temp = whiteBalanceTemperature {
                segments.append(String(format: "WB: Auto (%.0fK)", temp))
            } else {
                segments.append("WB: Auto")
            }
        } else if let temp = whiteBalanceTemperature {
            let tint = whiteBalanceTint ?? 0
            segments.append(String(format: "WB: Manual %.0fK %+.0f", temp, tint))
        } else {
            segments.append("WB: Manual")
        }

        if let ev = exposureBias, abs(ev) >= 0.05 {
            segments.append(String(format: "EV: %+.1f", ev))
        }

        if let ois = oisStatus, !ois.isEmpty {
            let asciiOIS = Self.asciiSafeOISLabel(ois)
            if !asciiOIS.isEmpty {
                segments.append("OIS: \(asciiOIS)")
            }
        }

        if hdrMode.isEnabled {
            let modeLabel = hdrMode == .vivid ? "Vivid" : "Standard"
            if let headroom = hdrHeadroom, headroom > 1.03 {
                segments.append(String(format: "HDR: %@ (%.1fx)", modeLabel, headroom))
            } else {
                segments.append("HDR: \(modeLabel)")
            }
        }

        if recipe != .neutral {
            var recipeParts: [String] = []
            if abs(recipe.contrast) > 0.01 {
                recipeParts.append(String(format: "Contrast %+.2f", recipe.contrast))
            }
            if abs(recipe.baseSaturation - 1.0) > 0.01 {
                recipeParts.append(String(format: "Sat %.2f", recipe.baseSaturation))
            }
            if abs(recipe.highlightRollOff) > 0.01 {
                recipeParts.append(String(format: "HiRoll %.2f", recipe.highlightRollOff))
            }
            if abs(recipe.shadowToe) > 0.01 {
                recipeParts.append(String(format: "Shadow %+.2f", recipe.shadowToe))
            }
            if abs(recipe.whitePoint) > 0.005 {
                recipeParts.append(String(format: "WP %+.2f", recipe.whitePoint))
            }
            if abs(recipe.blackFloorLift) > 0.005 {
                recipeParts.append(String(format: "BP %+.2f", recipe.blackFloorLift))
            }
            if recipe.grainIntensity > 0.005 {
                recipeParts.append(String(format: "Grain %.2f", recipe.grainIntensity))
            }
            if recipe.vignetteAmount > 0.005 {
                recipeParts.append(String(format: "Vignette %.2f", recipe.vignetteAmount))
            }
            if !recipeParts.isEmpty {
                segments.append("Recipe: " + recipeParts.joined(separator: ", "))
            }
        }

        return segments.joined(separator: " | ")
    }

    public func makeKeywords() -> [String] {
        var list: [String] = [softwareName, presetName, captureFormat.shortBadge]
        if hdrMode.isEnabled {
            list.append("HDR")
        }
        if requestedZoomFactor > 1.02 {
            list.append(ZoomSuperSamplingPlan.formatZoomLabel(requestedZoomFactor))
        }
        list.append(contentsOf: extraKeywords)
        var seen = Set<String>()
        return list.filter { keyword in
            let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            return seen.insert(trimmed).inserted
        }
    }

    /// 将当前拍摄上下文（GPS / 时间时区 / 像素尺寸 / 焦距 / 白平衡 / 软件 / 胶片配方 / IPTC）无损合并进图像元数据字典
    public func merge(
        into baseMetadata: [String: Any],
        outputPixelSize: CGSize
    ) -> [String: Any] {
        var result = baseMetadata
        let tz = TimeZone(identifier: timeZoneIdentifier) ?? .current
        let exifDateStr = Self.formatExifDateTime(capturedAt, timeZone: tz)
        let subsecStr = Self.formatSubsecond(capturedAt, timeZone: tz)
        let offsetStr = Self.formatExifOffsetTime(capturedAt, timeZone: tz)
        let caption = makeCaptionSummary()
        let comment = makeUserComment()
        let softwareFull = softwareVersion.isEmpty ? softwareName : "\(softwareName) \(softwareVersion)"

        // 1. TIFF 字典（保留传感器原厂 Make/Model，写入软件版本、说明与正确方向）
        var tiff = (result[kCGImagePropertyTIFFDictionary as String] as? [String: Any]) ?? [:]
        if tiff[kCGImagePropertyTIFFMake as String] == nil, let make = deviceMake, !make.isEmpty {
            tiff[kCGImagePropertyTIFFMake as String] = make
        }
        if tiff[kCGImagePropertyTIFFModel as String] == nil, let model = deviceModel, !model.isEmpty {
            tiff[kCGImagePropertyTIFFModel as String] = model
        }
        tiff[kCGImagePropertyTIFFSoftware as String] = softwareFull
        tiff[kCGImagePropertyTIFFImageDescription as String] = caption
        tiff[kCGImagePropertyTIFFDateTime as String] = exifDateStr
        tiff[kCGImagePropertyTIFFOrientation as String] = 1
        result[kCGImagePropertyTIFFDictionary as String] = tiff

        // 2. EXIF 字典（完整保留真实曝光/光圈/ISO/镜头参数，更新尺寸/裁切焦距/时区/白平衡/UserComment）
        var exif = (result[kCGImagePropertyExifDictionary as String] as? [String: Any]) ?? [:]
        let outW = Int(outputPixelSize.width.rounded())
        let outH = Int(outputPixelSize.height.rounded())
        if outW > 0 && outH > 0 {
            exif[kCGImagePropertyExifPixelXDimension as String] = outW
            exif[kCGImagePropertyExifPixelYDimension as String] = outH
        }
        if exif[kCGImagePropertyExifDateTimeOriginal as String] == nil {
            exif[kCGImagePropertyExifDateTimeOriginal as String] = exifDateStr
        }
        if exif[kCGImagePropertyExifDateTimeDigitized as String] == nil {
            exif[kCGImagePropertyExifDateTimeDigitized as String] = exifDateStr
        }
        if exif[kCGImagePropertyExifSubsecTimeOriginal as String] == nil {
            exif[kCGImagePropertyExifSubsecTimeOriginal as String] = subsecStr
        }
        if exif[kCGImagePropertyExifSubsecTimeDigitized as String] == nil {
            exif[kCGImagePropertyExifSubsecTimeDigitized as String] = subsecStr
        }
        if exif[kCGImagePropertyExifOffsetTimeOriginal as String] == nil {
            exif[kCGImagePropertyExifOffsetTimeOriginal as String] = offsetStr
        }
        if exif[kCGImagePropertyExifOffsetTimeDigitized as String] == nil {
            exif[kCGImagePropertyExifOffsetTimeDigitized as String] = offsetStr
        }
        exif[kCGImagePropertyExifOffsetTime as String] = offsetStr

        if softwareCropFactor > 1.001 {
            if let focal35 = exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? NSNumber {
                let scaled = Int((focal35.doubleValue * Double(softwareCropFactor)).rounded())
                if scaled > 0 {
                    exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] = scaled
                }
            }
            exif[kCGImagePropertyExifDigitalZoomRatio as String] = Double(softwareCropFactor)
        }

        exif[kCGImagePropertyExifWhiteBalance as String] = isAutoWhiteBalance ? 0 : 1
        if exif[kCGImagePropertyExifExposureBiasValue as String] == nil, let ev = exposureBias {
            exif[kCGImagePropertyExifExposureBiasValue as String] = Double(ev)
        }
        exif[kCGImagePropertyExifUserComment as String] = comment
        result[kCGImagePropertyExifDictionary as String] = exif

        // 3. GPS 字典（若传入有效实时定位则写入完整 WGS-84 坐标/海拔/精度/方位角；未传入时保留原图已有 GPS）
        if let loc = location, loc.isValidCoordinate {
            let gpsDict = loc.makeGPSDictionary()
            if !gpsDict.isEmpty {
                result[kCGImagePropertyGPSDictionary as String] = gpsDict
            }
        }

        // 4. IPTC 字典（写入说明 CaptionAbstract、关键词与软件标识，供 Apple Photos 与 Lightroom 直接展示/检索）
        var iptc = (result[kCGImagePropertyIPTCDictionary as String] as? [String: Any]) ?? [:]
        iptc[kCGImagePropertyIPTCCaptionAbstract as String] = caption
        iptc[kCGImagePropertyIPTCKeywords as String] = makeKeywords()
        iptc[kCGImagePropertyIPTCOriginatingProgram as String] = softwareName
        if !softwareVersion.isEmpty {
            iptc[kCGImagePropertyIPTCProgramVersion as String] = softwareVersion
        }
        result[kCGImagePropertyIPTCDictionary as String] = iptc

        // 顶层方向归一为 1（像素已旋转正向）
        result[kCGImagePropertyOrientation as String] = 1
        return result
    }

    public static func formatExifDateTime(_ date: Date, timeZone: TimeZone) -> String {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = timeZone
        df.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return df.string(from: date)
    }

    public static func formatSubsecond(_ date: Date, timeZone: TimeZone) -> String {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = timeZone
        df.dateFormat = "SSS"
        return df.string(from: date)
    }

    public static func formatExifOffsetTime(_ date: Date, timeZone: TimeZone) -> String {
        let totalSeconds = timeZone.secondsFromGMT(for: date)
        let sign = totalSeconds >= 0 ? "+" : "-"
        let absSeconds = abs(totalSeconds)
        let hours = absSeconds / 3600
        let minutes = (absSeconds % 3600) / 60
        return String(format: "%@%02d:%02d", sign, hours, minutes)
    }

    /// Apple ImageIO 将 EXIF UserComment 按 ASCII 编码写入，非 ASCII 字符会被替换为 `?`；
    /// 因此将常见中文策略描述规范为纯 ASCII，同时完整中文说明保存在支持 UTF-8 的 IPTC/TIFF Caption 中。
    private static func asciiSafeCommentFragment(_ text: String) -> String {
        let normalized = text
            .replacingOccurrences(of: "×", with: "x")
            .replacingOccurrences(of: "→", with: "->")
        if normalized.unicodeScalars.allSatisfy(\.isASCII) {
            return normalized
        }
        if normalized.contains("真超采样") || normalized.contains("48MP->12MP") { return "48MP->12MP SuperSample" }
        if normalized.contains("高像素裁切") || normalized.contains("22MP") { return "48MP HighRes Crop" }
        if normalized.contains("无损裁切") || normalized.contains("無損裁切") { return "48MP Center Crop 12MP" }
        if normalized.contains("原生") || normalized.contains("ネイティブ") { return "Native 12MP" }
        if normalized.contains("MetalFX") { return "MetalFX Spatial Upscale" }
        if normalized.contains("超分") || normalized.contains("超解像") { return "Lanczos Upscale" }
        if normalized.contains("裁切") || normalized.contains("クロップ") { return "Sensor Crop" }
        if normalized.contains("标准") || normalized.contains("標準") || normalized.contains("標準ズーム") { return "Standard Zoom" }
        return ""
    }

    private static func asciiSafeOISLabel(_ text: String) -> String {
        if text.unicodeScalars.allSatisfy(\.isASCII) {
            return text
        }
        if text.contains("已生效") || text.contains("开启") || text.contains("開啟") || text.contains("工作") || text.contains("有効") || text.contains("オン") {
            return "Active"
        }
        if text.contains("关闭") || text.contains("關閉") || text.contains("オフ") { return "Off" }
        if text.contains("托管") || text.contains("自动") || text.contains("自動") { return "Auto" }
        return "Hardware"
    }
}
