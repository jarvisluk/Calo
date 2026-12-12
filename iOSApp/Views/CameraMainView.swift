#if os(iOS)
import SwiftUI
import AVFoundation
import AVKit
import UIKit
import simd
import GRFilmCore

/// 主界面第一级直调参数项（统一单排圆环拨盘：亮度 / 白点 / 黑点 / 高光 / 暗部 / 对比 / 饱和 / 白平衡 / 分离）
private enum PrimaryCameraControl: String, CaseIterable, Identifiable {
    case brightness   = "亮度"
    case whitePoint   = "白点"
    case blackPoint   = "黑点"
    case highlights   = "高光"
    case shadows      = "暗部"
    case contrast     = "对比"
    case saturation   = "饱和"
    case whiteBalance = "白平衡"
    case splitToning  = "分离"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .brightness:   return "sun.max"
        case .whitePoint:   return "circle.fill"
        case .blackPoint:   return "circle.bottomhalf.filled"
        case .highlights:   return "sun.haze"
        case .shadows:      return "moon"
        case .contrast:     return "circle.lefthalf.filled"
        case .saturation:   return "drop.halffull"
        case .whiteBalance: return "square.grid.3x3"
        case .splitToning:  return "circle.hexagongrid"
        }
    }

    var usesTwoDimensionalPanel: Bool {
        self == .whiteBalance || self == .splitToning
    }
}

/// 原生苹果风格拍摄主界面：
/// - 顶部纯黑极简居中图标栏（闪光灯 / 格式 / 实时 EV / 九宫格 / 更多设置与超采·GPS·遥测）
/// - 无遮挡 4:3 取景窗：底层取景手势与上层 HUD 严格分层（点按对焦 + 上下拖动小太阳快调曝光 + 双指捏合无极变焦 + 长按原片对比）
/// - 焦段区支持 1× / 1.5× / 2× 快捷切档、单手横拖无极变焦刻度尺与 48MP 超分采样一键开关
/// - 下方纯黑两段式操控：统一一级参数圆环拨盘 + 双击复位精密标尺 -> 单行三列原生快门甲板（圆形相册 | 双环物理快门 | 二级胶片预设）
public struct CameraMainView: View {
    @Environment(\.scenePhase) private var scenePhase

    @Bindable var camera: CameraSessionManager

    @ScaledMetric(relativeTo: .subheadline) private var topBarMinHeight: CGFloat = 44
    @ScaledMetric(relativeTo: .body) private var lowerDeckReserve: CGFloat = 224
    @ScaledMetric(relativeTo: .subheadline) private var valueReadoutMinWidth: CGFloat = 62
    @ScaledMetric(relativeTo: .title3) private var galleryThumbSize: CGFloat = 48
    @ScaledMetric(relativeTo: .body) private var shutterOuterSize: CGFloat = 74
    @ScaledMetric(relativeTo: .body) private var shutterInnerSize: CGFloat = 60
    @ScaledMetric(relativeTo: .body) private var wbPadHeight: CGFloat = 136
    @ScaledMetric(relativeTo: .body) private var splitWheelDiameter: CGFloat = 104

    @State private var selectedControl: PrimaryCameraControl = .brightness
    @State private var isTwoDPanelExpanded: Bool = false
    @State private var isShowingPresetSheet = false
    @State private var isShowingGallery = false
    @State private var isShowingPhotoLabFromPresets = false
    @State private var isShowingQuickSaveAlert = false
    @State private var quickSavePresetName = ""

    @State private var showGrid = false
    @State private var focusReticlePoint: CGPoint?
    @State private var focusAnimationID = UUID()
    @State private var focusDismissTask: Task<Void, Never>?
    @State private var isDraggingViewfinderExposure: Bool = false
    @State private var dragStartExposureBias: Float = 0.0
    @State private var lastExposureTickBucket: Int = 0
    @State private var snappedExposureZero: Bool = true
    @State private var isPinchingZoom: Bool = false
    @State private var pinchStartZoomFactor: CGFloat = 1.0
    @State private var lastPinchLogBucket: Int = 0
    @State private var lastPinchDetentAnchor: CGFloat?
    @State private var isZoomRulerVisible: Bool = false
    @State private var isDraggingZoomBar: Bool = false
    @State private var zoomBarDragStartZoom: CGFloat = 1.0
    @State private var zoomRulerDismissTask: Task<Void, Never>?
    @State private var shutterFlashOpacity: Double = 0.0

    public init(camera: CameraSessionManager) {
        self.camera = camera
    }

    private var hasAnyLiveAdjustment: Bool {
        abs(camera.exposureBias) >= 0.05
            || !camera.isAutoWhiteBalance
            || camera.presetStore.hasLiveRecipeModifications
    }

    private var hasNonNeutralPreset: Bool {
        !camera.presetStore.isUsingNeutralBaseline
    }

    public var body: some View {
        GeometryReader { proxy in
            let viewfinderWidth = proxy.size.width
            let resolvedTopBarHeight = min(52, max(44, topBarMinHeight))
            let clampedReserve = min(proxy.size.height * 0.44, max(218, lowerDeckReserve))
            let maxAvailableVFHeight = max(240, proxy.size.height - resolvedTopBarHeight - clampedReserve)
            let viewfinderHeight = min(viewfinderWidth * (4.0 / 3.0), maxAvailableVFHeight)
            let viewfinderSize = CGSize(width: viewfinderWidth, height: viewfinderHeight)

            ZStack {
                Color.black.ignoresSafeArea()

                HardwareShutterListenerView {
                    triggerShutter()
                }
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)

                VStack(spacing: 0) {
                    // 1. 顶部纯黑极简工具栏（每项均满足 iOS HIG 44pt 最小热区高度）
                    appleTopBar
                        .frame(minHeight: resolvedTopBarHeight)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 4)

                    // 2. 无遮挡 4:3 Display P3 实时取景窗（底层画面手势与上层 HUD 按钮严格分层，绝不互相拦截）
                    ZStack {
                        // Layer 0：画面渲染与取景手势捕获层（位于焦段按钮与悬浮面板之下）
                        ZStack {
                            Color.black

                            if camera.cameraAuthorized {
                                LiveFilteredPreviewView(renderer: camera.previewRenderer)
                            }

                            Color.clear
                                .contentShape(Rectangle())
                                .gesture(
                                    SpatialTapGesture()
                                        .onEnded { value in
                                            guard !camera.isHoldingOriginalBypass,
                                                  !isDraggingViewfinderExposure,
                                                  !isPinchingZoom else { return }
                                            triggerTapToFocus(at: value.location, in: viewfinderSize)
                                        }
                                )
                                .simultaneousGesture(
                                    MagnifyGesture()
                                        .onChanged { value in
                                            handlePinchZoomChanged(value.magnification)
                                        }
                                        .onEnded { _ in
                                            handlePinchZoomEnded()
                                        }
                                )
                                .simultaneousGesture(
                                    DragGesture(minimumDistance: 10)
                                        .onChanged { drag in
                                            guard !isPinchingZoom else { return }
                                            handleViewfinderDragChanged(drag, in: viewfinderSize)
                                        }
                                        .onEnded { _ in
                                            handleViewfinderDragEnded()
                                        }
                                )
                                .simultaneousGesture(
                                    LongPressGesture(minimumDuration: 0.35, maximumDistance: 10)
                                        .sequenced(before: DragGesture(minimumDistance: 0))
                                        .onChanged { value in
                                            guard !isDraggingViewfinderExposure, !isPinchingZoom else { return }
                                            if case .second(true, _) = value {
                                                if !camera.isHoldingOriginalBypass {
                                                    withAnimation(.easeInOut(duration: 0.14)) {
                                                        camera.isHoldingOriginalBypass = true
                                                    }
                                                    Haptics.soft()
                                                }
                                            }
                                        }
                                        .onEnded { _ in
                                            if camera.isHoldingOriginalBypass {
                                                withAnimation(.easeInOut(duration: 0.14)) {
                                                    camera.isHoldingOriginalBypass = false
                                                }
                                                Haptics.tick()
                                            }
                                        }
                                )
                        }

                        // Layer 1：非交互视觉反馈层（权限提示、九宫格、对焦框 + 原生小太阳曝光轨、快门黑闪）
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
                                            Haptics.tap()
                                            openAppSystemSettings()
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.large)
                                        .tint(.appleCameraYellow)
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
                            let sunOnLeft = pt.x > viewfinderWidth - 78
                            NativeFocusExposureReticle(
                                exposureBias: camera.exposureBias,
                                minExposure: camera.minExposureBias,
                                maxExposure: camera.maxExposureBias,
                                isAdjustingExposure: isDraggingViewfinderExposure,
                                sunOnLeft: sunOnLeft
                            )
                            .id(focusAnimationID)
                            .position(
                                x: min(viewfinderWidth - 44, max(44, pt.x)),
                                y: min(viewfinderHeight - 62, max(62, pt.y))
                            )
                            .allowsHitTesting(false)
                        }

                        Color.black
                            .opacity(shutterFlashOpacity)
                            .allowsHitTesting(false)

                        // Layer 2：交互式 HUD 控件层（位于手势层之上，焦段/超采/复位/2D 面板/直方图触控 100% 独立响应）
                        VStack(spacing: 8) {
                            ZStack(alignment: .top) {
                                topViewfinderStatusBadges
                                    .frame(maxWidth: .infinity)

                                if camera.captureConfig.showHistogram {
                                    HStack {
                                        Spacer()
                                        LiveHistogramHUDView(
                                            model: camera.histogramModel,
                                            onToggleMode: {
                                                Haptics.tick()
                                                camera.cycleHistogramMode()
                                            },
                                            onSelectMode: { mode in
                                                Haptics.tick()
                                                camera.setHistogramMode(mode)
                                            },
                                            onHide: {
                                                Haptics.soft()
                                                camera.toggleHistogram()
                                            }
                                        )
                                    }
                                    .padding(.trailing, 10)
                                    .opacity(camera.saveFeedbackMessage != nil ? 0.25 : 1.0)
                                }
                            }

                            Spacer()

                            if isTwoDPanelExpanded && selectedControl == .whiteBalance {
                                floatingWhiteBalanceMatrixPanel
                                    .padding(.horizontal, 14)
                                    .padding(.bottom, 10)
                                    .transition(.move(edge: .bottom).combined(with: .opacity))
                            } else if isTwoDPanelExpanded && selectedControl == .splitToning {
                                floatingSplitToningPanel
                                    .padding(.horizontal, 14)
                                    .padding(.bottom, 10)
                                    .transition(.move(edge: .bottom).combined(with: .opacity))
                            } else {
                                zoomControlSlot
                                    .padding(.bottom, isZoomRulerVisible ? 10 : 12)
                            }
                        }
                        .padding(.top, 10)
                    }
                    .frame(width: viewfinderWidth, height: viewfinderHeight)
                    .clipped()

                    Spacer(minLength: 8)

                    // 3. 下方纯黑区第一段：统一一级参数圆环拨盘 + 双击复位精密刻度标尺
                    applePrimaryControlDeck
                        .padding(.bottom, 10)

                    // 4. 下方纯黑区第二段：单行三列原生快门甲板（圆形相册 | 双环物理快门 | 二级胶片预设）
                    appleBottomShutterDeck
                        .padding(.horizontal, 28)
                        .padding(.bottom, max(6, proxy.safeAreaInsets.bottom > 0 ? 4 : 12))
                }
            }
            // 单屏取景 HUD 跟随系统常规字号缩放（xSmall ~ xxxLarge）；二级预设、相册、调色台保持全范围无障碍缩放
            .dynamicTypeSize(.xSmall ... .xxxLarge)
            .animation(.snappy(duration: 0.2), value: camera.saveFeedbackMessage)
            .animation(.snappy(duration: 0.2), value: hasAnyLiveAdjustment)
            .animation(.snappy(duration: 0.22), value: isTwoDPanelExpanded)
            .animation(.snappy(duration: 0.22), value: isZoomRulerVisible)
            .animation(.snappy(duration: 0.2), value: selectedControl)
        }
        .preferredColorScheme(.dark)
        .tint(.appleCameraYellow)
        .statusBarHidden(true)
        .onAppear {
            camera.requestPermissionsAndStart()
        }
        .onDisappear {
            focusDismissTask?.cancel()
            zoomRulerDismissTask?.cancel()
            camera.stopSession()
        }
        .onChange(of: scenePhase) { _, newPhase in
            let shouldPause = (newPhase != .active) || isShowingGallery || isShowingPhotoLabFromPresets
            camera.setSessionPaused(shouldPause)
        }
        .onChange(of: isShowingGallery) { _, showing in
            camera.setSessionPaused(showing || isShowingPhotoLabFromPresets || scenePhase != .active)
            if !showing {
                camera.refreshLatestCapturePreviewFromStore()
            }
        }
        .onChange(of: isShowingPhotoLabFromPresets) { _, showing in
            camera.setSessionPaused(showing || isShowingGallery || scenePhase != .active)
        }
        .sheet(isPresented: $isShowingPresetSheet) {
            PresetPickerSheet(
                presetStore: camera.presetStore,
                onOpenFullPhotoLab: {
                    isShowingPhotoLabFromPresets = true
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
        .fullScreenCover(isPresented: $isShowingPhotoLabFromPresets) {
            PhotoLabEditorView(
                presetStore: camera.presetStore,
                renderPipeline: camera.renderPipeline,
                initialMasterImage: camera.lastMasterCGImage,
                initialReferenceFilename: camera.lastCaptureFilename,
                initialRecipeOverride: camera.presetStore.hasLiveRecipeModifications ? camera.presetStore.liveRecipe : nil,
                initialPresetTitleOverride: camera.presetStore.hasLiveRecipeModifications ? camera.presetStore.activePreset.name : nil
            )
        }
        .alert("存储为相机直出预设", isPresented: $isShowingQuickSaveAlert) {
            TextField("预设名称（如：晴天暖调直出）", text: $quickSavePresetName)
            Button("取消", role: .cancel) {
                Haptics.tap()
            }
            Button("存储并启用") {
                commitQuickSaveLivePreset()
            }
        } message: {
            Text("保存后将烘焙为 Display P3 33³ 3D LUT 并设为当前直出预设。")
        }
    }

    // MARK: - 1. 顶部纯黑极简工具栏（闪光灯 · 格式 · 48MP/24MP · HDR · EV · 九宫格 · 更多，每项均 ≥ 44pt 高）
    private var appleTopBar: some View {
        let isRaw = camera.captureConfig.formatMode != .heif
        let isEVModified = abs(camera.exposureBias) >= 0.05
        let superSamplingEnabled = camera.captureConfig.superSamplingZoomEnabled
        let hdrMode = camera.captureConfig.hdrMode
        let hdrEnabled = hdrMode.isEnabled

        return HStack(spacing: 0) {
            // 闪光灯
            Button {
                Haptics.tap()
                camera.cycleFlashMode()
            } label: {
                Image(systemName: flashSymbolName)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(camera.flashMode == .off ? .white : Color.appleCameraYellow)
                    .frame(minWidth: 40, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.90))
            .accessibilityLabel("闪光灯")

            Spacer(minLength: 1)

            // 采集格式菜单（HEIF / ProRAW / RAW）
            Menu {
                Section("照片采集格式") {
                    ForEach(CaptureFormatMode.allCases, id: \.self) { mode in
                        let supported = isFormatSupported(mode)
                        Button {
                            Haptics.tap()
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
                    .font(.footnote.weight(.bold))
                    .fontDesign(.rounded)
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(isRaw ? Color.appleCameraYellow : .white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                isRaw ? Color.appleCameraYellow.opacity(0.65) : Color.white.opacity(0.32),
                                lineWidth: 1.0
                            )
                    )
                    .frame(minWidth: 40, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("照片采集格式")

            Spacer(minLength: 1)

            // 变焦超分采样分辨率开关（48MP 超采 / 24MP 标准；轻点即切，长按可切换输出策略）
            Button {
                Haptics.tap()
                camera.toggleSuperSamplingZoom()
            } label: {
                Text(superSamplingEnabled ? "48MP" : "24MP")
                    .font(.footnote.weight(.bold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(superSamplingEnabled ? Color.appleCameraYellow : .white.opacity(0.84))
                    .contentTransition(.identity)
                    .transaction { $0.animation = nil }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                superSamplingEnabled ? Color.appleCameraYellow.opacity(0.65) : Color.white.opacity(0.30),
                                lineWidth: 1.0
                            )
                    )
                    .frame(minWidth: 40, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.90))
            .contextMenu {
                Section("变焦超分采样（48MP / 24MP）") {
                    Button {
                        Haptics.tap()
                        camera.setSuperSamplingZoomEnabled(true)
                    } label: {
                        HStack {
                            Text("48MP 超分采样（开启）")
                            if superSamplingEnabled {
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    Button {
                        Haptics.tap()
                        camera.setSuperSamplingZoomEnabled(false)
                    } label: {
                        HStack {
                            Text("24MP 标准变焦（关闭超采）")
                            if !superSamplingEnabled {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }

                Section("48MP 超采输出模式") {
                    ForEach(SuperSamplingOutputMode.allCases, id: \.self) { mode in
                        Button {
                            Haptics.tap()
                            camera.setSuperSamplingZoomEnabled(true)
                            camera.setSuperSamplingOutputMode(mode)
                        } label: {
                            HStack {
                                Text(mode.displayTitle)
                                if superSamplingEnabled && camera.captureConfig.superSamplingOutputMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }
            .accessibilityLabel(superSamplingEnabled ? "48MP 超分采样已开启，轻点切换至 24MP" : "24MP 标准模式，轻点开启 48MP 超分采样")

            Spacer(minLength: 1)

            // 照片 HDR（自适应增益图）开关（轻点开/关，长按可切换标准/鲜明 HDR 档位）
            Button {
                Haptics.tap()
                camera.togglePhotoHDR()
            } label: {
                Text(hdrEnabled ? hdrMode.shortBadge : "HDR")
                    .font(.footnote.weight(.bold))
                    .fontDesign(.rounded)
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(hdrEnabled ? Color.appleCameraYellow : .white.opacity(0.68))
                    .contentTransition(.identity)
                    .transaction { $0.animation = nil }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                hdrEnabled ? Color.appleCameraYellow.opacity(0.65) : Color.white.opacity(0.28),
                                lineWidth: 1.0
                            )
                    )
                    .frame(minWidth: 40, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.90))
            .contextMenu {
                Section("照片 HDR（ISO 21496-1 自适应增益图）") {
                    ForEach(PhotoHDRMode.allCases, id: \.self) { mode in
                        Button {
                            Haptics.tap()
                            camera.setPhotoHDRMode(mode)
                        } label: {
                            HStack {
                                Text(mode.displayTitle)
                                if camera.captureConfig.hdrMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }
            .accessibilityLabel(hdrEnabled ? "照片 HDR 已开启：\(hdrMode.displayTitle)" : "照片 HDR 已关闭，轻点开启")

            Spacer(minLength: 1)

            // 原生双行 EV 指示器（点击快速切到亮度标尺）
            Button {
                Haptics.tap()
                selectedControl = .brightness
                isTwoDPanelExpanded = false
            } label: {
                VStack(spacing: 0) {
                    Text(String(format: isEVModified ? "%+.1f" : "0.0", camera.exposureBias))
                        .font(.footnote.weight(.bold))
                        .fontDesign(.rounded)
                        .monospacedDigit()
                    Text("EV")
                        .font(.caption2.weight(.semibold))
                        .fontDesign(.rounded)
                        .foregroundStyle(isEVModified ? Color.appleCameraYellow : .white.opacity(0.72))
                }
                .foregroundStyle(isEVModified ? Color.appleCameraYellow : .white)
                .frame(minWidth: 40, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.90))
            .accessibilityLabel("曝光补偿")

            Spacer(minLength: 1)

            // 九宫格开关
            Button {
                Haptics.tap()
                showGrid.toggle()
            } label: {
                Image(systemName: "grid")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(showGrid ? Color.appleCameraYellow : .white)
                    .frame(minWidth: 40, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.90))
            .accessibilityLabel(showGrid ? "隐藏九宫格" : "显示九宫格")

            Spacer(minLength: 1)

            // 更多拍摄设置菜单（HDR / 直方图 / 变焦超采 / 画质 / 防抖 / EXIF GPS / 完整硬件遥测）
            Menu {
                Section("照片 HDR（自适应增益图）") {
                    ForEach(PhotoHDRMode.allCases, id: \.self) { mode in
                        Button {
                            Haptics.tap()
                            camera.setPhotoHDRMode(mode)
                        } label: {
                            HStack {
                                Text(mode.displayTitle)
                                if camera.captureConfig.hdrMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                Section("实时直方图") {
                    Button {
                        Haptics.tap()
                        camera.toggleHistogram()
                    } label: {
                        HStack {
                            Text("显示实时直方图")
                            if camera.captureConfig.showHistogram {
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    ForEach(HistogramDisplayMode.allCases, id: \.self) { mode in
                        Button {
                            Haptics.tap()
                            if !camera.captureConfig.showHistogram {
                                camera.toggleHistogram()
                            }
                            camera.setHistogramMode(mode)
                        } label: {
                            HStack {
                                Text(mode.displayTitle)
                                if camera.captureConfig.showHistogram && camera.captureConfig.histogramMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                Section("变焦超分采样（1.5× / 2×）") {
                    Button {
                        Haptics.tap()
                        camera.toggleSuperSamplingZoom()
                    } label: {
                        HStack {
                            Text("开启 48MP 变焦超分采样")
                            if camera.captureConfig.superSamplingZoomEnabled {
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    ForEach(SuperSamplingOutputMode.allCases, id: \.self) { mode in
                        Button {
                            Haptics.tap()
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
                            Haptics.tap()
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
                            Haptics.tap()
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
                        Haptics.tap()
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

                Section("管线与硬件遥测") {
                    Text("预设: \(camera.presetStore.activePreset.name)")
                    Text("色域: \(camera.telemetry.activeColorSpaceDescription)")
                    Text("HDR 模式: \(camera.telemetry.activeHDRDescription)")
                    Text("最近 HDR: \(camera.telemetry.lastCapturedHDRDescription)")
                    Text("分辨率: \(camera.telemetry.activePhotoResolutionDescription)")
                    Text("48MP / 原生 2×: \(camera.telemetry.supports48MPSensor ? "48MP✓" : "12MP") · \(camera.telemetry.supportsHardware2xNative ? "2×原生✓" : (camera.telemetry.supportsMetalFXSuperRes ? "MetalFX✓" : "软件"))")
                    Text("变焦管线: \(camera.telemetry.activeZoomStrategyDescription)")
                    Text("最近采样: \(camera.telemetry.lastCapturedDimensionsDescription)")
                    Text("地理位置: \(camera.telemetry.locationStatusDescription)")
                    Text("光学防抖: \(camera.telemetry.lastPhotoOISStatusDescription)")
                    Text("相册权限: \(camera.photoLibraryAuthorized ? "已授权" : "未授权")")
                    if camera.captureConfig.embedLocationMetadata && !camera.locationAuthorized {
                        Button {
                            Haptics.tap()
                            openAppSystemSettings()
                        } label: {
                            Label("前往设置开启定位权限", systemImage: "location")
                        }
                    }
                    if !camera.photoLibraryAuthorized {
                        Button {
                            Haptics.tap()
                            openAppSystemSettings()
                        } label: {
                            Label("前往设置开启相册权限", systemImage: "gear")
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.white)
                    .frame(minWidth: 40, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("更多拍摄设置")
        }
    }

    // MARK: - 取景窗顶部轻提示（无玻璃态高对比度暗色承托，避免遮挡与泛白）
    @ViewBuilder
    private var topViewfinderStatusBadges: some View {
        if camera.isHoldingOriginalBypass {
            Text("原片")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .viewfinderScrimSurface(in: Capsule(), opacity: 0.72)
                .transition(.opacity)
        } else if let feedback = camera.saveFeedbackMessage {
            let needsPermissionAction = camera.saveFeedbackIsError && !camera.photoLibraryAuthorized
            HStack(spacing: 8) {
                Image(systemName: camera.saveFeedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(camera.saveFeedbackIsError ? Color.appleCameraYellow : .green)
                Text(feedback)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if needsPermissionAction {
                    Button {
                        Haptics.tap()
                        openAppSystemSettings()
                    } label: {
                        Text("开启")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.appleCameraYellow, in: Capsule())
                    }
                    .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .viewfinderScrimSurface(in: Capsule(), opacity: 0.78)
            .frame(minHeight: 44)
            .transition(.move(edge: .top).combined(with: .opacity))
        } else if hasNonNeutralPreset {
            Button {
                Haptics.tap()
                isShowingPresetSheet = true
            } label: {
                HStack(spacing: 6) {
                    Text(camera.presetStore.activePreset.name)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize()
                    if camera.presetStore.hasLiveRecipeModifications {
                        Circle()
                            .fill(Color.appleCameraYellow)
                            .frame(width: 6, height: 6)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .viewfinderScrimSurface(in: Capsule(), opacity: 0.68)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
            .accessibilityLabel("当前胶片预设 \(camera.presetStore.activePreset.name)，轻点切换")
            .transition(.opacity)
        }
    }

    // MARK: - 2. 持久焦段容器（无玻璃态高对比度暗色胶囊 + 稳定按钮身份防文字消失 + 44pt 触控热区）
    private var zoomControlSlot: some View {
        ZStack {
            if isZoomRulerVisible {
                ContinuousZoomRuler(
                    zoomFactor: camera.currentZoomFactor,
                    minZoom: camera.minZoomFactor,
                    maxZoom: camera.maxZoomFactor,
                    onZoomChange: { factor, animated in
                        camera.setZoomFactor(factor, animated: animated)
                    },
                    onInteractionChanged: { active in
                        if active {
                            zoomRulerDismissTask?.cancel()
                        } else {
                            scheduleZoomRulerDismiss(afterSeconds: 1.5)
                        }
                    }
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .viewfinderScrimSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous), opacity: 0.78)
                .padding(.horizontal, 16)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
            } else {
                HStack(spacing: 8) {
                    minimalZoomSwitcher

                    if hasAnyLiveAdjustment {
                        Button {
                            Haptics.detent()
                            resetAllLiveAdjustments()
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .viewfinderScrimSurface(in: Circle(), opacity: 0.68)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(CameraPressButtonStyle(pressedScale: 0.92))
                        .accessibilityLabel("复位全部现场参数")
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .transition(.opacity)
            }
        }
        // 在收起态焦段栏上左右横拖时由持久外层接管，提高阈值避免轻点焦段误触发拖尺
        .simultaneousGesture(
            DragGesture(minimumDistance: 16)
                .onChanged { drag in
                    if !isDraggingZoomBar {
                        guard !isZoomRulerVisible,
                              abs(drag.translation.width) > abs(drag.translation.height) * 1.4 else { return }
                        isDraggingZoomBar = true
                        zoomBarDragStartZoom = camera.currentZoomFactor
                        lastPinchLogBucket = Int((log(Double(max(0.5, camera.currentZoomFactor))) * 18.0).rounded())
                        lastPinchDetentAnchor = nil
                        zoomRulerDismissTask?.cancel()
                        isZoomRulerVisible = true
                        Haptics.soft()
                    }
                    let ratio = Double(drag.translation.width / 220.0)
                    let minZ = camera.minZoomFactor
                    let maxZ = camera.maxZoomFactor
                    let spanRatio = Double(max(minZ + 0.01, maxZ) / max(0.5, minZ))
                    let rawZoom = min(maxZ, max(minZ, zoomBarDragStartZoom * CGFloat(pow(spanRatio, ratio))))
                    applyContinuousZoomWithHaptics(rawZoom)
                }
                .onEnded { _ in
                    guard isDraggingZoomBar else { return }
                    isDraggingZoomBar = false
                    lastPinchDetentAnchor = nil
                    scheduleZoomRulerDismiss(afterSeconds: 1.5)
                }
        )
    }

    private var minimalZoomSwitcher: some View {
        let matchedPreset = camera.availableZoomOptions.first { abs(camera.currentZoomFactor - $0.zoomFactor) < 0.06 }

        return HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(camera.availableZoomOptions) { opt in
                    let isSelected = (matchedPreset?.id == opt.id)
                    let shortNum = opt.label.replacingOccurrences(of: "×", with: "")
                    let displayText = isSelected ? opt.label : shortNum

                    // 单一稳定 Button 身份（杜绝 if/else 拆建按钮 + 玻璃态导致的切换文字消失）
                    Button {
                        Haptics.tap()
                        camera.setZoomFactor(opt.zoomFactor, animated: true)
                    } label: {
                        Text(displayText)
                            .font(isSelected ? .subheadline.weight(.bold) : .footnote.weight(.semibold))
                            .fontDesign(.rounded)
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(isSelected ? Color.appleCameraYellow : Color.white.opacity(0.92))
                            .contentTransition(.identity)
                            .transaction { $0.animation = nil }
                            .frame(minWidth: 42, minHeight: 38)
                            .padding(.horizontal, isSelected ? 4 : 0)
                            .background(
                                Capsule()
                                    .fill(isSelected ? Color(white: 0.22, opacity: 0.94) : Color.clear)
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        isSelected ? Color.appleCameraYellow.opacity(0.45) : Color.clear,
                                        lineWidth: 0.75
                                    )
                            )
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(CameraPressButtonStyle(pressedScale: 0.92))
                    .accessibilityLabel("切换倍率 \(opt.label)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 3)
            .background(
                Capsule()
                    .fill(Color.black.opacity(0.58))
                    .frame(height: 44)
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
                    .frame(height: 44)
            )

            if matchedPreset == nil {
                Button {
                    Haptics.tap()
                    isZoomRulerVisible = true
                    scheduleZoomRulerDismiss(afterSeconds: 2.6)
                } label: {
                    Text(ZoomSuperSamplingPlan.formatZoomLabel(camera.currentZoomFactor))
                        .font(.subheadline.weight(.bold))
                        .fontDesign(.rounded)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(Color.appleCameraYellow)
                        .contentTransition(.identity)
                        .transaction { $0.animation = nil }
                        .padding(.horizontal, 12)
                        .frame(minWidth: 44, minHeight: 38)
                        .viewfinderScrimSurface(in: Capsule(), opacity: 0.72, borderOpacity: 0.24)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
                .accessibilityLabel("当前倍率 \(ZoomSuperSamplingPlan.formatZoomLabel(camera.currentZoomFactor))，轻点展开变焦标尺")
            }
        }
    }

    // MARK: - 3. 临时悬浮的 2D 白平衡矩阵面板（无玻璃态中性暗房底，杜绝画面色彩折射干扰判断）
    private var floatingWhiteBalanceMatrixPanel: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Text("白平衡")
                    .font(.headline)
                    .foregroundStyle(.white)

                Text(wbSummaryString)
                    .font(.subheadline.weight(.medium))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .foregroundStyle(camera.isAutoWhiteBalance ? .white.opacity(0.76) : Color.appleCameraYellow)
                    .lineLimit(1)

                Spacer()

                Button {
                    Haptics.tap()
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
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(camera.isAutoWhiteBalance ? Color.black : Color.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(
                            Capsule()
                                .fill(camera.isAutoWhiteBalance ? Color.appleCameraYellow : Color.white.opacity(0.16))
                        )
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))

                Button {
                    Haptics.soft()
                    isTwoDPanelExpanded = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 34, height: 34)
                        .background(Color.white.opacity(0.14), in: Circle())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CameraPressButtonStyle(pressedScale: 0.92))
                .accessibilityLabel("收起白平衡矩阵")
            }

            WhiteBalanceMatrixPad(
                xValue: Binding(
                    get: { camera.whiteBalanceTemperature },
                    set: { camera.setManualWhiteBalance(temperature: $0) }
                ),
                yValue: Binding(
                    get: { camera.whiteBalanceTint },
                    set: { camera.setManualWhiteBalance(tint: $0) }
                ),
                xRange: 2500.0...8500.0,
                yRange: -100.0...100.0,
                baselineX: 5200.0,
                baselineY: 0.0,
                yTopIsMin: true,
                isAutoIndicator: camera.isAutoWhiteBalance,
                onDoubleTapReset: {
                    camera.setAutoWhiteBalance()
                }
            )
            .frame(height: min(172, max(116, wbPadHeight)))
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .background(Color(white: 0.08, opacity: 0.90), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
        )
    }

    // MARK: - 4. 临时悬浮的 2D 色调分离双色轮面板（无玻璃态中性暗房底）
    private var floatingSplitToningPanel: some View {
        let clampedWheel = min(124, max(90, splitWheelDiameter))

        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                Text("色调分离")
                    .font(.headline)
                    .foregroundStyle(.white)

                Spacer()

                if isSplitToningModified {
                    Button {
                        Haptics.detent()
                        resetSingleControl(.splitToning)
                    } label: {
                        Text("复位")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.appleCameraYellow)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.appleCameraYellow.opacity(0.16), in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
                }

                Button {
                    Haptics.soft()
                    isTwoDPanelExpanded = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 34, height: 34)
                        .background(Color.white.opacity(0.14), in: Circle())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CameraPressButtonStyle(pressedScale: 0.92))
                .accessibilityLabel("收起色调分离")
            }

            HStack(spacing: 24) {
                ColorGradingWheel(
                    rgbTint: Binding(
                        get: { camera.presetStore.liveRecipe.shadowTint },
                        set: { val in camera.presetStore.updateLiveRecipe { $0.shadowTint = val } }
                    ),
                    title: "暗部",
                    diameter: clampedWheel
                )

                ColorGradingWheel(
                    rgbTint: Binding(
                        get: { camera.presetStore.liveRecipe.highlightTint },
                        set: { val in camera.presetStore.updateLiveRecipe { $0.highlightTint = val } }
                    ),
                    title: "高光",
                    diameter: clampedWheel
                )
            }

            HStack(spacing: 10) {
                Text("平衡")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white.opacity(0.76))
                    .fixedSize()

                PrecisionRulerSlider(
                    value: Binding(
                        get: { camera.presetStore.liveRecipe.splitBalance },
                        set: { val in camera.presetStore.updateLiveRecipe { $0.splitBalance = val } }
                    ),
                    range: 0.15...0.85,
                    baseline: camera.presetStore.activePreset.recipe.splitBalance
                )

                Text(String(format: "%+.0f", (camera.presetStore.liveRecipe.splitBalance - 0.5) / 0.35 * 100.0))
                    .font(.footnote.weight(.semibold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .foregroundStyle(abs(camera.presetStore.liveRecipe.splitBalance - camera.presetStore.activePreset.recipe.splitBalance) > 0.01 ? Color.appleCameraYellow : .white.opacity(0.72))
                    .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(Color(white: 0.08, opacity: 0.90), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
        )
    }

    // MARK: - 5. 统一一级主操控台（纯黑区排布，永不挡住 4:3 取景窗）
    private var applePrimaryControlDeck: some View {
        VStack(spacing: 8) {
            ScrollViewReader { dialProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(PrimaryCameraControl.allCases) { control in
                            AppleCircularDialButton(
                                title: control.rawValue,
                                symbol: control.symbol,
                                isSelected: selectedControl == control,
                                isModified: isControlModified(control),
                                normalizedDelta: normalizedDialDelta(for: control)
                            ) {
                                Haptics.tap()
                                if control.usesTwoDimensionalPanel {
                                    if selectedControl == control {
                                        isTwoDPanelExpanded.toggle()
                                    } else {
                                        selectedControl = control
                                        isTwoDPanelExpanded = true
                                    }
                                } else {
                                    selectedControl = control
                                    isTwoDPanelExpanded = false
                                }
                                withAnimation(.snappy(duration: 0.22)) {
                                    dialProxy.scrollTo(control, anchor: .center)
                                }
                            }
                            .id(control)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }

            if selectedControl == .whiteBalance {
                whiteBalanceQuickBar
                    .padding(.horizontal, 16)
            } else if selectedControl == .splitToning {
                splitToningQuickBar
                    .padding(.horizontal, 16)
            } else {
                HStack(spacing: 12) {
                    Button {
                        Haptics.detent()
                        resetSingleControl(selectedControl)
                    } label: {
                        Text(formattedValue(for: selectedControl))
                            .font(.subheadline.weight(.semibold))
                            .fontDesign(.rounded)
                            .monospacedDigit()
                            .foregroundStyle(isControlModified(selectedControl) ? Color.appleCameraYellow : .white.opacity(0.82))
                            .frame(minWidth: valueReadoutMinWidth, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
                    .accessibilityLabel("轻点复位\(selectedControl.rawValue)")

                    PrecisionRulerSlider(
                        value: binding(for: selectedControl),
                        range: range(for: selectedControl),
                        baseline: baselineValue(for: selectedControl)
                    )
                    .id(selectedControl)

                    if camera.presetStore.hasLiveRecipeModifications {
                        Button {
                            Haptics.tap()
                            prepareQuickSaveAlert()
                        } label: {
                            Text("存储")
                                .font(.footnote.weight(.bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Color.appleCameraYellow, in: Capsule())
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
                    } else {
                        Text(selectedControl.rawValue)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white.opacity(0.68))
                            .fixedSize()
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var whiteBalanceQuickBar: some View {
        HStack(spacing: 10) {
            Button {
                Haptics.tap()
                isTwoDPanelExpanded.toggle()
            } label: {
                Label(
                    isTwoDPanelExpanded ? "收起矩阵" : "白平衡矩阵",
                    systemImage: isTwoDPanelExpanded ? "chevron.down" : "square.grid.3x3"
                )
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.14), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))

            Text(wbSummaryString)
                .font(.footnote.weight(.medium))
                .fontDesign(.rounded)
                .monospacedDigit()
                .foregroundStyle(camera.isAutoWhiteBalance ? .white.opacity(0.76) : Color.appleCameraYellow)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                Haptics.tap()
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
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(camera.isAutoWhiteBalance ? Color.black : Color.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        Capsule()
                            .fill(camera.isAutoWhiteBalance ? Color.appleCameraYellow : Color.white.opacity(0.14))
                    )
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
        }
    }

    private var splitToningQuickBar: some View {
        HStack(spacing: 10) {
            Button {
                Haptics.tap()
                isTwoDPanelExpanded.toggle()
            } label: {
                Label(
                    isTwoDPanelExpanded ? "收起色轮" : "色调分离",
                    systemImage: isTwoDPanelExpanded ? "chevron.down" : "circle.hexagongrid"
                )
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.14), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))

            Text("暗 \(SplitToneWheelMapper.describe(tint: camera.presetStore.liveRecipe.shadowTint)) · 亮 \(SplitToneWheelMapper.describe(tint: camera.presetStore.liveRecipe.highlightTint))")
                .font(.footnote.weight(.medium))
                .fontDesign(.rounded)
                .foregroundStyle(isSplitToningModified ? Color.appleCameraYellow : .white.opacity(0.74))
                .lineLimit(1)

            Spacer(minLength: 4)

            if camera.presetStore.hasLiveRecipeModifications {
                Button {
                    Haptics.tap()
                    prepareQuickSaveAlert()
                } label: {
                    Text("存储")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.appleCameraYellow, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
            }
        }
    }

    // MARK: - 6. 单行三列原生快门甲板（左右 48pt 等径圆形按钮 | 中央 74pt 双环物理快门）
    private var appleBottomShutterDeck: some View {
        let thumbSize = min(56, max(48, galleryThumbSize))
        let outerRing = min(84, max(68, shutterOuterSize))
        let innerDisc = min(68, max(54, shutterInnerSize))

        return HStack {
            // 左侧：圆形相册入口（点击看图与对已拍照片调色重冲）
            ZStack {
                Button {
                    Haptics.tap()
                    isShowingGallery = true
                } label: {
                    Group {
                        if let thumb = camera.lastGradedThumbnail {
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                        } else {
                            ZStack {
                                Circle()
                                    .fill(Color(white: 0.14))
                                Image(systemName: "photo")
                                    .font(.title3.weight(.medium))
                                    .foregroundStyle(.white.opacity(0.90))
                            }
                        }
                    }
                    .frame(width: thumbSize, height: thumbSize)
                    .clipShape(Circle())
                    .overlay(
                        Circle()
                            .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                    )
                }
                .buttonStyle(CameraPressButtonStyle(pressedScale: 0.92))
                .accessibilityLabel(camera.lastGradedThumbnail == nil ? "打开相机胶卷" : "查看已拍照片")

                if camera.developingPhotoCount > 0 {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.75)
                        .frame(width: thumbSize, height: thumbSize)
                        .background(.black.opacity(0.45), in: Circle())
                        .allowsHitTesting(false)
                }
            }

            Spacer()

            // 中央：原生双环纯白物理快门
            Button {
                triggerShutter()
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: outerRing, height: outerRing)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white.opacity(0.35), lineWidth: 1.5)
                        )

                    Circle()
                        .fill(Color.white)
                        .frame(width: innerDisc, height: innerDisc)
                        .scaleEffect(camera.isCapturingPhoto ? 0.86 : 1.0)
                        .animation(.spring(duration: 0.16, bounce: 0.2), value: camera.isCapturingPhoto)
                }
            }
            .buttonStyle(.borderless)
            .disabled(!camera.isSessionRunning || camera.isCapturingPhoto)
            .opacity(camera.isSessionRunning ? 1.0 : 0.45)
            .accessibilityLabel("拍照")

            Spacer()

            // 右侧：与左侧严格等径（48×48pt）的圆形胶片预设入口
            Button {
                Haptics.tap()
                isShowingPresetSheet = true
            } label: {
                ZStack {
                    Circle()
                        .fill(Color(white: 0.14))
                    Image(systemName: "camera.filters")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(hasNonNeutralPreset ? Color.appleCameraYellow : Color.white.opacity(0.92))
                }
                .frame(width: thumbSize, height: thumbSize)
                .overlay(
                    Circle()
                        .strokeBorder(
                            hasNonNeutralPreset ? Color.appleCameraYellow.opacity(0.50) : Color.white.opacity(0.22),
                            lineWidth: hasNonNeutralPreset ? 1.0 : 0.75
                        )
                )
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.92))
            .accessibilityLabel("选择胶片预设")
        }
    }

    // MARK: - 取景窗对焦与上下拖动快调曝光（Apple Camera 小太阳手势）
    private func triggerTapToFocus(at point: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        Haptics.tap()
        focusReticlePoint = point
        focusAnimationID = UUID()

        let norm = CGPoint(x: point.x / size.width, y: point.y / size.height)
        camera.focusAndExpose(at: norm)
        scheduleFocusReticleDismiss(afterSeconds: 2.6)
    }

    private func handleViewfinderDragChanged(_ drag: DragGesture.Value, in size: CGSize) {
        guard !camera.isHoldingOriginalBypass, size.height > 0 else { return }

        if !isDraggingViewfinderExposure {
            guard abs(drag.translation.height) >= abs(drag.translation.width) * 1.1 else { return }
            isDraggingViewfinderExposure = true
            dragStartExposureBias = camera.exposureBias
            lastExposureTickBucket = Int((camera.exposureBias * 10.0).rounded())
            snappedExposureZero = abs(camera.exposureBias) < 0.05
            focusDismissTask?.cancel()

            if focusReticlePoint == nil {
                focusReticlePoint = drag.startLocation
                focusAnimationID = UUID()
            }
            Haptics.soft()
        }

        let travel = max(120, size.height * 0.42)
        let deltaEV = Float(-drag.translation.height / travel) * 2.0
        var nextEV = min(camera.maxExposureBias, max(camera.minExposureBias, dragStartExposureBias + deltaEV))

        if abs(nextEV) < 0.06 {
            nextEV = 0.0
            if !snappedExposureZero {
                snappedExposureZero = true
                lastExposureTickBucket = 0
                Haptics.detent()
            }
        } else {
            snappedExposureZero = false
            let bucket = Int((nextEV * 10.0).rounded())
            if bucket != lastExposureTickBucket {
                lastExposureTickBucket = bucket
                Haptics.tick()
            }
        }

        camera.setExposureBias(nextEV)
    }

    private func handleViewfinderDragEnded() {
        guard isDraggingViewfinderExposure else { return }
        isDraggingViewfinderExposure = false
        scheduleFocusReticleDismiss(afterSeconds: 1.6)
    }

    private func scheduleFocusReticleDismiss(afterSeconds seconds: Double) {
        focusDismissTask?.cancel()
        let token = focusAnimationID
        focusDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, !isDraggingViewfinderExposure, focusAnimationID == token else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                focusReticlePoint = nil
            }
        }
    }

    // MARK: - 双指捏合无极变焦 + 刻度尺自动显隐
    private func handlePinchZoomChanged(_ magnification: CGFloat) {
        if !isPinchingZoom {
            isPinchingZoom = true
            isDraggingViewfinderExposure = false
            pinchStartZoomFactor = camera.currentZoomFactor
            lastPinchLogBucket = Int((log(Double(max(1.0, camera.currentZoomFactor))) * 18.0).rounded())
            lastPinchDetentAnchor = nil
            zoomRulerDismissTask?.cancel()
            isTwoDPanelExpanded = false
            isZoomRulerVisible = true
            if camera.isHoldingOriginalBypass {
                camera.isHoldingOriginalBypass = false
            }
        }

        let minZ = camera.minZoomFactor
        let maxZ = camera.maxZoomFactor
        let rawZoom = min(maxZ, max(minZ, pinchStartZoomFactor * magnification))
        applyContinuousZoomWithHaptics(rawZoom)
    }

    private func applyContinuousZoomWithHaptics(_ rawZoom: CGFloat) {
        let minZ = camera.minZoomFactor
        let maxZ = camera.maxZoomFactor
        var target = min(maxZ, max(minZ, rawZoom))

        // 跨越 1× / 1.5× / 2× 经典超采焦段档位给予轻微触觉顿挫吸附
        let classicAnchors: [CGFloat] = [1.0, 1.5, 2.0]
        var hitAnchor: CGFloat? = nil
        for anchor in classicAnchors where anchor >= minZ && anchor <= maxZ {
            if abs(target - anchor) < 0.032 {
                hitAnchor = anchor
                target = anchor
                break
            }
        }

        if let hitAnchor {
            if lastPinchDetentAnchor != hitAnchor {
                lastPinchDetentAnchor = hitAnchor
                Haptics.detent()
            }
        } else {
            lastPinchDetentAnchor = nil
            let logBucket = Int((log(Double(max(0.5, target))) * 18.0).rounded())
            if logBucket != lastPinchLogBucket {
                lastPinchLogBucket = logBucket
                Haptics.tick()
            }
        }

        camera.setZoomFactor(target, animated: false)
    }

    private func handlePinchZoomEnded() {
        guard isPinchingZoom else { return }
        isPinchingZoom = false
        lastPinchDetentAnchor = nil
        scheduleZoomRulerDismiss(afterSeconds: 1.4)
    }

    private func scheduleZoomRulerDismiss(afterSeconds seconds: Double) {
        zoomRulerDismissTask?.cancel()
        zoomRulerDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, !isPinchingZoom, !isDraggingZoomBar else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                isZoomRulerVisible = false
            }
        }
    }

    // MARK: - 参数绑定、圆环进度映射与复位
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
                get: { -camera.presetStore.liveRecipe.highlightRollOff },
                set: { val in camera.presetStore.updateLiveRecipe { $0.highlightRollOff = -val } }
            )
        case .shadows:
            return Binding(
                get: { -camera.presetStore.liveRecipe.shadowToe },
                set: { val in camera.presetStore.updateLiveRecipe { $0.shadowToe = -val } }
            )
        case .contrast:
            return Binding(
                get: { camera.presetStore.liveRecipe.contrast },
                set: { val in camera.presetStore.updateLiveRecipe { $0.contrast = val } }
            )
        case .saturation:
            return Binding(
                get: { camera.presetStore.liveRecipe.baseSaturation },
                set: { val in camera.presetStore.updateLiveRecipe { $0.baseSaturation = val } }
            )
        case .whiteBalance, .splitToning:
            return .constant(0)
        }
    }

    private func range(for control: PrimaryCameraControl) -> ClosedRange<Float> {
        switch control {
        case .brightness:  return camera.minExposureBias...camera.maxExposureBias
        case .whitePoint:  return -0.25...0.25
        case .blackPoint:  return -0.12...0.12
        case .highlights:  return -0.85...0.85
        case .shadows:     return -0.50...0.50
        case .contrast:    return -0.60...0.85
        case .saturation:  return 0.20...1.40
        case .whiteBalance, .splitToning: return -1.0...1.0
        }
    }

    private func baselineValue(for control: PrimaryCameraControl) -> Float {
        let base = camera.presetStore.activePreset.recipe
        switch control {
        case .brightness:  return 0.0
        case .whitePoint:  return base.whitePoint
        case .blackPoint:  return base.blackFloorLift
        case .highlights:  return -base.highlightRollOff
        case .shadows:     return -base.shadowToe
        case .contrast:    return base.contrast
        case .saturation:  return base.baseSaturation
        case .whiteBalance, .splitToning: return 0.0
        }
    }

    private func currentValue(for control: PrimaryCameraControl) -> Float {
        let live = camera.presetStore.liveRecipe
        switch control {
        case .brightness:  return camera.exposureBias
        case .whitePoint:  return live.whitePoint
        case .blackPoint:  return live.blackFloorLift
        case .highlights:  return -live.highlightRollOff
        case .shadows:     return -live.shadowToe
        case .contrast:    return live.contrast
        case .saturation:  return live.baseSaturation
        case .whiteBalance, .splitToning: return 0.0
        }
    }

    private func normalizedDialDelta(for control: PrimaryCameraControl) -> Float {
        switch control {
        case .whiteBalance:
            guard !camera.isAutoWhiteBalance else { return 0 }
            let dx = (camera.whiteBalanceTemperature - 5200.0) / 3000.0
            let dy = camera.whiteBalanceTint / 100.0
            let mag = min(1.0, hypotf(dx, dy))
            return dx >= 0 ? mag : -mag
        case .splitToning:
            guard isSplitToningModified else { return 0 }
            let s = SplitToneWheelMapper.wheelPoint(fromRGBTint: camera.presetStore.liveRecipe.shadowTint)
            let h = SplitToneWheelMapper.wheelPoint(fromRGBTint: camera.presetStore.liveRecipe.highlightTint)
            return min(1.0, max(hypotf(s.x, s.y), hypotf(h.x, h.y), abs(camera.presetStore.liveRecipe.splitBalance - 0.5) * 2.0))
        default:
            let r = range(for: control)
            let halfSpan = max(1e-4, (r.upperBound - r.lowerBound) * 0.5)
            return min(1.0, max(-1.0, (currentValue(for: control) - baselineValue(for: control)) / halfSpan))
        }
    }

    private var isSplitToningModified: Bool {
        let live = camera.presetStore.liveRecipe
        let base = camera.presetStore.activePreset.recipe
        return simd_length(live.shadowTint - base.shadowTint) > 0.002
            || simd_length(live.highlightTint - base.highlightTint) > 0.002
            || abs(live.splitBalance - base.splitBalance) > 0.015
    }

    private func isControlModified(_ control: PrimaryCameraControl) -> Bool {
        switch control {
        case .whiteBalance:
            return !camera.isAutoWhiteBalance
        case .splitToning:
            return isSplitToningModified
        case .blackPoint, .whitePoint:
            return abs(currentValue(for: control) - baselineValue(for: control)) > 0.004
        default:
            return abs(currentValue(for: control) - baselineValue(for: control)) > 0.015
        }
    }

    private var wbSummaryString: String {
        let k = Int((camera.whiteBalanceTemperature / 50.0).rounded() * 50.0)
        let t = Int(camera.whiteBalanceTint.rounded())
        let tintLabel = t == 0 ? "0" : (t < 0 ? "G\(abs(t))" : "M\(t)")
        return camera.isAutoWhiteBalance ? "自动 \(k)K · \(tintLabel)" : "\(k)K · \(tintLabel)"
    }

    private func formattedValue(for control: PrimaryCameraControl) -> String {
        let v = currentValue(for: control)
        switch control {
        case .brightness:  return String(format: "%+.1f EV", v)
        case .whitePoint:  return String(format: "%+.0f", (v / 0.25) * 100.0)
        case .blackPoint:  return String(format: "%+.0f", (v / 0.12) * 100.0)
        case .highlights:  return String(format: "%+.0f", (v / 0.85) * 100.0)
        case .shadows:     return String(format: "%+.0f", (v / 0.50) * 100.0)
        case .contrast:    return String(format: "%+.0f", v * 100.0)
        case .saturation:  return String(format: "%.0f%%", v * 100.0)
        case .whiteBalance, .splitToning: return ""
        }
    }

    private func resetSingleControl(_ control: PrimaryCameraControl) {
        let base = camera.presetStore.activePreset.recipe
        switch control {
        case .brightness:
            camera.setExposureBias(0.0)
        case .whitePoint:
            camera.presetStore.updateLiveRecipe { $0.whitePoint = base.whitePoint }
        case .blackPoint:
            camera.presetStore.updateLiveRecipe { $0.blackFloorLift = base.blackFloorLift }
        case .highlights:
            camera.presetStore.updateLiveRecipe { $0.highlightRollOff = base.highlightRollOff }
        case .shadows:
            camera.presetStore.updateLiveRecipe { $0.shadowToe = base.shadowToe }
        case .contrast:
            camera.presetStore.updateLiveRecipe { $0.contrast = base.contrast }
        case .saturation:
            camera.presetStore.updateLiveRecipe { $0.baseSaturation = base.baseSaturation }
        case .whiteBalance:
            camera.setAutoWhiteBalance()
        case .splitToning:
            camera.presetStore.updateLiveRecipe {
                $0.shadowTint = base.shadowTint
                $0.highlightTint = base.highlightTint
                $0.splitBalance = base.splitBalance
            }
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
            Haptics.success()
        } catch {
            Haptics.error()
        }
    }

    private var flashSymbolName: String {
        switch camera.flashMode {
        case .off: return "bolt.slash.fill"
        case .auto: return "bolt.badge.automatic.fill"
        case .on: return "bolt.fill"
        @unknown default: return "bolt.slash.fill"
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
        Haptics.shutter()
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

    private func openAppSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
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

/// 原生 Apple Camera 风格对焦框 + 侧边小太阳纵向曝光轨道
private struct NativeFocusExposureReticle: View {
    let exposureBias: Float
    let minExposure: Float
    let maxExposure: Float
    let isAdjustingExposure: Bool
    let sunOnLeft: Bool

    @State private var appeared = false

    private var normalizedExposure: CGFloat {
        let span = max(1e-4, maxExposure - minExposure)
        let norm = (exposureBias - minExposure) / span
        return CGFloat(min(1, max(0, norm)))
    }

    private var showTrack: Bool {
        isAdjustingExposure || abs(exposureBias) >= 0.05
    }

    var body: some View {
        let trackHeight: CGFloat = 110
        let sunOffsetY = (0.5 - normalizedExposure) * (trackHeight - 16)

        ZStack {
            ZStack {
                Rectangle()
                    .strokeBorder(Color.appleCameraYellow, lineWidth: 1.0)
                    .frame(width: 76, height: 76)

                VStack {
                    Rectangle().fill(Color.appleCameraYellow).frame(width: 1.0, height: 6)
                    Spacer()
                    Rectangle().fill(Color.appleCameraYellow).frame(width: 1.0, height: 6)
                }
                .frame(width: 76, height: 76)

                HStack {
                    Rectangle().fill(Color.appleCameraYellow).frame(width: 6, height: 1.0)
                    Spacer()
                    Rectangle().fill(Color.appleCameraYellow).frame(width: 6, height: 1.0)
                }
                .frame(width: 76, height: 76)
            }
            .scaleEffect(appeared ? 1.0 : 1.32)

            ZStack {
                if showTrack {
                    Rectangle()
                        .fill(Color.appleCameraYellow.opacity(0.65))
                        .frame(width: 1.0, height: trackHeight)
                }

                Image(systemName: "sun.max.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.appleCameraYellow)
                    .padding(3)
                    .background(Color.black.opacity(showTrack ? 0.35 : 0.0), in: Circle())
                    .offset(y: showTrack ? sunOffsetY : 0)
            }
            .offset(x: sunOnLeft ? -52 : 52)

            if isAdjustingExposure {
                Text(String(format: "%+.1f EV", exposureBias))
                    .font(.footnote.weight(.semibold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .foregroundStyle(Color.appleCameraYellow)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .viewfinderScrimSurface(in: Capsule(), opacity: 0.74)
                    .offset(y: -54)
            }
        }
        .opacity(appeared ? 0.94 : 0.35)
        .onAppear {
            withAnimation(.spring(duration: 0.22, bounce: 0.15)) {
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
