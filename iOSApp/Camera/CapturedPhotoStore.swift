#if os(iOS)
import Foundation
import UIKit
import ImageIO
import Observation
import GRFilmCore

/// 单张已拍照片记录：采用“固化直出成片 + 旁路数字底片（Master Negative）”双存机制
public struct CapturedPhotoItem: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let capturedAt: Date
    public var presetNameAtCapture: String
    public var recipeAtCapture: FilmRecipe
    public let oisStatusAtCapture: String
    public let bakedFilename: String
    public let masterFilename: String
    public var revision: Int
    public var lastEditedAt: Date?
    public var hdrModeAtCapture: PhotoHDRMode

    public init(
        id: UUID = UUID(),
        capturedAt: Date = Date(),
        presetNameAtCapture: String,
        recipeAtCapture: FilmRecipe,
        oisStatusAtCapture: String,
        bakedFilename: String,
        masterFilename: String,
        revision: Int = 0,
        lastEditedAt: Date? = nil,
        hdrModeAtCapture: PhotoHDRMode = .off
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.presetNameAtCapture = presetNameAtCapture
        self.recipeAtCapture = recipeAtCapture
        self.oisStatusAtCapture = oisStatusAtCapture
        self.bakedFilename = bakedFilename
        self.masterFilename = masterFilename
        self.revision = revision
        self.lastEditedAt = lastEditedAt
        self.hdrModeAtCapture = hdrModeAtCapture
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        capturedAt = try c.decode(Date.self, forKey: .capturedAt)
        presetNameAtCapture = try c.decode(String.self, forKey: .presetNameAtCapture)
        recipeAtCapture = try c.decode(FilmRecipe.self, forKey: .recipeAtCapture)
        oisStatusAtCapture = try c.decode(String.self, forKey: .oisStatusAtCapture)
        bakedFilename = try c.decode(String.self, forKey: .bakedFilename)
        masterFilename = try c.decode(String.self, forKey: .masterFilename)
        revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        lastEditedAt = try c.decodeIfPresent(Date.self, forKey: .lastEditedAt)
        hdrModeAtCapture = try c.decodeIfPresent(PhotoHDRMode.self, forKey: .hdrModeAtCapture) ?? .off
    }
}

/// App 内置直出胶卷相册存储（带降采样缩略图内存缓存、正确 EXIF 方向解码、防 iCloud 备份膨胀）
@MainActor
@Observable
public final class CapturedPhotoStore {
    public private(set) var items: [CapturedPhotoItem] = []
    public let directoryURL: URL

    private let imageCache = NSCache<NSString, UIImage>()
    private let diskQueue = DispatchQueue(label: "com.jarvislu.grfilmcamera.captureStoreDisk", qos: .utility)

    private var manifestURL: URL {
        directoryURL.appendingPathComponent("captures_manifest.json")
    }

    public var latestItem: CapturedPhotoItem? {
        items.first
    }

    public init(directoryURL: URL? = nil) {
        if let custom = directoryURL {
            self.directoryURL = custom
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.directoryURL = docs.appendingPathComponent("GRFilmCaptures", isDirectory: true)
        }

        imageCache.countLimit = 48
        imageCache.totalCostLimit = 96 * 1024 * 1024 // 96 MB 软上限，防止相册 OOM

        try? FileManager.default.createDirectory(at: self.directoryURL, withIntermediateDirectories: true)
        var excludeValues = URLResourceValues()
        excludeValues.isExcludedFromBackup = true
        var mutableDir = self.directoryURL
        try? mutableDir.setResourceValues(excludeValues)

        self.items = Self.loadManifest(from: self.directoryURL.appendingPathComponent("captures_manifest.json"))
    }

    public func bakedImageURL(for item: CapturedPhotoItem) -> URL {
        directoryURL.appendingPathComponent(item.bakedFilename)
    }

    public func masterImageURL(for item: CapturedPhotoItem) -> URL {
        directoryURL.appendingPathComponent(item.masterFilename)
    }

    /// 内存缓存命中查询（O(1) 无磁盘 I/O，可安全用于 SwiftUI 视图初始化）
    public func cachedImage(for item: CapturedPhotoItem, maxPixelSize: Int, preferHDR: Bool = false) -> UIImage? {
        let key = cacheKey(for: item, maxPixelSize: maxPixelSize, preferHDR: preferHDR)
        return imageCache.object(forKey: key)
    }

    /// 异步降采样解码直出成片（支持 HDR XDR 增益图解码；用于相册页与底部胶片缩略图条，绝不阻塞主线程、绝不 OOM）
    public func loadBakedImageAsync(for item: CapturedPhotoItem, maxPixelSize: Int, preferHDR: Bool = false) async -> UIImage? {
        let key = cacheKey(for: item, maxPixelSize: maxPixelSize, preferHDR: preferHDR)
        if let cached = imageCache.object(forKey: key) {
            return cached
        }
        let url = bakedImageURL(for: item)
        let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
            Self.decodeDownsampledUIImage(at: url, maxPixelSize: maxPixelSize, preferHDR: preferHDR)
        }.value

        if let decoded {
            let cost = Int(decoded.size.width * decoded.size.height * (preferHDR ? 8 : 4))
            imageCache.setObject(decoded, forKey: key, cost: cost)
        }
        return decoded
    }

    /// 读取已校正 EXIF 方向的无损数字副底片（供调色台使用，避免竖拍图歪 90°）
    public func loadMasterCGImage(for item: CapturedPhotoItem, maxPixelSize: Int = 2048, preferHDR: Bool = false) -> CGImage? {
        Self.decodeDownsampledCGImage(at: masterImageURL(for: item), maxPixelSize: maxPixelSize, preferHDR: preferHDR)
    }

    public func loadMasterCGImageAsync(for item: CapturedPhotoItem, maxPixelSize: Int = 2048, preferHDR: Bool = false) async -> CGImage? {
        let url = masterImageURL(for: item)
        return await Task.detached(priority: .userInitiated) {
            Self.decodeDownsampledCGImage(at: url, maxPixelSize: maxPixelSize, preferHDR: preferHDR)
        }.value
    }

    /// 读取数字副底片的原始文件字节（供调色台双路解码内置 HDR 增益图与全动态范围）
    public func loadMasterRawDataAsync(for item: CapturedPhotoItem) async -> Data? {
        let url = masterImageURL(for: item)
        return await Task.detached(priority: .userInitiated) {
            try? Data(contentsOf: url)
        }.value
    }

    /// 异步计算单张直出照片的高精度 RGB/亮度直方图（包含 HDR 动态范围余量）
    public func computeHistogramAsync(for item: CapturedPhotoItem, binCount: Int = 128) async -> ImageHistogram? {
        let bakedURL = bakedImageURL(for: item)
        return await Task.detached(priority: .userInitiated) {
            HistogramCalculator.compute(fromImageURL: bakedURL, binCount: binCount)
        }.value
    }

    /// 静态工具：按 EXIF 方向正确解码并降采样任意图像 Data（用于从系统相册导入参考图）
    public nonisolated static func decodeOrientedCGImage(from data: Data, maxPixelSize: Int = 1800, preferHDR: Bool = false) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return decodeDownsampledCGImage(from: src, maxPixelSize: maxPixelSize, preferHDR: preferHDR)
    }

    /// 异步读取单张照片的 EXIF / TIFF / GPS / IPTC 与磁盘信息（仅读图像头，不解码像素）
    public func inspectPhotoDetails(for item: CapturedPhotoItem) async -> PhotoDetailedInfo {
        let bakedURL = bakedImageURL(for: item)
        let masterURL = masterImageURL(for: item)
        let capturedAt = item.capturedAt
        return await Task.detached(priority: .userInitiated) {
            PhotoFileInspector.inspect(
                url: bakedURL,
                masterURL: masterURL,
                fallbackDate: capturedAt
            )
        }.value
    }

    /// 写入固化直出成片 + 副底片（磁盘写入在后台完成后回到主线程原子更新列表）
    public nonisolated static func writeCaptureFiles(
        in directoryURL: URL,
        bakedData: Data,
        bakedExtension: String,
        masterJPEGData: Data,
        preset: FilmPreset,
        oisStatus: String,
        hdrMode: PhotoHDRMode = .off
    ) -> CapturedPhotoItem? {
        let id = UUID()
        let shortID = id.uuidString.prefix(8)
        let ts = Int(Date().timeIntervalSince1970)
        let cleanExt = bakedExtension.isEmpty ? "heic" : bakedExtension
        let bakedName = "SOOC_\(ts)_\(shortID).\(cleanExt)"
        let masterName = "MASTER_\(ts)_\(shortID).jpg"

        do {
            try bakedData.write(to: directoryURL.appendingPathComponent(bakedName), options: .atomic)
            try masterJPEGData.write(to: directoryURL.appendingPathComponent(masterName), options: .atomic)
        } catch {
            return nil
        }

        return CapturedPhotoItem(
            id: id,
            capturedAt: Date(),
            presetNameAtCapture: preset.name,
            recipeAtCapture: preset.recipe,
            oisStatusAtCapture: oisStatus,
            bakedFilename: bakedName,
            masterFilename: masterName,
            hdrModeAtCapture: hdrMode
        )
    }

    public func commitAppendedItem(_ item: CapturedPhotoItem, previewThumbnail: UIImage? = nil) {
        items.insert(item, at: 0)
        if let thumb = previewThumbnail {
            imageCache.setObject(thumb, forKey: cacheKey(for: item, maxPixelSize: 160, preferHDR: false), cost: 160 * 160 * 4)
        }
        persistManifestAsync()
    }

    /// 当用户在调色台中选择对某张已拍照片“重新冲印覆盖”时更新该张照片的固化成片并刷新缓存
    public func updateReDevelopedPhoto(
        itemID: UUID,
        newBakedData: Data,
        newPresetName: String,
        newRecipe: FilmRecipe,
        newHDRMode: PhotoHDRMode? = nil
    ) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        let item = items[idx]
        let url = bakedImageURL(for: item)
        try? newBakedData.write(to: url, options: .atomic)
        items[idx].presetNameAtCapture = newPresetName
        items[idx].recipeAtCapture = newRecipe
        if let newHDRMode {
            items[idx].hdrModeAtCapture = newHDRMode
        }
        items[idx].revision &+= 1
        items[idx].lastEditedAt = Date()
        imageCache.removeAllObjects()
        persistManifestAsync()
    }

    public func deleteCapture(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items.remove(at: idx)
        let bakedURL = bakedImageURL(for: removed)
        let masterURL = masterImageURL(for: removed)
        imageCache.removeAllObjects()
        diskQueue.async {
            try? FileManager.default.removeItem(at: bakedURL)
            try? FileManager.default.removeItem(at: masterURL)
        }
        persistManifestAsync()
    }

    private func cacheKey(for item: CapturedPhotoItem, maxPixelSize: Int, preferHDR: Bool) -> NSString {
        "\(item.id.uuidString)_r\(item.revision)_\(item.presetNameAtCapture)_\(maxPixelSize)_\(preferHDR ? "hdr" : "sdr")" as NSString
    }

    private func persistManifestAsync() {
        let snapshot = items
        let url = manifestURL
        diskQueue.async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private nonisolated static func decodeDownsampledUIImage(at url: URL, maxPixelSize: Int, preferHDR: Bool) -> UIImage? {
        guard let cg = decodeDownsampledCGImage(at: url, maxPixelSize: maxPixelSize, preferHDR: preferHDR) else { return nil }
        return UIImage(cgImage: cg)
    }

    private nonisolated static func decodeDownsampledCGImage(at url: URL, maxPixelSize: Int, preferHDR: Bool) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        return decodeDownsampledCGImage(from: src, maxPixelSize: maxPixelSize, preferHDR: preferHDR)
    }

    private nonisolated static func decodeDownsampledCGImage(from src: CGImageSource, maxPixelSize: Int, preferHDR: Bool) -> CGImage? {
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        if preferHDR {
            options[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToHDR
        }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }

    private nonisolated static func loadManifest(from url: URL) -> [CapturedPhotoItem] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([CapturedPhotoItem].self, from: data)) ?? []
    }
}
#endif
