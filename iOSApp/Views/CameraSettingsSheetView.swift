#if os(iOS)
import SwiftUI
import GRFilmCore

/// 原生 iOS 设置子页面（替代旧版超载下拉菜单）：
/// - 采用系统标准 `NavigationStack` + `.grouped` `Form` + `LabeledContent` + `Section` 页脚说明
/// - 全范围跟随系统 Dynamic Type 无障碍字号缩放与 VoiceOver 朗读规范
public struct CameraSettingsSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @Bindable var camera: CameraSessionManager
    @Binding var showGrid: Bool

    public init(
        camera: CameraSessionManager,
        showGrid: Binding<Bool>
    ) {
        self.camera = camera
        self._showGrid = showGrid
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

                    if camera.captureConfig.formatMode != .heif {
                        Picker(L10n.tr("settings.raw_develop"), selection: rawDevelopModeBinding) {
                            ForEach(RAWDevelopMode.allCases, id: \.self) { mode in
                                Text(mode.displayTitle).tag(mode)
                            }
                        }
                    }

                    Picker(L10n.tr("settings.export_format"), selection: exportFormatBinding) {
                        ForEach(PhotoExportFormat.allCases, id: \.self) { format in
                            Text(format.displayTitle).tag(format)
                        }
                    }

                    Picker(L10n.tr("settings.quality"), selection: qualityBinding) {
                        ForEach(PhotoQualityMode.allCases, id: \.self) { mode in
                            Text(mode.displayTitle).tag(mode)
                        }
                    }

                    Picker(L10n.tr("settings.hdr"), selection: hdrModeBinding) {
                        ForEach(PhotoHDRMode.allCases, id: \.self) { mode in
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

                    Toggle(L10n.tr("settings.histogram"), isOn: Binding(
                        get: { camera.captureConfig.showHistogram },
                        set: { enabled in
                            if camera.captureConfig.showHistogram != enabled {
                                Haptics.tap()
                                camera.toggleHistogram()
                            }
                        }
                    ))

                    if camera.captureConfig.showHistogram {
                        Picker(L10n.tr("settings.histogram_mode"), selection: histogramModeBinding) {
                            ForEach(HistogramDisplayMode.allCases, id: \.self) { mode in
                                Text(mode.displayTitle).tag(mode)
                            }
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
                            camera.requestLocationPermissionOrOpenSettings()
                        } label: {
                            Label(L10n.tr("settings.enable_location"), systemImage: "location")
                        }
                    }
                } header: {
                    Text(L10n.tr("settings.section.viewfinder"))
                } footer: {
                    Text(L10n.tr("settings.viewfinder_footer"))
                }

                // 4. 硬件与渲染管线遥测
                Section(L10n.tr("settings.section.info")) {
                    LabeledContent(L10n.tr("settings.info_preset"), value: L10n.presetDisplayName(camera.presetStore.activePreset.name))
                    LabeledContent(L10n.tr("settings.info_color_space"), value: camera.telemetry.activeColorSpaceDescription)
                    LabeledContent(L10n.tr("settings.info_resolution"), value: camera.telemetry.activePhotoResolutionDescription)
                    LabeledContent(L10n.tr("settings.info_sensor"), value: sensorCapabilitySummary)
                    LabeledContent(L10n.tr("settings.info_zoom"), value: camera.telemetry.activeZoomStrategyDescription)
                    LabeledContent(L10n.tr("settings.info_last_shot"), value: camera.telemetry.lastCapturedDimensionsDescription)
                        .monospacedDigit()
                    LabeledContent(L10n.tr("settings.info_hdr"), value: camera.telemetry.activeHDRDescription)
                    LabeledContent(L10n.tr("settings.info_last_hdr"), value: camera.telemetry.lastCapturedHDRDescription)
                        .monospacedDigit()
                    LabeledContent(L10n.tr("settings.info_ois"), value: camera.telemetry.lastPhotoOISStatusDescription)

                    permissionInfoRow(
                        title: L10n.tr("settings.info_camera"),
                        statusText: camera.cameraPermissionStatusDescription,
                        needsGrant: !camera.cameraAuthorized
                    ) {
                        camera.requestCameraPermissionOrOpenSettings()
                    }

                    permissionInfoRow(
                        title: L10n.tr("settings.info_location"),
                        statusText: camera.telemetry.locationStatusDescription,
                        needsGrant: camera.captureConfig.embedLocationMetadata && !camera.locationAuthorized
                    ) {
                        camera.requestLocationPermissionOrOpenSettings()
                    }

                    permissionInfoRow(
                        title: L10n.tr("settings.info_photos"),
                        statusText: camera.photoLibraryPermissionStatusDescription,
                        needsGrant: !camera.photoLibraryAuthorized
                    ) {
                        camera.requestPhotoLibraryPermissionOrOpenSettings()
                    }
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
        .onAppear {
            camera.refreshPermissionStatuses()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                camera.refreshPermissionStatuses()
            }
        }
    }

    @ViewBuilder
    private func permissionInfoRow(
        title: String,
        statusText: String,
        needsGrant: Bool,
        onGrant: @escaping () -> Void
    ) -> some View {
        LabeledContent(title) {
            if needsGrant {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text(statusText)
                            .foregroundStyle(.secondary)
                        permissionGrantButton(action: onGrant)
                    }
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(statusText)
                            .foregroundStyle(.secondary)
                        permissionGrantButton(action: onGrant)
                    }
                }
            } else {
                Text(statusText)
            }
        }
    }

    private func permissionGrantButton(action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Text(L10n.tr("settings.grant_permission"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.appleCameraYellow, in: Capsule())
        }
        .buttonStyle(.borderless)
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

    private var rawDevelopModeBinding: Binding<RAWDevelopMode> {
        Binding(
            get: { camera.captureConfig.rawDevelopMode },
            set: {
                Haptics.tap()
                camera.setRAWDevelopMode($0)
            }
        )
    }

    private var exportFormatBinding: Binding<PhotoExportFormat> {
        Binding(
            get: { camera.captureConfig.exportFormat },
            set: { format in
                Haptics.tap()
                camera.setExportFormat(format)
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

    private var hdrModeBinding: Binding<PhotoHDRMode> {
        Binding(
            get: { camera.captureConfig.hdrMode },
            set: {
                Haptics.tap()
                camera.setPhotoHDRMode($0)
            }
        )
    }

    private var histogramModeBinding: Binding<HistogramDisplayMode> {
        Binding(
            get: { camera.captureConfig.histogramMode },
            set: {
                Haptics.tick()
                camera.setHistogramMode($0)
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
}
#endif
