#if os(iOS)
import SwiftUI
import UIKit
import CaloCore

public struct PresetPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    @Bindable var presetStore: PresetStore
    let isProRAWActive: Bool
    let onOpenFullPhotoLab: () -> Void
    let onQuickSaveLivePreset: () -> Void

    @ScaledMetric(relativeTo: .body) private var leadingSlotWidth: CGFloat = 36

    public init(
        presetStore: PresetStore,
        isProRAWActive: Bool = false,
        onOpenFullPhotoLab: @escaping () -> Void,
        onQuickSaveLivePreset: @escaping () -> Void
    ) {
        self.presetStore = presetStore
        self.isProRAWActive = isProRAWActive
        self.onOpenFullPhotoLab = onOpenFullPhotoLab
        self.onQuickSaveLivePreset = onQuickSaveLivePreset
    }

    public var body: some View {
        NavigationStack {
            List {
                if presetStore.hasLiveRecipeModifications {
                    Section {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                saveLivePresetButton
                                resetLivePresetButton
                            }
                            VStack(spacing: 10) {
                                saveLivePresetButton
                                resetLivePresetButton
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowBackground(Color.clear)
                    }
                }

                Section {
                    neutralPresetRow
                }

                if !presetStore.userPresets.isEmpty {
                    Section(L10n.tr("presets.my_presets")) {
                        ForEach(presetStore.userPresets) { preset in
                            presetRow(preset)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(L10n.tr("common.delete"), role: .destructive) {
                                        Haptics.warning()
                                        try? presetStore.deleteUserPreset(id: preset.id)
                                    }
                                }
                        }
                    }
                }

                Section(L10n.tr("presets.apple")) {
                    ForEach(BuiltinPresets.filmPresets.filter { $0.inspiration == .apple }) { preset in
                        presetRow(preset)
                    }

                    if showsAppleStrengthSlider {
                        appleDeepFusionSliderRow
                    }
                }

                Section(L10n.tr("presets.ricoh_gr")) {
                    ForEach(BuiltinPresets.filmPresets.filter { $0.inspiration == .ricohGR }) { preset in
                        presetRow(preset)
                    }
                }

                Section(L10n.tr("presets.fujifilm")) {
                    ForEach(BuiltinPresets.filmPresets.filter { $0.inspiration == .fujifilm }) { preset in
                        presetRow(preset)
                    }
                }

                Section(L10n.tr("presets.kodak")) {
                    ForEach(BuiltinPresets.filmPresets.filter { $0.inspiration == .kodak }) { preset in
                        presetRow(preset)
                    }
                }

                Section {
                    Button {
                        Haptics.tap()
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            onOpenFullPhotoLab()
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.title3.weight(.medium))
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(Color.appleCameraYellow)
                                .frame(width: leadingSlotWidth)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(L10n.tr("presets.lab_title"))
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(L10n.tr("presets.lab_subtitle"))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(L10n.tr("presets.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("common.done")) {
                        Haptics.tap()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(.appleCameraYellow)
    }

    private var saveLivePresetButton: some View {
        Button {
            Haptics.tap()
            dismiss()
            onQuickSaveLivePreset()
        } label: {
            Label(L10n.tr("presets.save_live"), systemImage: "plus.circle.fill")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(.appleCameraYellow)
        .foregroundStyle(.black)
    }

    private var resetLivePresetButton: some View {
        Button {
            Haptics.detent()
            presetStore.resetLiveRecipeToActivePreset()
        } label: {
            Text(L10n.tr("common.reset"))
                .font(.subheadline.weight(.medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .tint(.white)
    }

    private var neutralPresetRow: some View {
        let isSelected = (presetStore.activePresetID == BuiltinPresets.neutralID)
        return Button {
            Haptics.tap()
            presetStore.applyNeutralLook()
        } label: {
            HStack(spacing: 12) {
                PresetBrandBadgeView(kind: .neutral, isSelected: isSelected)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(BuiltinPresets.neutral.name)
                            .font(.body.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.appleCameraYellow : .primary)

                        if isSelected && presetStore.hasLiveRecipeModifications {
                            modifiedBadge
                        }
                    }

                    Text(L10n.tr("presets.original_desc"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)

                    pipelineBadge(BuiltinPresets.neutral.recipe.pipeline, isSelected: isSelected)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.appleCameraYellow)
                }
            }
            .padding(.vertical, 2)
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func presetRow(_ preset: FilmPreset) -> some View {
        let isSelected = (preset.id == presetStore.activePresetID)
        return Button {
            Haptics.tap()
            presetStore.activePresetID = preset.id
        } label: {
            HStack(spacing: 12) {
                PresetBrandBadgeView(preset: preset, isSelected: isSelected)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(L10n.presetDisplayName(preset.name))
                            .font(.body.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.appleCameraYellow : .primary)

                        if isSelected && presetStore.hasLiveRecipeModifications {
                            modifiedBadge
                        }
                    }

                    if !preset.subtitle.isEmpty {
                        Text(preset.subtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    pipelineBadge(preset.recipe.pipeline, isSelected: isSelected)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.appleCameraYellow)
                }
            }
            .padding(.vertical, 2)
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var showsAppleStrengthSlider: Bool {
        let pipeline = presetStore.liveRecipe.pipeline
        return pipeline == .appleAutoEnhance || (pipeline.isAppleNative && isProRAWActive)
    }

    private var appleDeepFusionSliderRow: some View {
        let current = presetStore.liveRecipe.appleFusionStrength
        let base = presetStore.activePreset.recipe.appleFusionStrength
        let isModified = abs(current - base) > 0.015
        let isAutoEnhance = (presetStore.liveRecipe.pipeline == .appleAutoEnhance)
        let titleKey = isAutoEnhance ? "lab.detail.auto_enhance" : "lab.detail.deep_fusion"
        let shortKey = isAutoEnhance ? "ctrl.auto_enhance" : "ctrl.deep_fusion"

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Label(L10n.tr(titleKey), systemImage: isAutoEnhance ? "wand.and.stars" : "square.3.layers.3d")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)

                Spacer()

                Button {
                    guard isModified else { return }
                    Haptics.detent()
                    presetStore.updateLiveRecipe { $0.appleFusionStrength = base }
                } label: {
                    HStack(spacing: 4) {
                        if isModified {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 10, weight: .bold))
                        }
                        Text(String(format: "%.0f%%", current * 100.0))
                            .font(.footnote.weight(.semibold))
                            .fontDesign(.rounded)
                            .monospacedDigit()
                    }
                    .foregroundStyle(isModified ? Color.appleCameraYellow : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.fmt("camera.reset_single_fmt", L10n.tr(shortKey)))
            }

            PrecisionRulerSlider(
                value: Binding(
                    get: { presetStore.liveRecipe.appleFusionStrength },
                    set: { val in presetStore.updateLiveRecipe { $0.appleFusionStrength = val } }
                ),
                range: 0.0...1.0,
                baseline: 0.0,
                presetAnchor: base,
                onDoubleTapReset: {
                    presetStore.updateLiveRecipe { $0.appleFusionStrength = base }
                }
            )
            .accessibilityLabel(L10n.tr(shortKey))
            .accessibilityValue(String(format: "%.0f%%", current * 100.0))
        }
        .padding(.vertical, 4)
    }

    private var modifiedBadge: some View {
        Text(L10n.tr("presets.edited_badge"))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.appleCameraYellow)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Color.appleCameraYellow.opacity(0.16), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.appleCameraYellow.opacity(0.35), lineWidth: 0.5))
    }

    private func pipelineBadge(_ pipeline: FilmColorPipeline, isSelected: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "cpu")
                .font(.system(size: 9, weight: .semibold))
            Text(pipeline.shortBadge)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(isSelected ? Color.appleCameraYellow.opacity(0.92) : Color.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(
            isSelected ? Color.appleCameraYellow.opacity(0.12) : Color.white.opacity(0.07),
            in: Capsule()
        )
        .padding(.top, 2)
    }
}

struct PresetBrandBadgeView: View {
    enum Kind: Equatable {
        case neutral
        case brand(FilmBrandInspiration)
        case custom
    }

    let kind: Kind
    var isSelected: Bool = false

    @ScaledMetric(relativeTo: .body) private var badgeSize: CGFloat = 36

    init(kind: Kind, isSelected: Bool = false) {
        self.kind = kind
        self.isSelected = isSelected
    }

    init(preset: FilmPreset, isSelected: Bool = false) {
        if preset.id == BuiltinPresets.neutralID {
            self.kind = .neutral
        } else if preset.inspiration != .customUser {
            self.kind = .brand(preset.inspiration)
        } else {
            self.kind = .custom
        }
        self.isSelected = isSelected
    }

    init(presetName: String, recipe: FilmRecipe, isSelected: Bool = false) {
        self.kind = Self.resolveKind(presetName: presetName, recipe: recipe)
        self.isSelected = isSelected
    }

    var body: some View {
        let size = min(44, max(32, badgeSize))
        let cornerRadius = size * 0.22
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        Group {
            switch kind {
            case .brand(.apple):
                ZStack {
                    Color(white: 0.16)
                    Image(systemName: "apple.logo")
                        .font(.system(size: size * 0.48, weight: .medium))
                        .foregroundStyle(.white)
                }
            case .brand(.ricohGR):
                Image("BrandLogoRicoh")
                    .resizable()
                    .scaledToFill()
            case .brand(.fujifilm):
                Image("BrandLogoFujifilm")
                    .resizable()
                    .scaledToFill()
            case .brand(.kodak):
                Image("BrandLogoKodak")
                    .resizable()
                    .scaledToFill()
            case .brand(.customUser), .custom:
                ZStack {
                    Color.appleCameraYellow.opacity(0.14)
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: size * 0.44, weight: .semibold))
                        .foregroundStyle(Color.appleCameraYellow)
                }
            case .neutral:
                ZStack {
                    Color.white.opacity(isSelected ? 0.14 : 0.08)
                    Image(systemName: "circle.slash")
                        .font(.system(size: size * 0.48, weight: .medium))
                        .foregroundStyle(isSelected ? Color.appleCameraYellow : .secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                borderColor,
                lineWidth: 0.6
            )
        )
        .accessibilityHidden(true)
    }

    private var borderColor: Color {
        switch kind {
        case .custom, .brand(.customUser):
            return Color.appleCameraYellow.opacity(0.32)
        case .neutral:
            return isSelected ? Color.appleCameraYellow.opacity(0.45) : Color.white.opacity(0.14)
        case .brand:
            return Color.white.opacity(0.16)
        }
    }

    static func resolveKind(presetName: String, recipe: FilmRecipe) -> Kind {
        let trimmed = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
        if recipe == .neutral
            || trimmed.isEmpty
            || trimmed == BuiltinPresets.neutral.name
            || trimmed == "原色"
            || trimmed == "Original"
            || trimmed == "无预设"
            || trimmed == "無預設"
        {
            return .neutral
        }
        if let matched = BuiltinPresets.filmPresets.first(where: {
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
                || L10n.presetDisplayName($0.name).caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return .brand(matched.inspiration)
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("apple") || lower.contains("apple ") || trimmed.contains("苹果") || trimmed.contains("蘋果") || trimmed.contains("アップル") {
            return .brand(.apple)
        }
        if lower.hasPrefix("gr ") || lower.contains("ricoh") || trimmed.contains("理光") {
            return .brand(.ricohGR)
        }
        if lower.contains("classic chrome")
            || lower.contains("classic neg")
            || lower.contains("fuji")
            || trimmed.contains("富士")
        {
            return .brand(.fujifilm)
        }
        if lower.contains("portra")
            || lower.contains("kodachrome")
            || lower.contains("kodak")
            || trimmed.contains("柯达")
            || trimmed.contains("柯達")
        {
            return .brand(.kodak)
        }
        return .custom
    }
}
#endif
