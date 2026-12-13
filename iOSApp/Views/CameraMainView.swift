#if os(iOS)
import SwiftUI
import AVFoundation
import AVKit
import UIKit
import simd
import CaloCore

private enum PrimaryCameraControl: String, CaseIterable, Identifiable {
    case deepFusion
    case brightness
    case whitePoint
    case blackPoint
    case highlights
    case shadows
    case contrast
    case saturation
    case whiteBalance
    case splitToning

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .deepFusion:   return L10n.tr("ctrl.deep_fusion")
        case .brightness:   return L10n.tr("ctrl.exposure")
        case .whitePoint:   return L10n.tr("ctrl.white_point")
        case .blackPoint:   return L10n.tr("ctrl.black_point")
        case .highlights:   return L10n.tr("ctrl.highlights")
        case .shadows:      return L10n.tr("ctrl.shadows")
        case .contrast:     return L10n.tr("ctrl.contrast")
        case .saturation:   return L10n.tr("ctrl.saturation")
        case .whiteBalance: return L10n.tr("ctrl.white_balance")
        case .splitToning:  return L10n.tr("ctrl.split_tone")
        }
    }

    var symbol: String {
        switch self {
        case .deepFusion:   return "square.3.layers.3d"
        case .brightness:   return "sun.max"
        case .whitePoint:   return "circle.fill"
        case .blackPoint:   return "circle.bottomhalf.filled"
        case .highlights:   return "sun.haze"
        case .shadows:      return "moon"
        case .contrast:     return "circle.lefthalf.filled"
        case .saturation:   return "drop.halffull"
        case .whiteBalance: return "thermometer.medium"
        case .splitToning:  return "circle.hexagongrid"
        }
    }

    var usesTwoDimensionalPanel: Bool {
        self == .whiteBalance || self == .splitToning
    }
}

public struct CameraMainView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Bindable var camera: CameraSessionManager

    @ScaledMetric(relativeTo: .subheadline) private var topBarMinHeight: CGFloat = 44
    @ScaledMetric(relativeTo: .body) private var lowerDeckReserve: CGFloat = 190
    @ScaledMetric(relativeTo: .subheadline) private var valueReadoutMinWidth: CGFloat = 58
    @ScaledMetric(relativeTo: .title3) private var galleryThumbSize: CGFloat = 48
    @ScaledMetric(relativeTo: .body) private var shutterOuterSize: CGFloat = 74
    @ScaledMetric(relativeTo: .body) private var shutterInnerSize: CGFloat = 60
    @ScaledMetric(relativeTo: .footnote) private var wbRowSideWidth: CGFloat = 52
    @ScaledMetric(relativeTo: .body) private var splitWheelDiameter: CGFloat = 98

    @State private var selectedControl: PrimaryCameraControl = .brightness
    @State private var isTwoDPanelExpanded: Bool = false
    @State private var isShowingSettings = false
    @State private var isShowingPresetSheet = false
    @State private var isShowingGallery = false
    @State private var isShowingPhotoLabFromPresets = false
    @State private var isShowingQuickSaveAlert = false
    @State private var quickSavePresetName = ""

    @State private var showGrid = false
    @State private var focusReticlePoint: CGPoint?
    @State private var focusAnimationID = UUID()
    @State private var focusDismissTask: Task<Void, Never>?
    @State private var spotWBReticlePoint: CGPoint?
    @State private var spotWBReticleLabel: String?
    @State private var spotWBReticleColor: Color?
    @State private var spotWBReticleIsWarning: Bool = false
    @State private var spotWBReticleID = UUID()
    @State private var spotWBDismissTask: Task<Void, Never>?
    @State private var isDraggingSpotWB: Bool = false
    @State private var isSpotWhiteBalanceTapMode: Bool = false
    @State private var lastSpotWBSampleTime: CFAbsoluteTime = 0
    @State private var lastSpotWBSamplePoint: CGPoint?
    @State private var lastSpotWBKelvinBucket: Int?
    @State private var isDraggingViewfinderExposure: Bool = false
    @State private var dragStartExposureBias: Float = 0.0
    @State private var lastExposureTickBucket: Int = 0
    @State private var snappedExposureZero: Bool = true
    @State private var isPinchingZoom: Bool = false
    @State private var pinchStartZoomFactor: CGFloat = 1.0
    @State private var lastPinchLogBucket: Int = 0
    @State private var lastPinchDetentAnchor: CGFloat?
    @State private var lastPinchNormT: CGFloat?
    @State private var isZoomRulerVisible: Bool = false
    @State private var isDraggingZoomBar: Bool = false
    @State private var zoomBarDragStartZoom: CGFloat = 1.0
    @State private var zoomBarDragStartOffsetX: CGFloat = 0.0
    @State private var zoomRulerDismissTask: Task<Void, Never>?
    @State private var shutterFlashOpacity: Double = 0.0

    public init(camera: CameraSessionManager) {
        self.camera = camera
    }

    private var isProRAWActive: Bool {
        camera.captureConfig.formatMode == .proRAW && camera.telemetry.supportsProRAW
    }

    private var showsAppleAlgorithmStrength: Bool {
        let pipeline = camera.presetStore.liveRecipe.pipeline
        return pipeline == .appleAutoEnhance || (pipeline.isAppleNative && isProRAWActive)
    }

    private var appleStrengthControlTitle: String {
        camera.presetStore.liveRecipe.pipeline == .appleAutoEnhance
            ? L10n.tr("ctrl.auto_enhance")
            : L10n.tr("ctrl.deep_fusion")
    }

    private func displayTitle(for control: PrimaryCameraControl) -> String {
        control == .deepFusion ? appleStrengthControlTitle : control.localizedTitle
    }

    private var visiblePrimaryControls: [PrimaryCameraControl] {
        let recipe = camera.presetStore.liveRecipe
        let isMono = recipe.isMonochrome || recipe.pipeline.isInherentMonochrome
        return PrimaryCameraControl.allCases.filter { control in
            if control == .deepFusion && !showsAppleAlgorithmStrength { return false }
            if control == .saturation && isMono { return false }
            return true
        }
    }

    private var hasNonNeutralPreset: Bool {
        !camera.presetStore.isUsingNeutralBaseline
    }

    private var hasAnyLiveAdjustment: Bool {
        abs(camera.exposureBias) >= 0.05
            || !camera.isAutoWhiteBalance
            || camera.presetStore.hasLiveRecipeModifications
    }

    private var isWhiteBalancePanelOpen: Bool {
        isTwoDPanelExpanded && selectedControl == .whiteBalance
    }

    private var isWhiteBalanceSpotPickerActive: Bool {
        isWhiteBalancePanelOpen && isSpotWhiteBalanceTapMode
    }

    public var body: some View {
        GeometryReader { proxy in
            let viewfinderWidth = proxy.size.width
            let resolvedTopBarHeight = min(50, max(44, topBarMinHeight))
            let clampedReserve = min(proxy.size.height * 0.36, max(186, lowerDeckReserve))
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
                    nativeTopBar
                        .frame(minHeight: resolvedTopBarHeight)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 4)

                    ZStack {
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
                                                  !isPinchingZoom,
                                                  !isDraggingSpotWB,
                                                  !isWhiteBalanceSpotPickerActive else { return }
                                            if dismissViewfinderOverlaysIfNeeded() {
                                                return
                                            }
                                            triggerTapToFocus(at: value.location, in: viewfinderSize)
                                        },
                                    including: isWhiteBalanceSpotPickerActive ? .none : .all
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
                                    DragGesture(minimumDistance: 0)
                                        .onChanged { drag in
                                            guard isWhiteBalanceSpotPickerActive, !isPinchingZoom else { return }
                                            handleSpotWhiteBalanceDragChanged(drag.location, in: viewfinderSize)
                                        }
                                        .onEnded { drag in
                                            guard isDraggingSpotWB else { return }
                                            handleSpotWhiteBalanceDragEnded(drag.location, in: viewfinderSize)
                                        },
                                    including: isWhiteBalanceSpotPickerActive ? .all : .none
                                )
                                .simultaneousGesture(
                                    LongPressGesture(minimumDuration: 0.28, maximumDistance: 14)
                                        .sequenced(before: DragGesture(minimumDistance: 0))
                                        .onChanged { value in
                                            guard isWhiteBalancePanelOpen,
                                                  !isWhiteBalanceSpotPickerActive,
                                                  !isPinchingZoom else { return }
                                            if case .second(true, let drag?) = value {
                                                handleSpotWhiteBalanceDragChanged(drag.location, in: viewfinderSize)
                                            }
                                        }
                                        .onEnded { value in
                                            guard isDraggingSpotWB else { return }
                                            if case .second(true, let drag?) = value {
                                                handleSpotWhiteBalanceDragEnded(drag.location, in: viewfinderSize)
                                            } else if let lastPt = spotWBReticlePoint {
                                                handleSpotWhiteBalanceDragEnded(lastPt, in: viewfinderSize)
                                            } else {
                                                isDraggingSpotWB = false
                                            }
                                        },
                                    including: (isWhiteBalancePanelOpen && !isWhiteBalanceSpotPickerActive) ? .all : .none
                                )
                                .simultaneousGesture(
                                    DragGesture(minimumDistance: 10)
                                        .onChanged { drag in
                                            guard !isPinchingZoom,
                                                  !isWhiteBalancePanelOpen,
                                                  !isDraggingSpotWB else { return }
                                            handleViewfinderDragChanged(drag, in: viewfinderSize)
                                        }
                                        .onEnded { _ in
                                            handleViewfinderDragEnded()
                                        },
                                    including: isWhiteBalancePanelOpen ? .none : .all
                                )
                                .simultaneousGesture(
                                    LongPressGesture(minimumDuration: 0.35, maximumDistance: 10)
                                        .sequenced(before: DragGesture(minimumDistance: 0))
                                        .onChanged { value in
                                            guard !isDraggingViewfinderExposure,
                                                  !isPinchingZoom,
                                                  !isWhiteBalancePanelOpen else { return }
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
                                        },
                                    including: isWhiteBalancePanelOpen ? .none : .all
                                )
                        }

                        if !camera.cameraAuthorized || !camera.hasReceivedFirstFrame {
                            if camera.permissionErrorMessage != nil || !camera.cameraAuthorized {
                                ContentUnavailableView {
                                    Label(
                                        L10n.tr(camera.permissionErrorMessage == nil ? "camera.starting" : "camera.unavailable"),
                                        systemImage: "camera.fill"
                                    )
                                } description: {
                                    if let message = camera.permissionErrorMessage {
                                        Text(message)
                                    }
                                } actions: {
                                    if !camera.cameraAuthorized && camera.permissionErrorMessage != nil {
                                        Button(L10n.tr("common.open_settings")) {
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

                        if let wbPt = spotWBReticlePoint {
                            let labelClampedX = min(viewfinderWidth - 78, max(78, wbPt.x))
                            SpotWhiteBalanceReticle(
                                sampledColor: spotWBReticleColor,
                                statusLabel: spotWBReticleLabel,
                                isWarning: spotWBReticleIsWarning,
                                isDragging: isDraggingSpotWB,
                                labelBelow: wbPt.y < 92,
                                labelXOffset: labelClampedX - wbPt.x
                            )
                            .id(spotWBReticleID)
                            .position(x: wbPt.x, y: wbPt.y)
                            .transaction { if isDraggingSpotWB { $0.animation = nil } }
                            .allowsHitTesting(false)
                        }

                        Color.black
                            .opacity(shutterFlashOpacity)
                            .allowsHitTesting(false)

                        VStack(spacing: 8) {
                            ZStack(alignment: .top) {
                                topViewfinderStatusBadges
                                    .frame(maxWidth: .infinity)

                                if camera.captureConfig.showHistogram
                                    && camera.cameraAuthorized
                                    && camera.hasReceivedFirstFrame
                                    && !camera.isHoldingOriginalBypass
                                    && !isDraggingSpotWB
                                    && camera.saveFeedbackMessage == nil {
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
                                                Haptics.tap()
                                                camera.toggleHistogram()
                                            }
                                        )
                                    }
                                    .padding(.trailing, 10)
                                }
                            }

                            Spacer()

                            if isTwoDPanelExpanded && selectedControl == .whiteBalance {
                                floatingWhiteBalanceSurface
                                    .padding(.horizontal, 12)
                                    .padding(.bottom, 8)
                                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                            } else if isTwoDPanelExpanded && selectedControl == .splitToning {
                                floatingSplitToningSurface
                                    .padding(.horizontal, 12)
                                    .padding(.bottom, 8)
                                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                            } else {
                                zoomControlSlot
                                    .padding(.bottom, isZoomRulerVisible ? 10 : 12)
                            }
                        }
                        .padding(.top, 10)
                    }
                    .frame(width: viewfinderWidth, height: viewfinderHeight)
                    .clipped()

                    nativePrimaryControlDeck
                        .padding(.top, 8)

                    Spacer(minLength: 6)

                    nativeBottomShutterDeck
                        .padding(.horizontal, 28)
                        .padding(.bottom, max(6, proxy.safeAreaInsets.bottom > 0 ? 4 : 12))
                }
            }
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
            updateIdleTimer()
        }
        .onDisappear {
            focusDismissTask?.cancel()
            spotWBDismissTask?.cancel()
            zoomRulerDismissTask?.cancel()
            UIApplication.shared.isIdleTimerDisabled = false
            camera.stopSession()
        }
        .onChange(of: isWhiteBalancePanelOpen) { _, open in
            if !open {
                spotWBDismissTask?.cancel()
                isSpotWhiteBalanceTapMode = false
                isDraggingSpotWB = false
                lastSpotWBSamplePoint = nil
                lastSpotWBKelvinBucket = nil
                spotWBReticlePoint = nil
            }
        }
        .onChange(of: camera.isSessionRunning) { _, _ in
            updateIdleTimer()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                camera.refreshPermissionStatuses()
            }
            syncSessionPauseState(phase: newPhase)
        }
        .onChange(of: isShowingGallery) { _, showing in
            syncSessionPauseState()
            if !showing {
                camera.refreshLatestCapturePreviewFromStore()
            }
        }
        .onChange(of: isShowingPhotoLabFromPresets) { _, _ in
            syncSessionPauseState()
        }
        .onChange(of: isShowingSettings) { _, _ in
            syncSessionPauseState()
        }
        .onChange(of: showsAppleAlgorithmStrength) { _, shows in
            if shows {
                isTwoDPanelExpanded = false
                selectedControl = .deepFusion
            } else if selectedControl == .deepFusion {
                selectedControl = .brightness
            }
        }
        .onChange(of: camera.presetStore.liveRecipe.isMonochrome || camera.presetStore.liveRecipe.pipeline.isInherentMonochrome) { _, isMono in
            if isMono && selectedControl == .saturation {
                selectedControl = showsAppleAlgorithmStrength ? .deepFusion : .brightness
            }
        }
        .sheet(isPresented: $isShowingSettings) {
            CameraSettingsSheetView(
                camera: camera,
                showGrid: $showGrid
            )
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $isShowingPresetSheet) {
            PresetPickerSheet(
                presetStore: camera.presetStore,
                isProRAWActive: isProRAWActive,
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
                initialPresetTitleOverride: camera.presetStore.hasLiveRecipeModifications ? camera.presetStore.activePreset.name : nil,
                initialHDRModeOverride: camera.captureConfig.hdrMode
            )
        }
        .alert(L10n.tr("camera.save_preset_title"), isPresented: $isShowingQuickSaveAlert) {
            TextField(L10n.tr("camera.preset_name_placeholder"), text: $quickSavePresetName)
            Button(L10n.tr("common.cancel"), role: .cancel) {
                Haptics.tap()
            }
            Button(L10n.tr("common.save")) {
                commitQuickSaveLivePreset()
            }
        } message: {
            Text(L10n.tr("camera.save_preset_message"))
        }
    }

    private var nativeTopBar: some View {
        let isRaw = camera.captureConfig.formatMode.isRAW
        let isEVModified = abs(camera.exposureBias) >= 0.05
        let isEVSelected = (selectedControl == .brightness && !isTwoDPanelExpanded)
        let superSamplingEnabled = camera.captureConfig.superSamplingZoomEnabled
        let hdrMode = camera.captureConfig.hdrMode
        let hdrEnabled = hdrMode.isEnabled
        let useCenteredOverlay = dynamicTypeSize <= .xxLarge && !isEVModified && camera.captureConfig.formatMode != .proRAW

        let leadingCluster = HStack(spacing: 2) {
            Button {
                Haptics.tap()
                camera.cycleFlashMode()
            } label: {
                Image(systemName: flashSymbolName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(camera.flashMode == .off ? .white : Color.appleCameraYellow)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.90))
            .accessibilityLabel(L10n.tr("camera.flash"))
            .accessibilityValue(flashAccessibilityValue)

            Button {
                Haptics.tap()
                isZoomRulerVisible = false
                selectedControl = .brightness
                isTwoDPanelExpanded = false
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "plusminus")
                        .font(.subheadline.weight(.medium))
                    if isEVModified {
                        Text(String(format: "%+.1f", camera.exposureBias))
                            .font(.caption.weight(.semibold))
                            .fontDesign(.rounded)
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .foregroundStyle((isEVModified || isEVSelected) ? Color.appleCameraYellow : .white)
                .padding(.horizontal, isEVModified ? 8 : 0)
                .padding(.vertical, isEVModified ? 5 : 0)
                .background(
                    Capsule()
                        .fill(isEVModified ? Color.appleCameraYellow.opacity(0.16) : Color.clear)
                )
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.90))
            .contextMenu {
                if isEVModified {
                    Button {
                        Haptics.detent()
                        camera.setExposureBias(0.0)
                    } label: {
                        Label(L10n.tr("camera.ev_reset_zero"), systemImage: "arrow.counterclockwise")
                    }
                }
            }
            .accessibilityLabel(L10n.tr("camera.ev"))
            .accessibilityValue(formattedValue(for: .brightness))
            .accessibilityAddTraits(isEVSelected ? .isSelected : [])
        }

        let centerSpecCapsule = HStack(spacing: 0) {
            Menu {
                Section(L10n.tr("camera.format")) {
                    ForEach(CaptureFormatMode.allCases, id: \.self) { mode in
                        let supported = isFormatSupported(mode)
                        Button {
                            Haptics.tap()
                            camera.setCaptureFormat(mode)
                        } label: {
                            HStack {
                                Text(supported ? mode.displayTitle : L10n.fmt("camera.format_unsupported_fmt", mode.shortBadge))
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
                    .font(.caption.weight(.semibold))
                    .fontDesign(.rounded)
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(isRaw ? Color.appleCameraYellow : .white.opacity(0.92))
                    .contentTransition(.identity)
                    .transaction { $0.animation = nil }
                    .padding(.leading, 10)
                    .padding(.trailing, 7)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L10n.tr("camera.format"))
            .accessibilityValue(camera.captureConfig.formatMode.shortBadge)

            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(width: 0.5, height: 14)

            Button {
                Haptics.tap()
                camera.toggleSuperSamplingZoom()
            } label: {
                Text(superSamplingEnabled ? "48MP" : "24MP")
                    .font(.caption.weight(.semibold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(superSamplingEnabled ? Color.appleCameraYellow : .white.opacity(0.76))
                    .contentTransition(.identity)
                    .transaction { $0.animation = nil }
                    .padding(.horizontal, 8)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.92))
            .contextMenu {
                Section(L10n.tr("camera.super_res")) {
                    Button {
                        Haptics.tap()
                        camera.setSuperSamplingZoomEnabled(true)
                    } label: {
                        HStack {
                            Text(L10n.tr("camera.super_res_48mp"))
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
                            Text(L10n.tr("camera.standard_24mp"))
                            if !superSamplingEnabled {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }

                Section(L10n.tr("camera.output_1_5x")) {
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
            .accessibilityLabel(L10n.tr("camera.super_res"))
            .accessibilityValue(L10n.tr(superSamplingEnabled ? "camera.48mp_on_a11y" : "camera.24mp_a11y"))

            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(width: 0.5, height: 14)

            Button {
                Haptics.tap()
                camera.togglePhotoHDR()
            } label: {
                Text(hdrMode.shortBadge)
                    .font(.caption.weight(.semibold))
                    .fontDesign(.rounded)
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(hdrEnabled ? Color.appleCameraYellow : .white.opacity(0.68))
                    .contentTransition(.identity)
                    .transaction { $0.animation = nil }
                    .padding(.leading, 7)
                    .padding(.trailing, 10)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.92))
            .contextMenu {
                Section(L10n.tr("camera.hdr")) {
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
            .accessibilityLabel(L10n.tr("camera.hdr"))
            .accessibilityValue(hdrMode.displayTitle)
        }
        .background(
            Capsule()
                .fill(Color(uiColor: .tertiarySystemFill))
                .frame(height: 30)
        )

        let trailingCluster = HStack(spacing: 2) {
            Button {
                Haptics.tap()
                showGrid.toggle()
            } label: {
                Image(systemName: "grid")
                    .font(.body.weight(.medium))
                    .foregroundStyle(showGrid ? Color.appleCameraYellow : .white)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.90))
            .accessibilityLabel(L10n.tr("camera.grid"))
            .accessibilityValue(L10n.tr(showGrid ? "common.on" : "common.off"))
            .accessibilityAddTraits(showGrid ? .isSelected : [])

            Button {
                Haptics.tap()
                isShowingSettings = true
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.90))
            .accessibilityLabel(L10n.tr("camera.settings"))
        }

        return Group {
            if useCenteredOverlay {
                HStack(spacing: 4) {
                    leadingCluster
                    Spacer(minLength: 4)
                    trailingCluster
                }
                .overlay(alignment: .center) {
                    centerSpecCapsule
                }
            } else {
                HStack(spacing: 4) {
                    leadingCluster
                    Spacer(minLength: 4)
                    centerSpecCapsule
                    Spacer(minLength: 4)
                    trailingCluster
                }
            }
        }
    }

    @ViewBuilder
    private var topViewfinderStatusBadges: some View {
        if camera.isHoldingOriginalBypass {
            Text(L10n.tr("common.original"))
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
                        camera.requestPhotoLibraryPermissionOrOpenSettings()
                    } label: {
                        Text(L10n.tr("common.enable"))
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
        } else if isWhiteBalanceSpotPickerActive && !isDraggingSpotWB {
            HStack(spacing: 6) {
                Image(systemName: "eyedropper")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.appleCameraYellow)
                Text(L10n.tr("camera.spot_wb_hint"))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .viewfinderScrimSurface(in: Capsule(), opacity: 0.72)
            .transition(.opacity)
        } else if hasNonNeutralPreset {
            Button {
                Haptics.tap()
                isShowingPresetSheet = true
            } label: {
                HStack(spacing: 6) {
                    Text(L10n.presetDisplayName(camera.presetStore.activePreset.name))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize()
                    if camera.presetStore.hasLiveRecipeModifications {
                        Circle()
                            .fill(Color.appleCameraYellow)
                            .frame(width: 5, height: 5)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .viewfinderScrimSurface(in: Capsule(), opacity: 0.68)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
            .accessibilityLabel(L10n.fmt("camera.preset_current_fmt", L10n.presetDisplayName(camera.presetStore.activePreset.name)))
            .transition(.opacity)
        }
    }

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
                .viewfinderScrimSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous), opacity: 0.80)
                .padding(.horizontal, 16)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
            } else {
                HStack(spacing: 8) {
                    if hasAnyLiveAdjustment {
                        Color.clear
                            .frame(width: 44, height: 1)
                            .allowsHitTesting(false)
                    }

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
                        .accessibilityLabel(L10n.tr("camera.reset_all"))
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .transition(.opacity)
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 10, coordinateSpace: .global)
                .onChanged { drag in
                    if !isDraggingZoomBar {
                        guard !isZoomRulerVisible,
                              abs(drag.translation.width) > abs(drag.translation.height) * 1.35 else { return }
                        isDraggingZoomBar = true
                        zoomBarDragStartZoom = camera.currentZoomFactor
                        zoomBarDragStartOffsetX = drag.translation.width
                        let startT = normalizedZoomProgress(for: camera.currentZoomFactor)
                        lastPinchNormT = startT
                        lastPinchLogBucket = Int((startT * 40.0).rounded())
                        lastPinchDetentAnchor = nearestZoomAnchor(forNormalizedT: startT, radius: 0.026)
                        zoomRulerDismissTask?.cancel()
                        isZoomRulerVisible = true
                        Haptics.prepareZoomDial()
                        Haptics.soft()
                    }
                    let effectiveDx = drag.translation.width - zoomBarDragStartOffsetX
                    let ratio = Double(effectiveDx / 250.0)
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
                    lastPinchNormT = nil
                    scheduleZoomRulerDismiss(afterSeconds: 1.6)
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

                    Button {
                        if isSelected {
                            Haptics.soft()
                            isZoomRulerVisible = true
                            scheduleZoomRulerDismiss(afterSeconds: 3.0)
                        } else {
                            Haptics.tap()
                            camera.setZoomFactor(opt.zoomFactor, animated: true)
                        }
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
                            .frame(minWidth: 40, minHeight: 36)
                            .padding(.horizontal, isSelected ? 4 : 0)
                            .background(
                                Capsule()
                                    .fill(isSelected ? Color(white: 0.22, opacity: 0.94) : Color.clear)
                            )
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(CameraPressButtonStyle(pressedScale: 0.92))
                    .accessibilityLabel(L10n.fmt("camera.zoom_switch_fmt", opt.label))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 3)
            .background(
                Capsule()
                    .fill(Color.black.opacity(0.58))
                    .frame(height: 42)
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                    .frame(height: 42)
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
                        .viewfinderScrimSurface(in: Capsule(), opacity: 0.72, borderOpacity: 0.22)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
                .accessibilityLabel(L10n.fmt("camera.zoom_ruler_a11y_fmt", ZoomSuperSamplingPlan.formatZoomLabel(camera.currentZoomFactor)))
            }
        }
    }

    private var floatingWhiteBalanceSurface: some View {
        let sideWidth = min(72, max(50, wbRowSideWidth))
        let isManualWB = !camera.isAutoWhiteBalance
        let isTempModified = isManualWB && abs(camera.whiteBalanceTemperature - 5200.0) >= 50.0
        let isTintModified = isManualWB && abs(camera.whiteBalanceTint) >= 1.0

        return VStack(spacing: 4) {
            HStack(spacing: 10) {
                Text(L10n.tr("camera.wb_temp"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(width: sideWidth, alignment: .leading)

                PrecisionRulerSlider(
                    value: Binding(
                        get: { camera.whiteBalanceTemperature },
                        set: { nextTemp in
                            clearSpotWhiteBalanceReticle()
                            camera.setManualWhiteBalance(temperature: nextTemp)
                        }
                    ),
                    range: 2500.0...8500.0,
                    baseline: 5200.0,
                    accentGradient: [
                        Color(red: 0.34, green: 0.68, blue: 1.0).opacity(0.85),
                        Color.white.opacity(0.55),
                        Color(red: 1.0, green: 0.72, blue: 0.28).opacity(0.88)
                    ],
                    showsActiveHighlight: isManualWB,
                    onDoubleTapReset: {
                        clearSpotWhiteBalanceReticle()
                        camera.setManualWhiteBalance(temperature: 5200.0)
                    }
                )
                .accessibilityLabel(L10n.tr("camera.wb_temp"))
                .accessibilityValue(wbTemperatureLabel)

                Button {
                    Haptics.detent()
                    clearSpotWhiteBalanceReticle()
                    camera.setManualWhiteBalance(temperature: 5200.0)
                } label: {
                    Text(wbTemperatureLabel)
                        .font(.footnote.weight(.semibold))
                        .fontDesign(.rounded)
                        .monospacedDigit()
                        .foregroundStyle(isTempModified ? Color.appleCameraYellow : .white.opacity(0.78))
                        .lineLimit(1)
                        .frame(width: sideWidth, height: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
                .accessibilityLabel(L10n.tr("camera.wb_reset_temp"))
                .accessibilityValue(wbTemperatureLabel)
            }
            .frame(height: 44)

            HStack(spacing: 10) {
                Text(L10n.tr("camera.wb_tint"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(width: sideWidth, alignment: .leading)

                PrecisionRulerSlider(
                    value: Binding(
                        get: { camera.whiteBalanceTint },
                        set: { nextTint in
                            clearSpotWhiteBalanceReticle()
                            camera.setManualWhiteBalance(tint: nextTint)
                        }
                    ),
                    range: -100.0...100.0,
                    baseline: 0.0,
                    accentGradient: [
                        Color(red: 0.30, green: 0.84, blue: 0.50).opacity(0.85),
                        Color.white.opacity(0.55),
                        Color(red: 0.96, green: 0.40, blue: 0.78).opacity(0.85)
                    ],
                    showsActiveHighlight: isManualWB,
                    onDoubleTapReset: {
                        clearSpotWhiteBalanceReticle()
                        camera.setManualWhiteBalance(tint: 0.0)
                    }
                )
                .accessibilityLabel(L10n.tr("camera.wb_tint"))
                .accessibilityValue(wbTintLabel)

                Button {
                    Haptics.detent()
                    clearSpotWhiteBalanceReticle()
                    camera.setManualWhiteBalance(tint: 0.0)
                } label: {
                    Text(wbTintLabel)
                        .font(.footnote.weight(.semibold))
                        .fontDesign(.rounded)
                        .monospacedDigit()
                        .foregroundStyle(isTintModified ? Color.appleCameraYellow : .white.opacity(0.78))
                        .lineLimit(1)
                        .frame(width: sideWidth, height: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
                .accessibilityLabel(L10n.tr("camera.wb_reset_tint"))
                .accessibilityValue(wbTintLabel)
            }
            .frame(height: 44)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(white: 0.08, opacity: 0.92), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
        )
    }

    private var floatingSplitToningSurface: some View {
        let clampedWheel = min(116, max(86, splitWheelDiameter))

        return VStack(spacing: 8) {
            HStack(spacing: 24) {
                ColorGradingWheel(
                    rgbTint: Binding(
                        get: { camera.presetStore.liveRecipe.shadowTint },
                        set: { val in camera.presetStore.updateLiveRecipe { $0.shadowTint = val } }
                    ),
                    title: L10n.tr("ctrl.shadows"),
                    diameter: clampedWheel
                )

                ColorGradingWheel(
                    rgbTint: Binding(
                        get: { camera.presetStore.liveRecipe.highlightTint },
                        set: { val in camera.presetStore.updateLiveRecipe { $0.highlightTint = val } }
                    ),
                    title: L10n.tr("ctrl.highlights"),
                    diameter: clampedWheel
                )
            }

            HStack(spacing: 10) {
                Text(L10n.tr("camera.split_balance"))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white.opacity(0.76))
                    .fixedSize()

                PrecisionRulerSlider(
                    value: Binding(
                        get: { camera.presetStore.liveRecipe.splitBalance },
                        set: { val in camera.presetStore.updateLiveRecipe { $0.splitBalance = val } }
                    ),
                    range: 0.15...0.85,
                    baseline: 0.50,
                    presetAnchor: camera.presetStore.activePreset.recipe.splitBalance,
                    onDoubleTapReset: {
                        let baseBalance = camera.presetStore.activePreset.recipe.splitBalance
                        camera.presetStore.updateLiveRecipe { $0.splitBalance = baseBalance }
                    }
                )
                .accessibilityLabel(L10n.tr("camera.split_balance_a11y"))

                Text(formattedPercent((camera.presetStore.liveRecipe.splitBalance - 0.5) / 0.35 * 100.0))
                    .font(.footnote.weight(.semibold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .foregroundStyle(
                        abs(camera.presetStore.liveRecipe.splitBalance - camera.presetStore.activePreset.recipe.splitBalance) > 0.01
                            ? Color.appleCameraYellow
                            : .white.opacity(0.72)
                    )
                    .frame(width: 38, alignment: .trailing)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(white: 0.08, opacity: 0.92), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
        )
    }

    private var nativePrimaryControlDeck: some View {
        VStack(spacing: 4) {
            ScrollViewReader { dialProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(visiblePrimaryControls) { control in
                            let isSelected = (selectedControl == control)
                            let isModified = isControlModified(control)

                            Button {
                                Haptics.tap()
                                isZoomRulerVisible = false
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
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: control.symbol)
                                        .font(.footnote.weight(isSelected ? .semibold : .regular))
                                        .symbolRenderingMode(.hierarchical)

                                    Text(displayTitle(for: control))
                                        .font(.footnote.weight(isSelected ? .semibold : .medium))
                                        .lineLimit(1)
                                        .fixedSize()

                                    if isModified {
                                        Circle()
                                            .fill(Color.appleCameraYellow)
                                            .frame(width: 5, height: 5)
                                    }
                                }
                                .foregroundStyle(
                                    isSelected
                                        ? Color.appleCameraYellow
                                        : (isModified ? .white : .white.opacity(0.82))
                                )
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(
                                    Capsule()
                                        .fill(isSelected ? Color.appleCameraYellow.opacity(0.18) : Color(uiColor: .tertiarySystemFill))
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            isSelected
                                                ? Color.appleCameraYellow.opacity(0.55)
                                                : (isModified ? Color.white.opacity(0.24) : Color.white.opacity(0.08)),
                                            lineWidth: isSelected ? 1.0 : 0.5
                                        )
                                )
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
                            .contextMenu {
                                if isModified {
                                    Button(role: .destructive) {
                                        Haptics.detent()
                                        resetSingleControl(control)
                                    } label: {
                                        Label(L10n.fmt("camera.reset_single_fmt", displayTitle(for: control)), systemImage: "arrow.uturn.backward")
                                    }
                                }
                                if camera.presetStore.hasLiveRecipeModifications {
                                    Button {
                                        Haptics.tap()
                                        prepareQuickSaveAlert()
                                    } label: {
                                        Label(L10n.tr("camera.save_preset_ellipsis"), systemImage: "plus.circle")
                                    }
                                }
                                if hasAnyLiveAdjustment {
                                    Button(role: .destructive) {
                                        Haptics.detent()
                                        resetAllLiveAdjustments()
                                    } label: {
                                        Label(L10n.tr("camera.reset_all"), systemImage: "arrow.counterclockwise")
                                    }
                                }
                            }
                            .accessibilityLabel(displayTitle(for: control))
                            .accessibilityValue(accessibilityValue(for: control))
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .id(control)
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .onChange(of: selectedControl) { _, newControl in
                    withAnimation(.snappy(duration: 0.22)) {
                        dialProxy.scrollTo(newControl, anchor: .center)
                    }
                }
            }
            .frame(height: 44)

            if selectedControl == .whiteBalance {
                whiteBalanceInlineBar
                    .padding(.horizontal, 16)
            } else if selectedControl == .splitToning {
                splitToningInlineBar
                    .padding(.horizontal, 16)
            } else {
                oneDimensionalRulerRow
                    .padding(.horizontal, 16)
            }
        }
    }

    private var oneDimensionalRulerRow: some View {
        let currentModified = isControlModified(selectedControl)
        return HStack(spacing: 10) {
            Button {
                Haptics.detent()
                resetSingleControl(selectedControl)
            } label: {
                Text(formattedValue(for: selectedControl))
                    .font(.subheadline.weight(.semibold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .foregroundStyle(currentModified ? Color.appleCameraYellow : .white.opacity(0.78))
                    .frame(width: valueReadoutMinWidth, height: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
            .accessibilityLabel(L10n.fmt("camera.reset_single_fmt", displayTitle(for: selectedControl)))
            .accessibilityValue(formattedValue(for: selectedControl))

            PrecisionRulerSlider(
                value: binding(for: selectedControl),
                range: range(for: selectedControl),
                baseline: neutralOrigin(for: selectedControl),
                presetAnchor: baselineValue(for: selectedControl),
                onDoubleTapReset: {
                    resetSingleControl(selectedControl)
                }
            )
            .id(selectedControl)
            .accessibilityLabel(displayTitle(for: selectedControl))
            .accessibilityValue(formattedValue(for: selectedControl))

            Color.clear
                .frame(width: valueReadoutMinWidth, height: 44)
                .allowsHitTesting(false)
        }
        .frame(height: 44)
    }

    private var whiteBalanceInlineBar: some View {
        HStack(spacing: 8) {
            Button {
                Haptics.tap()
                isTwoDPanelExpanded.toggle()
            } label: {
                Label(
                    L10n.tr(isTwoDPanelExpanded ? "common.hide" : "camera.wb_summary_temp_tint"),
                    systemImage: isTwoDPanelExpanded ? "chevron.down" : "thermometer.medium"
                )
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
            .accessibilityLabel(L10n.tr("camera.wb_panel_toggle"))

            Text(wbSummaryString)
                .font(.footnote.weight(.medium))
                .fontDesign(.rounded)
                .monospacedDigit()
                .foregroundStyle(camera.isAutoWhiteBalance ? .white.opacity(0.72) : Color.appleCameraYellow)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            Spacer(minLength: 4)

            Button {
                Haptics.tap()
                if !isTwoDPanelExpanded {
                    isTwoDPanelExpanded = true
                    isSpotWhiteBalanceTapMode = true
                } else {
                    isSpotWhiteBalanceTapMode.toggle()
                }
            } label: {
                Image(systemName: "eyedropper")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(isWhiteBalanceSpotPickerActive ? Color.appleCameraYellow : .white.opacity(0.88))
                    .frame(width: 34, height: 30)
                    .background(
                        Capsule()
                            .fill(isWhiteBalanceSpotPickerActive ? Color.appleCameraYellow.opacity(0.18) : Color(uiColor: .tertiarySystemFill))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isWhiteBalanceSpotPickerActive ? Color.appleCameraYellow.opacity(0.55) : Color.clear,
                                lineWidth: 0.75
                            )
                    )
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
            .accessibilityLabel(L10n.tr("camera.spot_wb_toggle"))
            .accessibilityValue(L10n.tr(isWhiteBalanceSpotPickerActive ? "common.on" : "common.off"))
            .accessibilityAddTraits(isWhiteBalanceSpotPickerActive ? .isSelected : [])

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
                Text(L10n.tr("common.auto"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(camera.isAutoWhiteBalance ? Color.appleCameraYellow : .white.opacity(0.88))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        Capsule()
                            .fill(camera.isAutoWhiteBalance ? Color.appleCameraYellow.opacity(0.18) : Color(uiColor: .tertiarySystemFill))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                camera.isAutoWhiteBalance ? Color.appleCameraYellow.opacity(0.55) : Color.clear,
                                lineWidth: 0.75
                            )
                    )
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
        }
        .frame(height: 44)
    }

    private var splitToningInlineBar: some View {
        HStack(spacing: 8) {
            Button {
                Haptics.tap()
                isTwoDPanelExpanded.toggle()
            } label: {
                Label(
                    L10n.tr(isTwoDPanelExpanded ? "common.hide" : "ctrl.split_tone"),
                    systemImage: isTwoDPanelExpanded ? "chevron.down" : "circle.hexagongrid"
                )
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))

            Spacer(minLength: 4)
        }
        .frame(height: 44)
    }

    private var nativeBottomShutterDeck: some View {
        let thumbSize = min(56, max(48, galleryThumbSize))
        let outerRing = min(84, max(68, shutterOuterSize))
        let innerDisc = min(68, max(54, shutterInnerSize))

        return HStack {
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
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color(uiColor: .secondarySystemFill))
                                Image(systemName: "photo")
                                    .font(.title3.weight(.medium))
                                    .foregroundStyle(.white.opacity(0.88))
                            }
                        }
                    }
                    .frame(width: thumbSize, height: thumbSize)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(.white.opacity(0.20), lineWidth: 0.75)
                    )
                }
                .buttonStyle(CameraPressButtonStyle(pressedScale: 0.92))
                .accessibilityLabel(L10n.tr(camera.lastGradedThumbnail == nil ? "camera.open_gallery" : "camera.view_photos"))

                if camera.developingPhotoCount > 0 {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.75)
                        .frame(width: thumbSize, height: thumbSize)
                        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .allowsHitTesting(false)
                }
            }

            Spacer()

            Button {
                triggerShutter()
            } label: {
                EmptyView()
            }
            .buttonStyle(
                NativeShutterButtonStyle(
                    outerSize: outerRing,
                    innerSize: innerDisc,
                    isCapturing: camera.isCapturingPhoto
                )
            )
            .disabled(!camera.isSessionRunning || camera.isCapturingPhoto)
            .opacity(camera.isSessionRunning ? 1.0 : 0.45)
            .accessibilityLabel(L10n.tr("camera.take_photo"))

            Spacer()

            Button {
                Haptics.tap()
                isShowingPresetSheet = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    ZStack {
                        Circle()
                            .fill(Color(uiColor: .secondarySystemFill))
                        Image(systemName: "camera.filters")
                            .font(.title3.weight(.medium))
                            .foregroundStyle(hasNonNeutralPreset ? Color.appleCameraYellow : Color.white.opacity(0.92))
                    }
                    .frame(width: thumbSize, height: thumbSize)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                hasNonNeutralPreset ? Color.appleCameraYellow.opacity(0.55) : Color.white.opacity(0.16),
                                lineWidth: hasNonNeutralPreset ? 1.0 : 0.75
                            )
                    )

                    if camera.presetStore.hasLiveRecipeModifications {
                        Circle()
                            .fill(Color.appleCameraYellow)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().strokeBorder(Color.black, lineWidth: 1.5))
                            .offset(x: -2, y: 2)
                    }
                }
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.92))
            .contextMenu {
                Section(L10n.tr("camera.preset_menu_title")) {
                    Button {
                        Haptics.tap()
                        camera.presetStore.applyNeutralLook()
                    } label: {
                        HStack {
                            Text(BuiltinPresets.neutral.name)
                            if camera.presetStore.activePresetID == BuiltinPresets.neutralID {
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    ForEach(camera.presetStore.userPresets) { preset in
                        Button {
                            Haptics.tap()
                            camera.presetStore.activePresetID = preset.id
                        } label: {
                            HStack {
                                Text(L10n.presetDisplayName(preset.name))
                                if camera.presetStore.activePresetID == preset.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }

                    ForEach(BuiltinPresets.filmPresets) { preset in
                        Button {
                            Haptics.tap()
                            camera.presetStore.activePresetID = preset.id
                        } label: {
                            HStack {
                                Text(preset.name)
                                if camera.presetStore.activePresetID == preset.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                Section {
                    if camera.presetStore.hasLiveRecipeModifications {
                        Button {
                            Haptics.tap()
                            prepareQuickSaveAlert()
                        } label: {
                            Label(L10n.tr("camera.save_preset_ellipsis"), systemImage: "plus.circle")
                        }
                    }

                    Button {
                        Haptics.tap()
                        isShowingPhotoLabFromPresets = true
                    } label: {
                        Label(L10n.tr("camera.open_lab"), systemImage: "slider.horizontal.3")
                    }
                }
            }
            .accessibilityLabel(L10n.tr("camera.presets_button"))
            .accessibilityValue(L10n.presetDisplayName(camera.presetStore.activePreset.name))
        }
    }

    private func handleSpotWhiteBalanceDragChanged(_ location: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let clampedPoint = CGPoint(
            x: min(size.width - 16, max(16, location.x)),
            y: min(size.height - 16, max(16, location.y))
        )

        if !isDraggingSpotWB {
            isDraggingSpotWB = true
            focusDismissTask?.cancel()
            focusReticlePoint = nil
            spotWBDismissTask?.cancel()
            spotWBReticleID = UUID()
            spotWBReticleColor = nil
            spotWBReticleLabel = nil
            spotWBReticleIsWarning = false
            lastSpotWBSamplePoint = nil
            lastSpotWBKelvinBucket = nil
            lastSpotWBSampleTime = 0
            Haptics.soft()
        }

        spotWBReticlePoint = clampedPoint

        let now = CFAbsoluteTimeGetCurrent()
        let movedDist: CGFloat = {
            guard let prev = lastSpotWBSamplePoint else { return .greatestFiniteMagnitude }
            return hypot(clampedPoint.x - prev.x, clampedPoint.y - prev.y)
        }()

        if lastSpotWBSamplePoint == nil || (now - lastSpotWBSampleTime >= 0.14 && movedDist >= 6.0) {
            lastSpotWBSampleTime = now
            lastSpotWBSamplePoint = clampedPoint
            requestSpotWhiteBalanceSample(at: clampedPoint, in: size, isContinuousDrag: true)
        }
    }

    private func handleSpotWhiteBalanceDragEnded(_ location: CGPoint, in size: CGSize) {
        guard isDraggingSpotWB, size.width > 0, size.height > 0 else { return }
        let clampedPoint = CGPoint(
            x: min(size.width - 16, max(16, location.x)),
            y: min(size.height - 16, max(16, location.y))
        )
        isDraggingSpotWB = false
        lastSpotWBSamplePoint = nil
        spotWBReticlePoint = clampedPoint
        requestSpotWhiteBalanceSample(at: clampedPoint, in: size, isContinuousDrag: false)
    }

    private func requestSpotWhiteBalanceSample(at point: CGPoint, in size: CGSize, isContinuousDrag: Bool) {
        let token = spotWBReticleID
        let norm = CGPoint(x: point.x / size.width, y: point.y / size.height)
        camera.sampleWhiteBalance(at: norm, viewfinderSize: size, isContinuousDrag: isContinuousDrag) { result in
            guard spotWBReticleID == token else { return }
            switch result {
            case .applied(let temp, let tint, let previewRGB):
                let k = Int((temp / 50.0).rounded() * 50.0)
                let t = Int(tint.rounded())
                let tintText = t == 0 ? "0" : (t < 0 ? "G\(abs(t))" : "M\(t)")
                spotWBReticleColor = Color(
                    red: Double(previewRGB.x),
                    green: Double(previewRGB.y),
                    blue: Double(previewRGB.z)
                )
                spotWBReticleLabel = "\(k)K · \(tintText)"
                spotWBReticleIsWarning = false

                if isContinuousDrag {
                    let bucket = k / 150
                    if lastSpotWBKelvinBucket != bucket {
                        lastSpotWBKelvinBucket = bucket
                        Haptics.tick()
                    }
                } else {
                    Haptics.detent()
                    scheduleSpotWBReticleDismiss(afterSeconds: 1.8, token: token)
                }

            case .tooDark:
                spotWBReticleColor = nil
                spotWBReticleLabel = L10n.tr("camera.spot_wb_too_dark")
                spotWBReticleIsWarning = true
                if !isContinuousDrag {
                    Haptics.warning()
                    scheduleSpotWBReticleDismiss(afterSeconds: 1.6, token: token)
                }

            case .clippedHighlights:
                spotWBReticleColor = nil
                spotWBReticleLabel = L10n.tr("camera.spot_wb_clipped")
                spotWBReticleIsWarning = true
                if !isContinuousDrag {
                    Haptics.warning()
                    scheduleSpotWBReticleDismiss(afterSeconds: 1.6, token: token)
                }

            case .unavailable:
                spotWBReticleColor = nil
                spotWBReticleLabel = L10n.tr("camera.spot_wb_unavailable")
                spotWBReticleIsWarning = true
                if !isContinuousDrag {
                    Haptics.warning()
                    scheduleSpotWBReticleDismiss(afterSeconds: 1.4, token: token)
                }
            }
        }
    }

    private func scheduleSpotWBReticleDismiss(afterSeconds seconds: Double, token: UUID) {
        spotWBDismissTask?.cancel()
        spotWBDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, !isDraggingSpotWB, spotWBReticleID == token else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                spotWBReticlePoint = nil
            }
        }
    }

    private func clearSpotWhiteBalanceReticle() {
        spotWBDismissTask?.cancel()
        if spotWBReticlePoint != nil {
            spotWBReticlePoint = nil
        }
    }

    @discardableResult
    private func dismissViewfinderOverlaysIfNeeded() -> Bool {
        var dismissed = false
        if isZoomRulerVisible {
            zoomRulerDismissTask?.cancel()
            isZoomRulerVisible = false
            dismissed = true
        }
        if isTwoDPanelExpanded {
            isTwoDPanelExpanded = false
            isSpotWhiteBalanceTapMode = false
            dismissed = true
        }
        if dismissed {
            Haptics.soft()
        }
        return dismissed
    }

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
            dismissViewfinderOverlaysIfNeeded()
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

    private func normalizedZoomProgress(for zoom: CGFloat) -> CGFloat {
        let safeMin = max(0.5, camera.minZoomFactor)
        let safeMax = max(safeMin + 0.01, camera.maxZoomFactor)
        let clamped = min(safeMax, max(safeMin, zoom))
        return CGFloat(log(Double(clamped / safeMin)) / log(Double(safeMax / safeMin)))
    }

    private var classicZoomAnchors: [CGFloat] {
        [1.0, 1.5, 2.0, 5.0, 10.0].filter {
            $0 >= camera.minZoomFactor - 0.01 && $0 <= camera.maxZoomFactor + 0.01
        }
    }

    private func nearestZoomAnchor(forNormalizedT t: CGFloat, radius: CGFloat) -> CGFloat? {
        for anchor in classicZoomAnchors {
            let anchorT = normalizedZoomProgress(for: anchor)
            if abs(t - anchorT) < radius {
                return anchor
            }
        }
        return nil
    }

    private func handlePinchZoomChanged(_ magnification: CGFloat) {
        if !isPinchingZoom {
            isPinchingZoom = true
            isDraggingViewfinderExposure = false
            pinchStartZoomFactor = camera.currentZoomFactor
            let startT = normalizedZoomProgress(for: camera.currentZoomFactor)
            lastPinchNormT = startT
            lastPinchLogBucket = Int((startT * 40.0).rounded())
            lastPinchDetentAnchor = nearestZoomAnchor(forNormalizedT: startT, radius: 0.026)
            zoomRulerDismissTask?.cancel()
            isDraggingSpotWB = false
            spotWBReticlePoint = nil
            isTwoDPanelExpanded = false
            isZoomRulerVisible = true
            Haptics.prepareZoomDial()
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
        let t = normalizedZoomProgress(for: target)
        let prevT = lastPinchNormT
        lastPinchNormT = t

        let enterRadius: CGFloat = 0.026
        let exitRadius: CGFloat = 0.042

        var hitAnchor: CGFloat? = nil
        if let currentAnchor = lastPinchDetentAnchor {
            let currentAnchorT = normalizedZoomProgress(for: currentAnchor)
            if abs(t - currentAnchorT) < exitRadius {
                hitAnchor = currentAnchor
                target = currentAnchor
            }
        }

        if hitAnchor == nil {
            if let entered = nearestZoomAnchor(forNormalizedT: t, radius: enterRadius) {
                hitAnchor = entered
                target = entered
            }
        }

        if let hitAnchor {
            if lastPinchDetentAnchor != hitAnchor {
                lastPinchDetentAnchor = hitAnchor
                lastPinchLogBucket = Int((normalizedZoomProgress(for: hitAnchor) * 40.0).rounded())
                Haptics.zoomDetent()
            }
        } else {
            let crossedAnchor: CGFloat? = {
                guard let prevT else { return nil }
                let low = min(prevT, t)
                let high = max(prevT, t)
                for anchor in classicZoomAnchors {
                    let at = normalizedZoomProgress(for: anchor)
                    if at > low && at < high && lastPinchDetentAnchor != anchor {
                        return anchor
                    }
                }
                return nil
            }()

            lastPinchDetentAnchor = nil
            let logBucket = Int((t * 40.0).rounded())
            if crossedAnchor != nil {
                lastPinchLogBucket = logBucket
                Haptics.zoomDetent()
            } else if logBucket != lastPinchLogBucket {
                lastPinchLogBucket = logBucket
                Haptics.zoomTick()
            }
        }

        camera.setZoomFactor(target, animated: false)
    }

    private func handlePinchZoomEnded() {
        guard isPinchingZoom else { return }
        isPinchingZoom = false
        lastPinchDetentAnchor = nil
        lastPinchNormT = nil
        scheduleZoomRulerDismiss(afterSeconds: 1.5)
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

    private func binding(for control: PrimaryCameraControl) -> Binding<Float> {
        switch control {
        case .deepFusion:
            return Binding(
                get: { camera.presetStore.liveRecipe.appleFusionStrength },
                set: { val in camera.presetStore.updateLiveRecipe { $0.appleFusionStrength = val } }
            )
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
        case .deepFusion:  return 0.0...1.0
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

    private func neutralOrigin(for control: PrimaryCameraControl) -> Float {
        switch control {
        case .deepFusion:  return 0.0
        case .brightness:  return 0.0
        case .whitePoint:  return 0.0
        case .blackPoint:  return 0.0
        case .highlights:  return 0.0
        case .shadows:     return 0.0
        case .contrast:    return 0.0
        case .saturation:  return 1.0
        case .whiteBalance, .splitToning: return 0.0
        }
    }

    private func baselineValue(for control: PrimaryCameraControl) -> Float {
        let base = camera.presetStore.activePreset.recipe
        switch control {
        case .deepFusion:  return base.appleFusionStrength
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
        case .deepFusion:  return live.appleFusionStrength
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

    private var wbTemperatureLabel: String {
        let k = Int((camera.whiteBalanceTemperature / 50.0).rounded() * 50.0)
        return "\(k)K"
    }

    private var wbTintLabel: String {
        let t = Int(camera.whiteBalanceTint.rounded())
        return t == 0 ? "0" : (t < 0 ? "G\(abs(t))" : "M\(t)")
    }

    private var wbSummaryString: String {
        return camera.isAutoWhiteBalance
            ? L10n.fmt("camera.wb_summary_auto_fmt", wbTemperatureLabel, wbTintLabel)
            : "\(wbTemperatureLabel) · \(wbTintLabel)"
    }

    private func formattedPercent(_ raw: Float) -> String {
        let rounded = Int(raw.rounded())
        if rounded == 0 { return "0" }
        return String(format: "%+d", rounded)
    }

    private func formattedValue(for control: PrimaryCameraControl) -> String {
        let v = currentValue(for: control)
        switch control {
        case .deepFusion:
            return String(format: "%.0f%%", v * 100.0)
        case .brightness:
            return abs(v) < 0.05 ? "0.0 EV" : String(format: "%+.1f EV", v)
        case .whitePoint:
            return formattedPercent((v / 0.25) * 100.0)
        case .blackPoint:
            return formattedPercent((v / 0.12) * 100.0)
        case .highlights:
            return formattedPercent((v / 0.85) * 100.0)
        case .shadows:
            return formattedPercent((v / 0.50) * 100.0)
        case .contrast:
            return formattedPercent(v * 100.0)
        case .saturation:
            return String(format: "%.0f%%", v * 100.0)
        case .whiteBalance, .splitToning:
            return ""
        }
    }

    private func accessibilityValue(for control: PrimaryCameraControl) -> String {
        switch control {
        case .whiteBalance:
            return wbSummaryString
        case .splitToning:
            return L10n.tr(isSplitToningModified ? "common.modified" : "common.default")
        default:
            return formattedValue(for: control)
        }
    }

    private func syncSessionPauseState(phase: ScenePhase? = nil) {
        let resolvedPhase = phase ?? scenePhase
        let shouldPause = (resolvedPhase != .active)
            || isShowingGallery
            || isShowingPhotoLabFromPresets
            || isShowingSettings
        camera.setSessionPaused(shouldPause)
        updateIdleTimer(phase: resolvedPhase)
    }

    private func updateIdleTimer(phase: ScenePhase? = nil) {
        let resolvedPhase = phase ?? scenePhase
        let shouldKeepScreenAwake = (resolvedPhase == .active)
            && !isShowingGallery
            && !isShowingPhotoLabFromPresets
            && !isShowingSettings
            && camera.isSessionRunning
        UIApplication.shared.isIdleTimerDisabled = shouldKeepScreenAwake
    }

    private func resetSingleControl(_ control: PrimaryCameraControl) {
        let base = camera.presetStore.activePreset.recipe
        switch control {
        case .deepFusion:
            camera.presetStore.updateLiveRecipe { $0.appleFusionStrength = base.appleFusionStrength }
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
            quickSavePresetName = L10n.fmt("camera.custom_preset_numbered_fmt", camera.presetStore.userPresets.count + 1)
        } else {
            quickSavePresetName = active.isBuiltIn
                ? L10n.fmt("camera.preset_tweak_fmt", active.name)
                : L10n.fmt("camera.preset_new_fmt", active.name)
        }
        isShowingQuickSaveAlert = true
    }

    private func commitQuickSaveLivePreset() {
        let recipeToSave = camera.presetStore.liveRecipe
        do {
            _ = try camera.presetStore.saveUserPresetFromPhotoGrade(
                name: quickSavePresetName,
                subtitle: L10n.tr("camera.live_preset_subtitle"),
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

    private var flashAccessibilityValue: String {
        switch camera.flashMode {
        case .off: return L10n.tr("common.off")
        case .auto: return L10n.tr("common.auto")
        case .on: return L10n.tr("common.on")
        @unknown default: return L10n.tr("common.off")
        }
    }

    private func isFormatSupported(_ mode: CaptureFormatMode) -> Bool {
        switch mode {
        case .heif, .jpeg: return true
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

private struct NativeShutterButtonStyle: ButtonStyle {
    let outerSize: CGFloat
    let innerSize: CGFloat
    let isCapturing: Bool

    func makeBody(configuration: Configuration) -> some View {
        let compressed = configuration.isPressed || isCapturing
        return ZStack {
            Circle()
                .strokeBorder(Color.white, lineWidth: 3.5)
                .frame(width: outerSize, height: outerSize)

            Circle()
                .fill(Color.white)
                .frame(width: innerSize, height: innerSize)
                .scaleEffect(compressed ? 0.86 : 1.0)
                .animation(.spring(duration: 0.16, bounce: 0.2), value: compressed)
        }
        .contentShape(Circle())
    }
}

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

private struct SpotWhiteBalanceReticle: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let sampledColor: Color?
    let statusLabel: String?
    let isWarning: Bool
    let isDragging: Bool
    let labelBelow: Bool
    let labelXOffset: CGFloat

    @State private var appeared = false

    var body: some View {
        let ringColor: Color = isWarning ? Color.orange : Color.appleCameraYellow
        let ringSize: CGFloat = isDragging ? 64 : 52

        ZStack {
            ZStack {
                Circle()
                    .strokeBorder(ringColor, lineWidth: isDragging ? 2.0 : 1.5)
                    .frame(width: ringSize, height: ringSize)
                    .background(
                        Circle()
                            .fill(Color.black.opacity(0.22))
                    )

                if isDragging {
                    VStack {
                        Rectangle().fill(ringColor).frame(width: 1.2, height: 7)
                        Spacer()
                        Rectangle().fill(ringColor).frame(width: 1.2, height: 7)
                    }
                    .frame(height: ringSize + 8)

                    HStack {
                        Rectangle().fill(ringColor).frame(width: 7, height: 1.2)
                        Spacer()
                        Rectangle().fill(ringColor).frame(width: 7, height: 1.2)
                    }
                    .frame(width: ringSize + 8)
                }
            }
            .scaleEffect((appeared || reduceMotion) ? 1.0 : 1.24)
            .animation(.snappy(duration: 0.16), value: isDragging)

            if let sampledColor {
                Circle()
                    .fill(sampledColor)
                    .frame(width: 14, height: 14)
                    .overlay(Circle().strokeBorder(.white.opacity(0.85), lineWidth: 1.0))
            } else {
                Image(systemName: "eyedropper")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ringColor)
            }

            if let statusLabel {
                Text(statusLabel)
                    .font(.caption.weight(.semibold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .foregroundStyle(isWarning ? .white : Color.appleCameraYellow)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .viewfinderScrimSurface(in: Capsule(), opacity: 0.78)
                    .offset(
                        x: labelXOffset,
                        y: labelBelow
                            ? (ringSize * 0.5 + (isDragging ? 24 : 20))
                            : -(ringSize * 0.5 + (isDragging ? 24 : 20))
                    )
            }
        }
        .opacity(appeared ? 0.96 : 0.35)
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.22, bounce: 0.15)) {
                appeared = true
            }
        }
    }
}

private struct NativeFocusExposureReticle: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
            .scaleEffect((appeared || reduceMotion) ? 1.0 : 1.32)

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
                Text(abs(exposureBias) < 0.05 ? "0.0 EV" : String(format: "%+.1f EV", exposureBias))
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
            withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.22, bounce: 0.15)) {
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
