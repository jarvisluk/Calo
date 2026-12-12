#if os(iOS)
import SwiftUI
import UIKit
import GRFilmCore

/// 二级菜单：原生 iOS 暗色抽屉风格的胶片预设选择器（全范围 Dynamic Type 缩放 + 原生列表行高亮 + 原生按钮样式）
public struct PresetPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    @Bindable var presetStore: PresetStore
    let onOpenFullPhotoLab: () -> Void
    let onQuickSaveLivePreset: () -> Void

    @ScaledMetric(relativeTo: .body) private var leadingSlotWidth: CGFloat = 34

    public init(
        presetStore: PresetStore,
        onOpenFullPhotoLab: @escaping () -> Void,
        onQuickSaveLivePreset: @escaping () -> Void
    ) {
        self.presetStore = presetStore
        self.onOpenFullPhotoLab = onOpenFullPhotoLab
        self.onQuickSaveLivePreset = onQuickSaveLivePreset
    }

    public var body: some View {
        NavigationStack {
            List {
                // 若一级界面有现场微调，提供原生按钮操作栏（大字号下自动纵向换行避免截断）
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

                // 0. 默认项：无预设（标准原色）
                Section {
                    neutralPresetRow
                }

                // 1. 用户自定义直出预设
                if !presetStore.userPresets.isEmpty {
                    Section("我的直出预设") {
                        ForEach(presetStore.userPresets) { preset in
                            presetRow(preset)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button("删除", role: .destructive) {
                                        Haptics.warning()
                                        try? presetStore.deleteUserPreset(id: preset.id)
                                    }
                                }
                        }
                    }
                }

                // 2. 内置胶片预设库（按品牌分组，主动点选才套用模板）
                Section("理光 GR") {
                    ForEach(BuiltinPresets.filmPresets.filter { $0.inspiration == .ricohGR }) { preset in
                        presetRow(preset)
                    }
                }

                Section("富士 Fujifilm") {
                    ForEach(BuiltinPresets.filmPresets.filter { $0.inspiration == .fujifilm }) { preset in
                        presetRow(preset)
                    }
                }

                Section("柯达 Kodak") {
                    ForEach(BuiltinPresets.filmPresets.filter { $0.inspiration == .kodak }) { preset in
                        presetRow(preset)
                    }
                }

                // 3. 深度调色台入口（保留 List 原生按压高亮）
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
                                Text("以样张制作自定义预设")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text("从相册或样张精调三原色、质感与导出 .cube")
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
            .navigationTitle("胶片预设")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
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
            Label("将当前微调存为新预设", systemImage: "plus.circle.fill")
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
            Text("复位微调")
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
                Image(systemName: "circle.slash")
                    .font(.title3.weight(.medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(isSelected ? Color.appleCameraYellow : .secondary)
                    .frame(width: leadingSlotWidth)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("无预设（标准原色）")
                            .font(.body.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.appleCameraYellow : .primary)

                        if isSelected && presetStore.hasLiveRecipeModifications {
                            modifiedBadge
                        }
                    }

                    Text("不套用模板，还原 Display P3 传感器本色")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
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
                PresetSwatchDots(recipe: preset.recipe)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(preset.name)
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

    private var modifiedBadge: some View {
        Text("已微调")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.appleCameraYellow)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Color.appleCameraYellow.opacity(0.16), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.appleCameraYellow.opacity(0.35), lineWidth: 0.5))
    }
}

/// 直观可视化预设暗部 / 中间调 / 高光色彩倾向的三色点标（随 Dynamic Type 缩放）
private struct PresetSwatchDots: View {
    let recipe: FilmRecipe

    @ScaledMetric(relativeTo: .body) private var slotWidth: CGFloat = 34
    @ScaledMetric(relativeTo: .caption2) private var dotSize: CGFloat = 14

    var body: some View {
        let shadow = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(0.18, 0.24, 0.34), recipe: recipe)
        let mid    = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(0.24, 0.50, 0.26), recipe: recipe)
        let warm   = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(0.84, 0.62, 0.44), recipe: recipe)
        let clampedDot = min(20, max(12, dotSize))

        HStack(spacing: -(clampedDot * 0.35)) {
            swatchDot(shadow, size: clampedDot)
            swatchDot(mid, size: clampedDot)
            swatchDot(warm, size: clampedDot)
        }
        .frame(width: slotWidth)
    }

    private func swatchDot(_ rgb: SIMD3<Float>, size: CGFloat) -> some View {
        Circle()
            .fill(Color(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z)))
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(.white.opacity(0.24), lineWidth: 0.6))
            .shadow(color: .black.opacity(0.35), radius: 1, y: 0.5)
    }
}
#endif
