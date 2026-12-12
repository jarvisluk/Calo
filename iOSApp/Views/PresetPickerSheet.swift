#if os(iOS)
import SwiftUI
import UIKit
import GRFilmCore

/// 二级菜单：胶片预设选择与管理抽屉（默认「无预设 / 标准原色」，支持半屏展示时实时观看上方取景画面变化）
public struct PresetPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    @Bindable var presetStore: PresetStore
    let onOpenFullPhotoLab: () -> Void
    let onQuickSaveLivePreset: () -> Void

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
                // 若一级界面有现场微调，提供显眼的一键保存 / 复位入口
                if presetStore.hasLiveRecipeModifications {
                    Section {
                        HStack(spacing: 12) {
                            Button {
                                dismiss()
                                onQuickSaveLivePreset()
                            } label: {
                                Label("将当前微调存为新预设", systemImage: "plus.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.black)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(Color.yellow, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                presetStore.resetLiveRecipeToActivePreset()
                            } label: {
                                Text("复位微调")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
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

                // 3. 深度调色台入口
                Section {
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            onOpenFullPhotoLab()
                        }
                    } label: {
                        Label("打开专业调色台（三原色 / 分离色调 / .cube）", systemImage: "slider.horizontal.3")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.yellow)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("选择胶片预设")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.yellow)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var neutralPresetRow: some View {
        let isSelected = (presetStore.activePresetID == BuiltinPresets.neutralID)
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            presetStore.applyNeutralLook()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "circle.slash")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isSelected ? Color.yellow : .white.opacity(0.78))
                    .frame(width: 34)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("无预设（标准原色）")
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? Color.yellow : .primary)

                        if isSelected && presetStore.hasLiveRecipeModifications {
                            Text("已微调")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.yellow, in: Capsule())
                        }
                    }

                    Text("默认不套用模板，还原 Display P3 传感器本色")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.yellow)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func presetRow(_ preset: FilmPreset) -> some View {
        let isSelected = (preset.id == presetStore.activePresetID)
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            presetStore.activePresetID = preset.id
        } label: {
            HStack(spacing: 12) {
                PresetSwatchDots(recipe: preset.recipe)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(preset.name)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? Color.yellow : .primary)

                        if isSelected && presetStore.hasLiveRecipeModifications {
                            Text("已微调")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.yellow, in: Capsule())
                        }
                    }

                    if !preset.subtitle.isEmpty {
                        Text(preset.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.yellow)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 直观可视化该预设暗部 / 中间调 / 高光色彩倾向的三色小圆点
private struct PresetSwatchDots: View {
    let recipe: FilmRecipe

    var body: some View {
        let shadow = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(0.18, 0.24, 0.34), recipe: recipe)
        let mid    = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(0.24, 0.50, 0.26), recipe: recipe)
        let warm   = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(0.84, 0.62, 0.44), recipe: recipe)

        HStack(spacing: -5) {
            Circle()
                .fill(Color(red: Double(shadow.x), green: Double(shadow.y), blue: Double(shadow.z)))
                .frame(width: 14, height: 14)
                .overlay(Circle().strokeBorder(.black.opacity(0.4), lineWidth: 0.7))
            Circle()
                .fill(Color(red: Double(mid.x), green: Double(mid.y), blue: Double(mid.z)))
                .frame(width: 14, height: 14)
                .overlay(Circle().strokeBorder(.black.opacity(0.4), lineWidth: 0.7))
            Circle()
                .fill(Color(red: Double(warm.x), green: Double(warm.y), blue: Double(warm.z)))
                .frame(width: 14, height: 14)
                .overlay(Circle().strokeBorder(.black.opacity(0.4), lineWidth: 0.7))
        }
        .frame(width: 34)
    }
}
#endif
