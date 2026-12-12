#if os(iOS)
import SwiftUI
import AVFoundation
import AVKit
import UIKit
import GRFilmCore

/// 主界面第一级直调参数项（亮度、黑白点、高光暗部、对比度与色彩常见参数，单指即选即调，60fps 实时作用于取景器与快门直出）
private enum PrimaryCameraControl: String, CaseIterable, Identifiable {
    case brightness  = "亮度"
    case whitePoint  = "白点"
    case blackPoint  = "黑点"
    case highlights  = "高光"
    case shadows     = "暗部"
    case contrast    = "对比"
    case temperature = "色温"
    case tint        = "色调"
    case saturation  = "饱和"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .brightness:  return "sun.max.fill"
        case .whitePoint:  return "circle.fill"
        case .blackPoint:  return "circle.bottomhalf.filled"
        case .highlights:  return "sun.haze.fill"
        case .shadows:     return "moon.fill"
        case .contrast:    return "circle.lefthalf.filled"
        case .temperature: return "thermometer.medium"
        case .tint:        return "eyedropper"
        case .saturation:  return "drop.halffull"
        }
    }
}

/// 重构后的摄影师导向原生拍摄主界面：
/// - **第一级（主界面直出操控）**：顶部常见拍摄参数（闪光灯 / 格式 / 九宫格 / 画质）+ 取景窗焦段切换 + 底部一级亮度/色彩/影调实时刻度表盘
/// - **第二级（胶片预设菜单）**：点击顶部预设胶囊展开半屏 `PresetPickerSheet`，实时取景不中断、支持切换内置/自定义预设与一键保存现场微调
public struct CameraMainView: View {
    @Environment(\.scenePhase) private var scenePhase

    @Bindable var camera: CameraSessionManager

    @State private var selectedControl: PrimaryCameraControl = .brightness
    @State private var isShowingPresetSheet = false
    @State private var isShowingGallery = false
    @State private var isShowingPhotoLab = false
    @State private var isShowingQuickSaveAlert = false
    @State private var quickSavePresetName = ""

    @State private var showGrid = false
    @State private var focusReticlePoint: CGPoint?
    @State private var focusAnimationID = UUID()
    @State private var shutterFlashOpacity: Double = 0.0

    public init(camera: CameraSessionManager) {
        self.camera = camera
    }

    private var hasAnyLiveAdjustment: Bool {
        abs(camera.exposureBias) >= 0.05
            || !camera.isAutoWhiteBalance
            || camera.presetStore.hasLiveRecipeModifications
    }

    public var body: some View {
        GeometryReader { proxy in
            let viewfinderWidth = proxy.size.width
            // 优先保持标准 4:3 传感器画幅，同时在小屏机型上保证底部一级调参区与快门绝不裁切
            let maxAvailableVFHeight = max(260, proxy.size.height - 236)
            let viewfinderHeight = min(viewfinderWidth * (4.0 / 3.0), maxAvailableVFHeight)

            ZStack {
                Color.black.ignoresSafeArea()

                // iOS 17.2+ 物理音量键快门监听
                HardwareShutterListenerView {
                    triggerShutter()
                }
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)

                VStack(spacing: 0) {
                    // 1. 顶部常见拍摄参数 + 二级预设菜单入口
                    topCommonParametersBar
                        .frame(height: 44)
                        .padding(.horizontal, 14)

                    // 2. 4:3 Display P3 实时取景窗
                    ZStack {
                        Color.black

                        if camera.cameraAuthorized {
                            LiveFilteredPreviewView(renderer: camera.previewRenderer)
                        }

                        if !camera.cameraAuthorized || !camera.hasReceivedFirstFrame {
                            if camera.permissionErrorMessage != nil || !camera.cameraAuthorized {
                                ContentUnavailableView {
                                    Label(camera.permissionErrorMessage == nil ? "相机启动中" : "需要相机权限",
                                          systemImage: "camera.fill")
                                } description: {
                                    if let message = camera.permissionErrorMessage {
                                        Text(message)
                                    }
                                } actions: {
                                    if camera.permissionErrorMessage != nil {
                                        Button("前往系统设置") {
                                            openAppSystemSettings()
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(.yellow)
                                        .foregroundStyle(.black)
                                    }
                                }
                                .environment(\.colorScheme, .dark)
                            }
                        }

                        if showGrid {
                            RuleOfThirdsHairlineGrid()
                                .allowsHitTesting(false)
                        }

                        if let pt = focusReticlePoint {
                            NativeFocusReticle()
                                .id(focusAnimationID)
                                .position(pt)
                                .allowsHitTesting(false)
                        }

                        // 顶部提示与底部焦段胶囊
                        VStack(spacing: 8) {
                            if camera.isHoldingOriginalBypass {
                                Text("原片预览")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .transition(.opacity)
                            } else if let feedback = camera.saveFeedbackMessage {
                                HStack(spacing: 6) {
                                    Image(systemName: camera.saveFeedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                        .foregroundStyle(camera.saveFeedbackIsError ? .yellow : .green)
                                    Text(feedback)
                                        .font(.caption.weight(.medium))
                                    if camera.saveFeedbackIsError && !camera.photoLibraryAuthorized {
                                        Button("开启") {
                                            openAppSystemSettings()
                                        }
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.yellow)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.ultraThinMaterial, in: Capsule())
                                .transition(.move(edge: .top).combined(with: .opacity))
                            }

                            Spacer()

                            // 焦段倍率切换（1× / 1.5× / 2×）+ 变焦超分采样一键开关 + 现场微调复位
                            HStack(spacing: 8) {
                                focalZoomBar

                                superSamplingToggleButton

                                if hasAnyLiveAdjustment {
                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        resetAllLiveAdjustments()
                                    } label: {
                                        Label("复位", systemImage: "arrow.counterclockwise")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(.white.opacity(0.9))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 5)
                                            .background(.black.opacity(0.55), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                                }
                            }
                            .padding(.bottom, 10)
                        }
                        .padding(.top, 10)

                        Color.black
                            .opacity(shutterFlashOpacity)
                            .allowsHitTesting(false)
                    }
                    .frame(width: viewfinderWidth, height: viewfinderHeight)
                    .clipped()
                    .contentShape(Rectangle())
                    .gesture(
                        LongPressGesture(minimumDuration: 0.25, maximumDistance: 24)
                            .sequenced(before: DragGesture(minimumDistance: 0))
                            .onChanged { value in
                                switch value {
                                case .second(true, _):
                                    if !camera.isHoldingOriginalBypass {
                                        withAnimation(.easeInOut(duration: 0.14)) {
                                            camera.isHoldingOriginalBypass = true
                                        }
                                        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                                    }
                                default:
                                    break
                                }
                            }
                            .onEnded { _ in
                                if camera.isHoldingOriginalBypass {
                                    withAnimation(.easeInOut(duration: 0.14)) {
                                        camera.isHoldingOriginalBypass = false
                                    }
                                }
                            }
                    )
                    .simultaneousGesture(
                        SpatialTapGesture()
                            .onEnded { value in
                                guard !camera.isHoldingOriginalBypass else { return }
                                triggerTapToFocus(
                                    at: value.location,
                                    in: CGSize(width: viewfinderWidth, height: viewfinderHeight)
                                )
                            }
                    )

                    Spacer(minLength: 6)

                    // 3. 第一级主操控区：画面亮度、色彩与常见影调参数直调（取代原来的预设条）
                    primaryBrightnessColorDeck
                        .padding(.bottom, 10)

                    // 4. 底部快门区
                    bottomShutterDeck
                        .padding(.horizontal, 28)
                        .padding(.bottom, max(10, proxy.safeAreaInsets.bottom > 0 ? 6 : 16))
                }
            }
            .animation(.snappy(duration: 0.2), value: camera.saveFeedbackMessage)
            .animation(.snappy(duration: 0.2), value: hasAnyLiveAdjustment)
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .sensoryFeedback(.selection, trigger: selectedControl)
        .sensoryFeedback(.selection, trigger: camera.presetStore.activePresetID)
        .sensoryFeedback(.selection, trigger: camera.captureConfig.formatMode)
        .sensoryFeedback(.selection, trigger: camera.captureConfig.superSamplingZoomEnabled)
        .sensoryFeedback(.selection, trigger: camera.currentZoomFactor)
        .onAppear {
            camera.requestPermissionsAndStart()
        }
        .onDisappear {
            camera.stopSession()
        }
        .onChange(of: scenePhase) { _, newPhase in
            // 注意：二级预设半屏抽屉不暂停摄像头，便于边切换预设边实时观看取景画面
            let shouldPause = (newPhase != .active) || isShowingGallery || isShowingPhotoLab
            camera.setSessionPaused(shouldPause)
        }
        .onChange(of: isShowingGallery) { _, showing in
            camera.setSessionPaused(showing || isShowingPhotoLab || scenePhase != .active)
            if !showing {
                camera.refreshLatestCapturePreviewFromStore()
            }
        }
        .onChange(of: isShowingPhotoLab) { _, showing in
            camera.setSessionPaused(showing || isShowingGallery || scenePhase != .active)
        }
        // 二级菜单：胶片预设半屏选择抽屉（支持实时看景切换）
        .sheet(isPresented: $isShowingPresetSheet) {
            PresetPickerSheet(
                presetStore: camera.presetStore,
                onOpenFullPhotoLab: {
                    isShowingPhotoLab = true
                },
                onQuickSaveLivePreset: {
                    prepareQuickSaveAlert()
                }
            )
            .presentationDetents([.fraction(0.48), .large])
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.48)))
        }
        .fullScreenCover(isPresented: $isShowingGallery) {
            PhotoGalleryView(
                captureStore: camera.captureStore,
                presetStore: camera.presetStore,
                renderPipeline: camera.renderPipeline
            )
        }
        .fullScreenCover(isPresented: $isShowingPhotoLab) {
            PhotoLabEditorView(
                presetStore: camera.presetStore,
                renderPipeline: camera.renderPipeline,
                initialMasterImage: camera.lastMasterCGImage,
                initialReferenceFilename: camera.lastCaptureFilename,
                initialRecipeOverride: camera.presetStore.hasLiveRecipeModifications ? camera.presetStore.liveRecipe : nil,
                initialPresetTitleOverride: camera.presetStore.hasLiveRecipeModifications ? camera.presetStore.activePreset.name : nil
            )
        }
        .alert("保存当前现场参数为直出预设", isPresented: $isShowingQuickSaveAlert) {
            TextField("预设名称（如：晴天暖调直出）", text: $quickSavePresetName)
            Button("取消", role: .cancel) {}
            Button("保存并启用") {
                commitQuickSaveLivePreset()
            }
        } message: {
            Text("保存后将烘焙为 Display P3 33³ 3D LUT 并设为当前直出预设。")
        }
    }

    // MARK: - 1. 顶部常见拍摄参数栏 + 二级预设菜单按钮
    private var topCommonParametersBar: some View {
        HStack(spacing: 12) {
            // 闪光灯
            Button {
                camera.cycleFlashMode()
            } label: {
                Image(systemName: flashSymbolName)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(camera.flashMode == .off ? Color.white.opacity(0.78) : Color.yellow)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("闪光灯")

            // 拍摄格式（HEIF / ProRAW / Bayer RAW）
            Menu {
                Section("照片采集格式") {
                    ForEach(CaptureFormatMode.allCases, id: \.self) { mode in
                        let supported = isFormatSupported(mode)
                        Button {
                            camera.setCaptureFormat(mode)
                        } label: {
                            HStack {
                                Text(supported ? mode.displayTitle : "\(mode.shortBadge)（当前机型不支持）")
                                if camera.captureConfig.formatMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                        .disabled(!supported)
                    }
                }
            } label: {
                Text(camera.captureConfig.formatMode.shortBadge)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(camera.captureConfig.formatMode == .heif ? Color.white.opacity(0.85) : Color.yellow)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(
                        camera.captureConfig.formatMode == .heif ? Color.white.opacity(0.14) : Color.yellow.opacity(0.18),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
            }
            .accessibilityLabel("照片采集格式")

            Spacer(minLength: 4)

            // 二级预设菜单入口胶囊（预设选择退居二级，点击展开半屏预设列表）
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                isShowingPresetSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.yellow)

                    Text(activePresetDisplayLabel)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if camera.presetStore.hasLiveRecipeModifications {
                        Circle()
                            .fill(Color.yellow)
                            .frame(width: 5, height: 5)
                    }

                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.65))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开二级预设选择菜单")

            Spacer(minLength: 4)

            // 九宫格构图辅助一键开关
            Button {
                showGrid.toggle()
            } label: {
                Image(systemName: "grid")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(showGrid ? Color.yellow : Color.white.opacity(0.72))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showGrid ? "隐藏九宫格" : "显示九宫格")

            // 更多常见设置（画质优先级、取景防抖、硬件遥测）
            Menu {
                Section("变焦超分采样（1.5× / 2×）") {
                    Button {
                        camera.toggleSuperSamplingZoom()
                    } label: {
                        HStack {
                            Text("开启变焦超分采样")
                            if camera.captureConfig.superSamplingZoomEnabled {
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    ForEach(SuperSamplingOutputMode.allCases, id: \.self) { mode in
                        Button {
                            camera.setSuperSamplingOutputMode(mode)
                        } label: {
                            HStack {
                                Text(mode.displayTitle)
                                if camera.captureConfig.superSamplingOutputMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                        .disabled(!camera.captureConfig.superSamplingZoomEnabled)
                    }
                }

                Section("拍摄画质优先级") {
                    ForEach(PhotoQualityMode.allCases, id: \.self) { mode in
                        Button {
                            camera.setPhotoQuality(mode)
                        } label: {
                            HStack {
                                Text(mode.displayTitle)
                                if camera.captureConfig.qualityMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                Section("取景器视频流防抖") {
                    ForEach(ViewfinderStabilizationMode.allCases, id: \.self) { mode in
                        Button {
                            camera.setViewfinderStabilization(mode)
                        } label: {
                            HStack {
                                Text(mode.displayTitle)
                                if camera.captureConfig.viewfinderStabilization == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                Section("元数据与位置信息") {
                    Button {
                        camera.toggleEmbedLocationMetadata()
                    } label: {
                        HStack {
                            Text("写入拍摄位置（EXIF GPS）")
                            if camera.captureConfig.embedLocationMetadata {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }

                Section("预设与调色") {
                    Button {
                        isShowingPresetSheet = true
                    } label: {
                        Label("切换胶片预设…", systemImage: "film.stack")
                    }

                    Button {
                        isShowingPhotoLab = true
                    } label: {
                        Label("打开专业调色台…", systemImage: "slider.horizontal.3")
                    }
                }

                Section("管线与硬件遥测") {
                    Text("色域: \(camera.telemetry.activeColorSpaceDescription)")
                    Text("传感器分辨率: \(camera.telemetry.activePhotoResolutionDescription)")
                    Text("48MP / 原生 2×: \(camera.telemetry.supports48MPSensor ? "48MP✓" : "12MP") · \(camera.telemetry.supportsHardware2xNative ? "2×原生✓" : (camera.telemetry.supportsMetalFXSuperRes ? "MetalFX✓" : "软件"))")
                    Text("变焦管线: \(camera.telemetry.activeZoomStrategyDescription)")
                    Text("最近采样: \(camera.telemetry.lastCapturedDimensionsDescription)")
                    Text("地理位置: \(camera.telemetry.locationStatusDescription)")
                    Text("硬件 OIS: \(camera.telemetry.lastPhotoOISStatusDescription)")
                    Text("相册权限: \(camera.photoLibraryAuthorized ? "已授权" : "未授权")")
                    if camera.captureConfig.embedLocationMetadata && !camera.locationAuthorized {
                        Button {
                            openAppSystemSettings()
                        } label: {
                            Label("前往设置开启定位权限", systemImage: "location")
                        }
                    }
                    if !camera.photoLibraryAuthorized {
                        Button {
                            openAppSystemSettings()
                        } label: {
                            Label("前往设置开启相册权限", systemImage: "gear")
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 28, height: 28)
            }
            .accessibilityLabel("更多拍摄设置")
        }
    }

    private var activePresetDisplayLabel: String {
        camera.presetStore.activePreset.name
    }

    // MARK: - 2. 焦段倍率切换胶囊与超分采样一键开关
    private var focalZoomBar: some View {
        HStack(spacing: 4) {
            ForEach(camera.availableZoomOptions) { opt in
                let isSelected = abs(camera.currentZoomFactor - opt.zoomFactor) < 0.08
                Button {
                    camera.setZoomFactor(opt.zoomFactor)
                } label: {
                    Text(opt.label)
                        .font(.system(size: 11, weight: isSelected ? .bold : .medium, design: .rounded))
                        .foregroundStyle(isSelected ? Color.yellow : Color.white.opacity(0.88))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            isSelected ? Color.white.opacity(0.18) : Color.clear,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(.black.opacity(0.50), in: Capsule())
    }

    private var superSamplingToggleButton: some View {
        let enabled = camera.captureConfig.superSamplingZoomEnabled
        let activelyEngaged = enabled && camera.currentZoomFactor > 1.02
        let foregroundColor: Color = activelyEngaged
            ? Color.yellow
            : (enabled ? Color.white.opacity(0.92) : Color.white.opacity(0.48))
        let backgroundColor: Color = activelyEngaged
            ? Color.yellow.opacity(0.20)
            : Color.black.opacity(0.52)
        let borderColor: Color = activelyEngaged
            ? Color.yellow.opacity(0.65)
            : (enabled ? Color.white.opacity(0.26) : Color.white.opacity(0.12))

        return Button {
            camera.toggleSuperSamplingZoom()
        } label: {
            HStack(spacing: 3.5) {
                Image(systemName: enabled ? "sparkles" : "circle.slash")
                    .font(.system(size: 10, weight: .semibold))
                Text("超采")
                    .font(.system(size: 11, weight: enabled ? .bold : .medium, design: .rounded))
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(backgroundColor, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(enabled ? "变焦超分采样已开启，轻点关闭" : "变焦超分采样已关闭，轻点开启")
    }

    // MARK: - 3. 第一级主操控区：画面亮度、色彩与常见影调实时直调
    private var primaryBrightnessColorDeck: some View {
        VStack(spacing: 8) {
            // 第一排：亮度 / 色温 / 饱和 / 对比 / 高光 / 暗部 / 色调 参数选择器
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(PrimaryCameraControl.allCases) { control in
                        let isSelected = (selectedControl == control)
                        let modified = isControlModified(control)

                        Button {
                            withAnimation(.snappy(duration: 0.18)) {
                                selectedControl = control
                            }
                        } label: {
                            VStack(spacing: 3) {
                                ZStack(alignment: .topTrailing) {
                                    Image(systemName: control.symbol)
                                        .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? Color.yellow : (modified ? .white : .white.opacity(0.62)))
                                        .frame(width: 28, height: 22)

                                    if modified {
                                        Circle()
                                            .fill(Color.yellow)
                                            .frame(width: 5, height: 5)
                                            .offset(x: 2, y: -1)
                                    }
                                }

                                Text(control.rawValue)
                                    .font(.system(size: 10, weight: isSelected ? .bold : .medium))
                                    .foregroundStyle(isSelected ? Color.yellow : (modified ? .white.opacity(0.92) : .white.opacity(0.58)))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                isSelected ? Color.white.opacity(0.13) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }

            // 第二排：高精度直调滑轨 + 实时数值读数（点击读数单项复位）+ 白平衡「自动」按钮 / 一键存预设
            HStack(spacing: 10) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    resetSingleControl(selectedControl)
                } label: {
                    Text(formattedValue(for: selectedControl))
                        .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(isControlModified(selectedControl) ? Color.yellow : Color.white.opacity(0.72))
                        .frame(width: 56, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("轻点复位\(selectedControl.rawValue)")

                PrecisionRulerSlider(
                    value: binding(for: selectedControl),
                    range: range(for: selectedControl),
                    baseline: baselineValue(for: selectedControl),
                    accentGradient: accentGradient(for: selectedControl)
                )

                if selectedControl == .temperature || selectedControl == .tint {
                    // 硬件白平衡「自动 (AWB)」快捷开关
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        if camera.isAutoWhiteBalance {
                            camera.setManualWhiteBalance(
                                temperature: camera.whiteBalanceTemperature,
                                tint: camera.whiteBalanceTint
                            )
                        } else {
                            camera.setAutoWhiteBalance()
                        }
                    } label: {
                        Text("自动")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(camera.isAutoWhiteBalance ? .black : .white.opacity(0.88))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                camera.isAutoWhiteBalance ? Color.yellow : Color.white.opacity(0.16),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(camera.isAutoWhiteBalance ? "自动白平衡已开启" : "切换为自动白平衡")
                } else if camera.presetStore.hasLiveRecipeModifications {
                    Button {
                        prepareQuickSaveAlert()
                    } label: {
                        Text("存预设")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.yellow, in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(selectedControl.rawValue)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                        .frame(width: 34, alignment: .trailing)
                }
            }
            .padding(.horizontal, 18)
            .frame(height: 32)
        }
    }

    // MARK: - 4. 底部快门区
    private var bottomShutterDeck: some View {
        HStack {
            // 左侧：相册缩略图入口
            ZStack {
                if let thumb = camera.lastGradedThumbnail {
                    Button {
                        isShowingGallery = true
                    } label: {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(.white.opacity(0.25), lineWidth: 0.6)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("打开相册全屏查看已拍照片")
                } else {
                    Button {
                        isShowingGallery = true
                    } label: {
                        Image(systemName: "photo.on.rectangle")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: 48, height: 48)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("打开相机胶卷")
                }

                if camera.developingPhotoCount > 0 {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.75)
                        .frame(width: 48, height: 48)
                        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .allowsHitTesting(false)
                }
            }

            Spacer()

            // 中央：双层同心圆物理快门按钮
            Button {
                triggerShutter()
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(Color.white, lineWidth: 3.5)
                        .frame(width: 72, height: 72)

                    Circle()
                        .fill(Color.white)
                        .frame(width: 60, height: 60)
                        .scaleEffect(camera.isCapturingPhoto ? 0.86 : 1.0)
                        .animation(.spring(duration: 0.18, bounce: 0.25), value: camera.isCapturingPhoto)
                }
            }
            .buttonStyle(.plain)
            .disabled(!camera.isSessionRunning || camera.isCapturingPhoto)
            .opacity(camera.isSessionRunning ? 1.0 : 0.45)
            .accessibilityLabel("拍照")

            Spacer()

            // 右侧：打开专业调色台（高级色彩与导出 .cube）
            Button {
                isShowingPhotoLab = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(camera.presetStore.hasLiveRecipeModifications ? Color.yellow : .white)
                    .frame(width: 48, height: 48)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开专业调色台")
        }
    }

    // MARK: - 一级参数读写、范围与复位映射
    private func binding(for control: PrimaryCameraControl) -> Binding<Float> {
        switch control {
        case .brightness:
            return Binding(
                get: { camera.exposureBias },
                set: { camera.setExposureBias($0) }
            )
        case .whitePoint:
            return Binding(
                get: { camera.presetStore.liveRecipe.whitePoint },
                set: { val in camera.presetStore.updateLiveRecipe { $0.whitePoint = val } }
            )
        case .blackPoint:
            return Binding(
                get: { camera.presetStore.liveRecipe.blackFloorLift },
                set: { val in camera.presetStore.updateLiveRecipe { $0.blackFloorLift = val } }
            )
        case .highlights:
            return Binding(
                get: { camera.presetStore.liveRecipe.highlightRollOff },
                set: { val in camera.presetStore.updateLiveRecipe { $0.highlightRollOff = val } }
            )
        case .shadows:
            return Binding(
                get: { camera.presetStore.liveRecipe.shadowToe },
                set: { val in camera.presetStore.updateLiveRecipe { $0.shadowToe = val } }
            )
        case .contrast:
            return Binding(
                get: { camera.presetStore.liveRecipe.contrast },
                set: { val in camera.presetStore.updateLiveRecipe { $0.contrast = val } }
            )
        case .temperature:
            return Binding(
                get: { camera.whiteBalanceTemperature },
                set: { kelvin in camera.setManualWhiteBalance(temperature: kelvin) }
            )
        case .tint:
            return Binding(
                get: { camera.whiteBalanceTint },
                set: { tint in camera.setManualWhiteBalance(tint: tint) }
            )
        case .saturation:
            return Binding(
                get: { camera.presetStore.liveRecipe.baseSaturation },
                set: { val in camera.presetStore.updateLiveRecipe { $0.baseSaturation = val } }
            )
        }
    }

    private func range(for control: PrimaryCameraControl) -> ClosedRange<Float> {
        switch control {
        case .brightness:  return camera.minExposureBias...camera.maxExposureBias
        case .whitePoint:  return -0.25...0.25
        case .blackPoint:  return -0.12...0.12
        case .highlights:  return 0.00...0.85
        case .shadows:     return -0.45...0.50
        case .contrast:    return -0.60...0.85
        case .temperature: return 2500.0...8500.0
        case .tint:        return -100.0...100.0
        case .saturation:  return 0.20...1.40
        }
    }

    private func baselineValue(for control: PrimaryCameraControl) -> Float {
        let base = camera.presetStore.activePreset.recipe
        switch control {
        case .brightness:  return 0.0
        case .whitePoint:  return base.whitePoint
        case .blackPoint:  return base.blackFloorLift
        case .highlights:  return base.highlightRollOff
        case .shadows:     return base.shadowToe
        case .contrast:    return base.contrast
        case .temperature: return 5200.0
        case .tint:        return 0.0
        case .saturation:  return base.baseSaturation
        }
    }

    private func currentValue(for control: PrimaryCameraControl) -> Float {
        let live = camera.presetStore.liveRecipe
        switch control {
        case .brightness:  return camera.exposureBias
        case .whitePoint:  return live.whitePoint
        case .blackPoint:  return live.blackFloorLift
        case .highlights:  return live.highlightRollOff
        case .shadows:     return live.shadowToe
        case .contrast:    return live.contrast
        case .temperature: return camera.whiteBalanceTemperature
        case .tint:        return camera.whiteBalanceTint
        case .saturation:  return live.baseSaturation
        }
    }

    private func isControlModified(_ control: PrimaryCameraControl) -> Bool {
        switch control {
        case .temperature, .tint:
            return !camera.isAutoWhiteBalance
        case .blackPoint, .whitePoint:
            return abs(currentValue(for: control) - baselineValue(for: control)) > 0.004
        default:
            return abs(currentValue(for: control) - baselineValue(for: control)) > 0.015
        }
    }

    private func formattedValue(for control: PrimaryCameraControl) -> String {
        let v = currentValue(for: control)
        switch control {
        case .brightness:
            return String(format: "%+.1f EV", v)
        case .whitePoint:
            return String(format: "%+.0f", (v / 0.25) * 100.0)
        case .blackPoint:
            return String(format: "%+.0f", (v / 0.12) * 100.0)
        case .temperature:
            let roundedK = Int((v / 50.0).rounded() * 50.0)
            return camera.isAutoWhiteBalance ? "A \(roundedK)K" : "\(roundedK)K"
        case .tint:
            return camera.isAutoWhiteBalance ? String(format: "A %+.0f", v) : String(format: "%+.0f", v)
        case .saturation:
            return String(format: "%.0f%%", v * 100.0)
        case .contrast, .shadows:
            return String(format: "%+.0f", v * 100.0)
        case .highlights:
            return String(format: "%.0f", v * 100.0)
        }
    }

    private func accentGradient(for control: PrimaryCameraControl) -> [Color] {
        switch control {
        case .temperature:
            return [Color(red: 0.35, green: 0.65, blue: 1.0), Color.white.opacity(0.6), Color(red: 1.0, green: 0.72, blue: 0.30)]
        case .tint:
            return [Color(red: 0.32, green: 0.85, blue: 0.58), Color.white.opacity(0.6), Color(red: 0.96, green: 0.44, blue: 0.82)]
        default:
            return [Color.white.opacity(0.28), Color.yellow]
        }
    }

    private func resetSingleControl(_ control: PrimaryCameraControl) {
        let base = baselineValue(for: control)
        switch control {
        case .brightness:
            camera.setExposureBias(0.0)
        case .whitePoint:
            camera.presetStore.updateLiveRecipe { $0.whitePoint = base }
        case .blackPoint:
            camera.presetStore.updateLiveRecipe { $0.blackFloorLift = base }
        case .highlights:
            camera.presetStore.updateLiveRecipe { $0.highlightRollOff = base }
        case .shadows:
            camera.presetStore.updateLiveRecipe { $0.shadowToe = base }
        case .contrast:
            camera.presetStore.updateLiveRecipe { $0.contrast = base }
        case .temperature, .tint:
            camera.setAutoWhiteBalance()
        case .saturation:
            camera.presetStore.updateLiveRecipe { $0.baseSaturation = base }
        }
    }

    private func resetAllLiveAdjustments() {
        camera.setExposureBias(0.0)
        camera.setAutoWhiteBalance()
        camera.presetStore.resetLiveRecipeToActivePreset()
    }

    private func prepareQuickSaveAlert() {
        let active = camera.presetStore.activePreset
        if active.id == BuiltinPresets.neutralID {
            quickSavePresetName = "自定义直出 \(camera.presetStore.userPresets.count + 1)"
        } else {
            quickSavePresetName = active.isBuiltIn ? "\(active.name) 自调" : "\(active.name) 新版"
        }
        isShowingQuickSaveAlert = true
    }

    private func commitQuickSaveLivePreset() {
        let recipeToSave = camera.presetStore.liveRecipe
        do {
            _ = try camera.presetStore.saveUserPresetFromPhotoGrade(
                name: quickSavePresetName,
                subtitle: "一级面板现场调色直出预设",
                recipe: recipeToSave,
                referencePhotoFilename: camera.lastCaptureFilename,
                existingPresetID: nil,
                activateImmediatelyForSOOC: true
            )
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private var flashSymbolName: String {
        switch camera.flashMode {
        case .off: return "bolt.slash"
        case .auto: return "bolt.badge.automatic"
        case .on: return "bolt.fill"
        @unknown default: return "bolt.slash"
        }
    }

    private func isFormatSupported(_ mode: CaptureFormatMode) -> Bool {
        switch mode {
        case .heif: return true
        case .proRAW: return camera.telemetry.supportsProRAW
        case .bayerRAW: return camera.telemetry.supportsBayerRAW
        }
    }

    private func triggerShutter() {
        guard camera.isSessionRunning, !camera.isCapturingPhoto else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.easeOut(duration: 0.06)) {
            shutterFlashOpacity = 0.55
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            withAnimation(.easeIn(duration: 0.14)) {
                shutterFlashOpacity = 0.0
            }
        }
        camera.capturePhoto()
    }

    private func triggerTapToFocus(at point: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        focusReticlePoint = point
        let token = UUID()
        focusAnimationID = token

        let norm = CGPoint(x: point.x / size.width, y: point.y / size.height)
        camera.focusAndExpose(at: norm)

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1150))
            if focusAnimationID == token {
                withAnimation(.easeOut(duration: 0.25)) {
                    focusReticlePoint = nil
                }
            }
        }
    }

    private func openAppSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

/// 类似苹果相机 / 徕卡相机的精密刻度标尺滑轨（带基准零点小圆点与丝滑拖动响应）
private struct PrecisionRulerSlider: View {
    @Binding var value: Float
    let range: ClosedRange<Float>
    let baseline: Float
    let accentGradient: [Color]

    private let tickCount = 25

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let span = max(1e-5, range.upperBound - range.lowerBound)
            let normVal = CGFloat(min(1, max(0, (value - range.lowerBound) / span)))
            let normBase = CGFloat(min(1, max(0, (baseline - range.lowerBound) / span)))
            let thumbX = normVal * width
            let baseX = normBase * width

            ZStack(alignment: .leading) {
                // 刻度线背景
                HStack(spacing: 0) {
                    ForEach(0..<tickCount, id: \.self) { idx in
                        let isMajor = (idx % 6 == 0)
                        Rectangle()
                            .fill(Color.white.opacity(isMajor ? 0.42 : 0.18))
                            .frame(width: 1, height: isMajor ? 12 : 7)
                        if idx < tickCount - 1 {
                            Spacer(minLength: 0)
                        }
                    }
                }

                // 细轨道底色
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: accentGradient.count > 2 ? accentGradient : [Color.white.opacity(0.22), Color.white.opacity(0.22)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(height: 2.5)
                    .opacity(accentGradient.count > 2 ? 0.65 : 1.0)

                // 从基准值到当前值的黄色高亮段
                let fillStart = min(baseX, thumbX)
                let fillWidth = max(0, abs(thumbX - baseX))
                Capsule()
                    .fill(Color.yellow)
                    .frame(width: fillWidth, height: 3)
                    .offset(x: fillStart)

                // 预设基准刻度圆点
                Circle()
                    .fill(Color.white.opacity(0.75))
                    .frame(width: 5, height: 5)
                    .position(x: baseX, y: geo.size.height * 0.5)

                // 滑块指针
                Circle()
                    .fill(Color.white)
                    .frame(width: 18, height: 18)
                    .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                    .overlay(Circle().strokeBorder(Color.yellow, lineWidth: 1.5))
                    .position(x: min(width - 9, max(9, thumbX)), y: geo.size.height * 0.5)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let clampedX = min(width, max(0, drag.location.x))
                        let ratio = Float(clampedX / width)
                        var nextVal = range.lowerBound + ratio * span
                        // 靠近基准值时轻微吸附，方便单指归位
                        if abs(nextVal - baseline) < span * 0.018 {
                            nextVal = baseline
                        }
                        value = nextVal
                    }
            )
        }
        .frame(height: 28)
    }
}

/// iOS 17.2+ 官方 `AVCaptureEventInteraction` 物理音量键快门桥接
private struct HardwareShutterListenerView: UIViewRepresentable {
    let onShutter: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onShutter: onShutter)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        if #available(iOS 17.2, *) {
            let interaction = AVCaptureEventInteraction { event in
                if event.phase == .ended {
                    context.coordinator.onShutter()
                }
            }
            view.addInteraction(interaction)
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onShutter = onShutter
    }

    final class Coordinator {
        var onShutter: () -> Void
        init(onShutter: @escaping () -> Void) {
            self.onShutter = onShutter
        }
    }
}

private struct NativeFocusReticle: View {
    @State private var appeared = false

    var body: some View {
        ZStack {
            Rectangle()
                .strokeBorder(Color.yellow, lineWidth: 1.2)
                .frame(width: 72, height: 72)

            VStack {
                Rectangle().fill(Color.yellow).frame(width: 1.2, height: 6)
                Spacer()
                Rectangle().fill(Color.yellow).frame(width: 1.2, height: 6)
            }
            .frame(width: 72, height: 72)

            HStack {
                Rectangle().fill(Color.yellow).frame(width: 6, height: 1.2)
                Spacer()
                Rectangle().fill(Color.yellow).frame(width: 6, height: 1.2)
            }
            .frame(width: 72, height: 72)
        }
        .scaleEffect(appeared ? 1.0 : 1.32)
        .opacity(appeared ? 0.95 : 0.4)
        .onAppear {
            withAnimation(.spring(duration: 0.24, bounce: 0.2)) {
                appeared = true
            }
        }
    }
}

private struct RuleOfThirdsHairlineGrid: View {
    var body: some View {
        GeometryReader { geo in
            Path { path in
                let w = geo.size.width
                let h = geo.size.height
                for i in 1...2 {
                    let x = w * CGFloat(i) / 3.0
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: h))

                    let y = h * CGFloat(i) / 3.0
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: w, y: y))
                }
            }
            .stroke(Color.white.opacity(0.28), lineWidth: 0.5)
        }
    }
}
#endif
