import Foundation
import Observation
import os

public struct ActivePresetRenderSnapshot: Sendable {
    public let preset: FilmPreset
    public let cubeData: Data
    public let lutDimension: Int
    public let colorSpace: LUTColorSpace
}

@Observable
public final class PresetStore: @unchecked Sendable {
    public private(set) var builtInPresets: [FilmPreset]
    public private(set) var userPresets: [FilmPreset]

    public var activePresetID: UUID {
        didSet {
            let baseRecipe = activePreset.recipe
            liveRecipe = baseRecipe
            rebuildActiveRenderSnapshotSync(preset: activePreset, recipe: baseRecipe)
            persistActivePresetSelection()
        }
    }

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
    private let liveBakeQueue = DispatchQueue(label: "com.jarvislu.calo.liveLutBake", qos: .userInteractive)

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

    public var effectiveActivePreset: FilmPreset {
        var copy = activePreset
        copy.recipe = liveRecipe
        return copy
    }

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
            return docs.appendingPathComponent("CaloPresets", isDirectory: true)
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

    public func currentRenderSnapshot() -> ActivePresetRenderSnapshot {
        stateLock.withLock { $0.activeSnapshot }
    }

    public func updateLiveRecipe(_ mutate: (inout FilmRecipe) -> Void) {
        var updated = liveRecipe
        mutate(&updated)
        guard updated != liveRecipe else { return }
        liveRecipe = updated

        var effective = activePreset
        effective.recipe = updated
        let snapshotPreset = effective
        if updated.pipeline.isAppleNative {
            stateLock.withLock { state in
                state.liveBakeGeneration &+= 1
                state.activeSnapshot = ActivePresetRenderSnapshot(
                    preset: snapshotPreset,
                    cubeData: state.activeSnapshot.cubeData,
                    lutDimension: state.activeSnapshot.lutDimension,
                    colorSpace: lutColorSpace
                )
            }
        } else {
            scheduleLiveSnapshotBake(for: snapshotPreset)
        }
    }

    public func resetLiveRecipeToActivePreset() {
        let base = activePreset
        liveRecipe = base.recipe
        rebuildActiveRenderSnapshotSync(preset: base, recipe: base.recipe)
    }

    public func applyNeutralLook() {
        if activePresetID == BuiltinPresets.neutralID {
            resetLiveRecipeToActivePreset()
        } else {
            activePresetID = BuiltinPresets.neutralID
        }
    }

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
