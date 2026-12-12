#if os(iOS)
import SwiftUI
import UIKit
import GRFilmCore

/// 原生 iOS 设置子页面（替代旧版超载下拉菜单）：
/// - 采用系统标准 `NavigationStack` + `.grouped` `Form` + `LabeledContent` + `Section` 页脚说明
/// - 全范围跟随系统 Dynamic Type 无障碍字号缩放与 VoiceOver 朗读规范
public struct CameraSettingsSheetView: View {
    @Environment(\.dismiss) private var dismiss

    @Bindable var camera: CameraSessionManager
    @Binding var showGrid: Bool
    let onOpenPresetLibrary: () -> Void
    let onOpenPhotoLab: () -> Void

    public init(
        camera: CameraSessionManager,
        showGrid: Binding<Bool>,
        onOpenPresetLibrary: @escaping () -> Void,
        onOpenPhotoLab: @escaping () -> Void
    ) {
        self.camera = camera
        self._showGrid = showGrid
        self.onOpenPresetLibrary = onOpenPresetLibrary
        self.onOpenPhotoLab = onOpenPhotoLab
    }

    public var body: some View {
        NavigationStack {
            Form {
                // 1. 拍摄与画质
                Section {
                    Picker(L10n.tr("settings.format"), selection: formatBinding) {
                        ForEach(CaptureFormatMode.allCases, id: \.self) { mode in
                            let supported = isFormatSupported(mode)
                            Text(supported ? mode.displayTitle : L10n.fmt("camera.format_unsupported_fmt", mode.shortBadge))
                                .tag(mode)
                                .selectionDisabled(!supported)
                        }
                    }

                    Picker(L10n.tr("settings.quality"), selection: qualityBinding) {
                        ForEach(PhotoQualityMode.allCases, id: \.self) { mode in
                            Text(mode.displayTitle).tag(mode)
                        }
                    }

                    Toggle(L10n.tr("settings.grid"), isOn: Binding(
                        get: { showGrid },
                        set: {
                            Haptics.tap()
                            showGrid = $0
                        }
                    ))
                } header: {
                    Text(L10n.tr("settings.section.capture"))
                } footer: {
                    Text(L10n.tr("settings.capture_footer"))
                }

                // 2. 变焦与超分采样
                Section {
                    Toggle(L10n.tr("settings.zoom_48mp"), isOn: Binding(
                        get: { camera.captureConfig.superSamplingZoomEnabled },
                        set: {
                            Haptics.tap()
                            camera.setSuperSamplingZoomEnabled($0)
                        }
                    ))

                    if camera.captureConfig.superSamplingZoomEnabled {
                        Picker(L10n.tr("settings.zoom_15x_output"), selection: superSamplingOutputBinding) {
                            ForEach(SuperSamplingOutputMode.allCases, id: \.self) { mode in
                                Text(mode.displayTitle).tag(mode)
                            }
                        }
                    }
                } header: {
                    Text(L10n.tr("settings.section.zoom"))
                } footer: {
                    Text(L10n.tr("settings.zoom_footer"))
                }

                // 3. 取景器与元数据
                Section {
                    Picker(L10n.tr("settings.stabilization"), selection: viewfinderStabBinding) {
                        ForEach(ViewfinderStabilizationMode.allCases, id: \.self) { mode in
                            Text(mode.displayTitle).tag(mode)
                        }
                    }

                    Toggle(L10n.tr("settings.location"), isOn: Binding(
                        get: { camera.captureConfig.embedLocationMetadata },
                        set: {
                            Haptics.tap()
                            camera.setEmbedLocationMetadata($0)
                        }
                    ))

                    if camera.captureConfig.embedLocationMetadata && !camera.locationAuthorized {
                        Button {
                            Haptics.tap()
                            openAppSystemSettings()
                        } label: {
                            Label(L10n.tr("settings.enable_location"), systemImage: "location")
                        }
                    }

                    if !camera.photoLibraryAuthorized {
                        Button {
                            Haptics.tap()
                            openAppSystemSettings()
                        } label: {
                            Label(L10n.tr("settings.enable_photos"), systemImage: "photo.on.rectangle")
                        }
                    }
                } header: {
                    Text(L10n.tr("settings.section.viewfinder"))
                } footer: {
                    Text(L10n.tr("settings.viewfinder_footer"))
                }

                // 4. 滤镜预设与深度调色台
                Section(L10n.tr("settings.section.color")) {
                    Button {
                        Haptics.tap()
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            onOpenPresetLibrary()
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "camera.filters")
                                .font(.body.weight(.medium))
                                .foregroundStyle(Color.appleCameraYellow)
                                .frame(width: 24)
                            Text(L10n.tr("settings.film_presets"))
                                .foregroundStyle(Color(uiColor: .label))
                            Spacer()
                            Text(L10n.presetDisplayName(camera.presetStore.activePreset.name))
                                .foregroundStyle(Color(uiColor: .secondaryLabel))
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color(uiColor: .tertiaryLabel))
                        }
                    }

                    Button {
                        Haptics.tap()
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            onOpenPhotoLab()
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.body.weight(.medium))
                                .foregroundStyle(Color.appleCameraYellow)
                                .frame(width: 24)
                            Text(L10n.tr("settings.color_lab"))
                                .foregroundStyle(Color(uiColor: .label))
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color(uiColor: .tertiaryLabel))
                        }
                    }
                }

                // 5. 硬件与渲染管线遥测
                Section(L10n.tr("settings.section.info")) {
                    LabeledContent(L10n.tr("settings.info_preset"), value: L10n.presetDisplayName(camera.presetStore.activePreset.name))
                    LabeledContent(L10n.tr("settings.info_color_space"), value: camera.telemetry.activeColorSpaceDescription)
                    LabeledContent(L10n.tr("settings.info_resolution"), value: camera.telemetry.activePhotoResolutionDescription)
                    LabeledContent(L10n.tr("settings.info_sensor"), value: sensorCapabilitySummary)
                    LabeledContent(L10n.tr("settings.info_zoom"), value: camera.telemetry.activeZoomStrategyDescription)
                    LabeledContent(L10n.tr("settings.info_last_shot"), value: camera.telemetry.lastCapturedDimensionsDescription)
                        .monospacedDigit()
                    LabeledContent(L10n.tr("settings.info_ois"), value: camera.telemetry.lastPhotoOISStatusDescription)
                    LabeledContent(L10n.tr("settings.info_location"), value: camera.telemetry.locationStatusDescription)
                    LabeledContent(L10n.tr("settings.info_photos"), value: L10n.tr(camera.photoLibraryAuthorized ? "settings.photos_allowed" : "settings.photos_denied"))
                }
            }
            .formStyle(.grouped)
            .navigationTitle(L10n.tr("settings.title"))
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

    private var formatBinding: Binding<CaptureFormatMode> {
        Binding(
            get: { camera.captureConfig.formatMode },
            set: { mode in
                guard isFormatSupported(mode) else { return }
                Haptics.tap()
                camera.setCaptureFormat(mode)
            }
        )
    }

    private var qualityBinding: Binding<PhotoQualityMode> {
        Binding(
            get: { camera.captureConfig.qualityMode },
            set: {
                Haptics.tap()
                camera.setPhotoQuality($0)
            }
        )
    }

    private var superSamplingOutputBinding: Binding<SuperSamplingOutputMode> {
        Binding(
            get: { camera.captureConfig.superSamplingOutputMode },
            set: {
                Haptics.tap()
                camera.setSuperSamplingOutputMode($0)
            }
        )
    }

    private var viewfinderStabBinding: Binding<ViewfinderStabilizationMode> {
        Binding(
            get: { camera.captureConfig.viewfinderStabilization },
            set: {
                Haptics.tap()
                camera.setViewfinderStabilization($0)
            }
        )
    }

    private var sensorCapabilitySummary: String {
        let mp = camera.telemetry.supports48MPSensor ? "48MP" : "12MP"
        let zoom2x = camera.telemetry.supportsHardware2xNative
            ? L10n.tr("settings.sensor_2x_native")
            : L10n.tr(camera.telemetry.supportsMetalFXSuperRes ? "settings.sensor_metalfx" : "settings.sensor_linear")
        return "\(mp) · \(zoom2x)"
    }

    private func isFormatSupported(_ mode: CaptureFormatMode) -> Bool {
        switch mode {
        case .heif: return true
        case .proRAW: return camera.telemetry.supportsProRAW
        case .bayerRAW: return camera.telemetry.supportsBayerRAW
        }
    }

    private func openAppSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}
#endif
