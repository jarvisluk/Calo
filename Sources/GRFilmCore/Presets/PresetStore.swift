import Foundation
import Observation
import os

/// 供 60fps 实时取景视频线程零分配、无数据竞争读取的当前激活预设渲染快照
public struct ActivePresetRenderSnapshot: Sendable {
    public let preset: FilmPreset
    public let cubeData: Data
    public let lutDimension: Int
    public let colorSpace: LUTColorSpace
}

/// 负责预设持久化、现场一级参数微调（60fps 实时 LUT 烘焙）、单张调色保存与线程安全 33³ 3D LUT 缓存
@Observable
public final class PresetStore: @unchecked Sendable {
    public private(set) var builtInPresets: [FilmPreset]
    public private(set) var userPresets: [FilmPreset]

    /// 当前选中的基准预设 ID（在二级预设菜单中切换）
    public var activePresetID: UUID {
        didSet {
            let baseRecipe = activePreset.recipe
            liveRecipe = baseRecipe
            rebuildActiveRenderSnapshotSync(preset: activePreset, recipe: baseRecipe)
            persistActivePresetSelection()
        }
    }

    /// 相机主界面第一级实时调节生效的色彩与影调配方（默认等于当前预设，修改后 60fps 实时作用于取景与快门直出）
    public var liveRecipe: FilmRecipe

    public let storageDirectory: URL
    public let lutDimension: Int
    public let lutColorSpace: LUTColorSpace

    private struct LockedState {
        var cachedCubeData: [UUID: (recipe: FilmRecipe, data: Data)] = [:]
        var activeSnapshot: ActivePresetRenderSnapshot
        var liveBakeGeneration: UInt64 = 0
    }

    private let stateLock: OSAllocatedUnfairLock<LockedState>
    private let liveBakeQueue = DispatchQueue(label: "com.jarvislu.grfilmcamera.liveLutBake", qos: .userInteractive)

    private var userPresetsFileURL: URL {
        storageDirectory.appendingPathComponent("user_presets.json")
    }

    private var activeSelectionFileURL: URL {
        storageDirectory.appendingPathComponent("active_preset_v2.txt")
    }

    public var exportedLUTsDirectoryURL: URL {
        storageDirectory.appendingPathComponent("ExportedLUTs", isDirectory: true)
    }

    public var allPresets: [FilmPreset] {
        userPresets + builtInPresets
    }

    public var activePreset: FilmPreset {
        if let found = allPresets.first(where: { $0.id == activePresetID }) {
            return found
        }
        return BuiltinPresets.neutral
    }

    public var isUsingNeutralBaseline: Bool {
        activePresetID == BuiltinPresets.neutralID
    }

    /// 结合当前一级面板现场微调后的实际生效预设（按下快门与实时取景严格共用此配方）
    public var effectiveActivePreset: FilmPreset {
        var copy = activePreset
        copy.recipe = liveRecipe
        return copy
    }

    /// 当前一级面板是否有偏离基准预设的现场微调
    public var hasLiveRecipeModifications: Bool {
        liveRecipe != activePreset.recipe
    }

    public init(
        storageDirectory: URL? = nil,
        lutDimension: Int = CubeLUTGenerator.defaultDimension,
        lutColorSpace: LUTColorSpace = .displayP3
    ) {
        self.lutDimension = lutDimension
        self.lutColorSpace = lutColorSpace
        self.builtInPresets = BuiltinPresets.all

        let defaultDir: URL = {
            if let custom = storageDirectory {
                return custom
            }
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            return docs.appendingPathComponent("GRFilmCameraPresets", isDirectory: true)
        }()
        self.storageDirectory = defaultDir

        try? FileManager.default.createDirectory(at: defaultDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(
            at: defaultDir.appendingPathComponent("ExportedLUTs", isDirectory: true),
            withIntermediateDirectories: true
        )

        let loadedUserPresets = Self.loadUserPresets(from: defaultDir.appendingPathComponent("user_presets.json"))
        self.userPresets = loadedUserPresets

        let savedIDString = try? String(
            contentsOf: defaultDir.appendingPathComponent("active_preset_v2.txt"),
            encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        let initialPreset: FilmPreset
        if let str = savedIDString,
           let uuid = UUID(uuidString: str),
           let found = (loadedUserPresets + BuiltinPresets.all).first(where: { $0.id == uuid }) {
            self.activePresetID = uuid
            initialPreset = found
        } else {
            // 默认不套用任何胶片模板，从纯净标准原色起步
            self.activePresetID = BuiltinPresets.neutralID
            initialPreset = BuiltinPresets.neutral
        }

        self.liveRecipe = initialPreset.recipe

        let initialCube = CubeLUTGenerator.bakeCoreImageCubeData(
            recipe: initialPreset.recipe,
            dimension: lutDimension,
            colorSpace: lutColorSpace
        )
        let snapshot = ActivePresetRenderSnapshot(
            preset: initialPreset,
            cubeData: initialCube,
            lutDimension: lutDimension,
            colorSpace: lutColorSpace
        )
        self.stateLock = OSAllocatedUnfairLock(initialState: LockedState(
            cachedCubeData: [initialPreset.id: (initialPreset.recipe, initialCube)],
            activeSnapshot: snapshot,
            liveBakeGeneration: 0
        ))
    }

    /// 供高帧率视频回调线程安全读取当前生效预设与已烘焙 LUT（O(1)、零数组分配、无数据竞争）
    public func currentRenderSnapshot() -> ActivePresetRenderSnapshot {
        stateLock.withLock { $0.activeSnapshot }
    }

    /// 一级界面实时调节画面亮度/色彩参数：
    /// 先在后台以 17³ LUT（~1ms）极速更新取景画面保证 60fps 丝滑跟手，停顿 120ms 后自动无感升级至 33³ 全精度
    public func updateLiveRecipe(_ mutate: (inout FilmRecipe) -> Void) {
        var updated = liveRecipe
        mutate(&updated)
        guard updated != liveRecipe else { return }
        liveRecipe = updated

        var effective = activePreset
        effective.recipe = updated
        scheduleLiveSnapshotBake(for: effective)
    }

    /// 现场重置所有一级画面微调，恢复到当前选中基准预设的原始配方
    public func resetLiveRecipeToActivePreset() {
        let base = activePreset
        liveRecipe = base.recipe
        rebuildActiveRenderSnapshotSync(preset: base, recipe: base.recipe)
    }

    /// 切换到无滤镜标准原色（正式切换 activePresetID 到 neutralID，后续微调绝不会弹回任何胶片模板）
    public func applyNeutralLook() {
        if activePresetID == BuiltinPresets.neutralID {
            resetLiveRecipeToActivePreset()
        } else {
            activePresetID = BuiltinPresets.neutralID
        }
    }

    /// 核心闭环：保存配方为自定义预设，并可立即设为后续所有照片的直出预设
    @discardableResult
    public func saveUserPresetFromPhotoGrade(
        name: String,
        subtitle: String? = nil,
        recipe: FilmRecipe,
        referencePhotoFilename: String? = nil,
        existingPresetID: UUID? = nil,
        activateImmediatelyForSOOC: Bool = true
    ) throws -> FilmPreset {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? CoreL10n.fmt("preset.default_name_fmt", userPresets.count + 1) : trimmedName
        let resolvedSubtitle: String = {
            if let subtitle {
                let s = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { return s }
            }
            return CoreL10n.tr("preset.custom_subtitle")
        }()
        let now = Date()

        let savedPreset: FilmPreset
        if let editID = existingPresetID,
           let idx = userPresets.firstIndex(where: { $0.id == editID }) {
            var updated = userPresets[idx]
            updated.name = finalName
            updated.subtitle = resolvedSubtitle
            updated.recipe = recipe
            updated.updatedAt = now
            if let ref = referencePhotoFilename {
                updated.referencePhotoFilename = ref
            }
            userPresets[idx] = updated
            savedPreset = updated
        } else {
            let created = FilmPreset(
                name: finalName,
                subtitle: resolvedSubtitle,
                inspiration: .customUser,
                isBuiltIn: false,
                createdAt: now,
                updatedAt: now,
                referencePhotoFilename: referencePhotoFilename,
                recipe: recipe
            )
            userPresets.insert(created, at: 0)
            savedPreset = created
        }

        try persistUserPresets()
        _ = cubeData(for: savedPreset)

        if activateImmediatelyForSOOC {
            if activePresetID == savedPreset.id {
                liveRecipe = savedPreset.recipe
                rebuildActiveRenderSnapshotSync(preset: savedPreset, recipe: savedPreset.recipe)
            } else {
                activePresetID = savedPreset.id
            }
        }
        return savedPreset
    }

    public func deleteUserPreset(id: UUID) throws {
        userPresets.removeAll { $0.id == id }
        stateLock.withLock { state in
            _ = state.cachedCubeData.removeValue(forKey: id)
        }
        try persistUserPresets()
        if activePresetID == id {
            activePresetID = BuiltinPresets.neutralID
        }
    }

    /// 获取（或按需 SIMD 烘焙缓存）指定预设的 33³ Float32 RGBA 3D LUT 数据（严格校验配方一致，绝不返回过期缓存）
    public func cubeData(for preset: FilmPreset) -> Data {
        if let hit = stateLock.withLock({ state -> Data? in
            if let entry = state.cachedCubeData[preset.id], entry.recipe == preset.recipe {
                return entry.data
            }
            return nil
        }) {
            return hit
        }

        let baked = CubeLUTGenerator.bakeCoreImageCubeData(
            recipe: preset.recipe,
            dimension: lutDimension,
            colorSpace: lutColorSpace
        )
        stateLock.withLock { state in
            state.cachedCubeData[preset.id] = (preset.recipe, baked)
        }
        return baked
    }

    /// 导出预设或任意临时配方对应的标准 `.cube` 文件到磁盘
    public func exportCubeFile(
        title: String,
        id: UUID = UUID(),
        recipe: FilmRecipe,
        colorSpace: LUTColorSpace = .sRGB
    ) throws -> URL {
        try FileManager.default.createDirectory(at: exportedLUTsDirectoryURL, withIntermediateDirectories: true)
        let safeFileBase = title
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        let url = exportedLUTsDirectoryURL.appendingPathComponent("\(safeFileBase)_\(id.uuidString.prefix(8)).cube")
        let content = CubeLUTGenerator.exportAdobeCubeString(
            title: title,
            recipe: recipe,
            dimension: lutDimension,
            colorSpace: colorSpace
        )
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    public func exportCubeFile(for preset: FilmPreset, colorSpace: LUTColorSpace = .sRGB) throws -> URL {
        try exportCubeFile(title: preset.name, id: preset.id, recipe: preset.recipe, colorSpace: colorSpace)
    }

    private func scheduleLiveSnapshotBake(for effectivePreset: FilmPreset) {
        let generation: UInt64 = stateLock.withLock { state in
            state.liveBakeGeneration &+= 1
            return state.liveBakeGeneration
        }
        let targetColorSpace = lutColorSpace
        let fullDimension = lutDimension

        liveBakeQueue.async { [weak self] in
            guard let self else { return }
            let currentGen = self.stateLock.withLock { $0.liveBakeGeneration }
            guard currentGen == generation else { return }

            // 1. 极速 17³ 烘焙用于滑块实时 60fps 预览
            let fastCube = CubeLUTGenerator.bakeCoreImageCubeData(
                recipe: effectivePreset.recipe,
                dimension: CubeLUTGenerator.previewDimension,
                colorSpace: targetColorSpace
            )
            self.stateLock.withLock { state in
                guard state.liveBakeGeneration == generation else { return }
                state.activeSnapshot = ActivePresetRenderSnapshot(
                    preset: effectivePreset,
                    cubeData: fastCube,
                    lutDimension: CubeLUTGenerator.previewDimension,
                    colorSpace: targetColorSpace
                )
            }

            // 2. 停顿 120ms 后静默升级至 33³ 全精度 LUT
            self.liveBakeQueue.asyncAfter(deadline: .now() + .milliseconds(120)) { [weak self] in
                guard let self else { return }
                let stillLatest = self.stateLock.withLock { $0.liveBakeGeneration == generation }
                guard stillLatest else { return }

                let hiResCube = CubeLUTGenerator.bakeCoreImageCubeData(
                    recipe: effectivePreset.recipe,
                    dimension: fullDimension,
                    colorSpace: targetColorSpace
                )
                self.stateLock.withLock { state in
                    guard state.liveBakeGeneration == generation else { return }
                    state.cachedCubeData[effectivePreset.id] = (effectivePreset.recipe, hiResCube)
                    state.activeSnapshot = ActivePresetRenderSnapshot(
                        preset: effectivePreset,
                        cubeData: hiResCube,
                        lutDimension: fullDimension,
                        colorSpace: targetColorSpace
                    )
                }
            }
        }
    }

    private func rebuildActiveRenderSnapshotSync(preset: FilmPreset, recipe: FilmRecipe) {
        var effective = preset
        effective.recipe = recipe
        let cube = cubeData(for: effective)
        let snapshot = ActivePresetRenderSnapshot(
            preset: effective,
            cubeData: cube,
            lutDimension: lutDimension,
            colorSpace: lutColorSpace
        )
        stateLock.withLock { state in
            state.liveBakeGeneration &+= 1
            state.activeSnapshot = snapshot
        }
    }

    private func persistUserPresets() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(userPresets)
        try data.write(to: userPresetsFileURL, options: .atomic)
    }

    private func persistActivePresetSelection() {
        try? activePresetID.uuidString.write(to: activeSelectionFileURL, atomically: true, encoding: .utf8)
    }

    private static func loadUserPresets(from url: URL) -> [FilmPreset] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([FilmPreset].self, from: data)) ?? []
    }
}
