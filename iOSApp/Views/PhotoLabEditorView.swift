#if os(iOS)
import SwiftUI
import PhotosUI
import UIKit
import simd
import CaloCore

public struct PhotoLabEditorView: View {
    @Environment(\.dismiss) private var dismiss

    public let presetStore: PresetStore
    public let renderPipeline: FilmRenderPipeline
    public let initialMasterImage: CGImage?
    public let initialPreviewPlaceholder: UIImage?
    public let initialReferenceFilename: String?
    public let targetCaptureItem: CapturedPhotoItem?
    public let captureStore: CapturedPhotoStore?

    private let initialRecipe: FilmRecipe
    private let initialHDRMode: PhotoHDRMode
    private let initialPresetBaseName: String

    @State private var workingRecipe: FilmRecipe
    @State private var workingHDRMode: PhotoHDRMode
    @State private var activePresetBaseName: String
    @State private var editingExistingUserPresetID: UUID?
    @State private var draftPresetName: String

    @State private var masterCGImage: CGImage?
    @State private var masterSDRCIImage: CIImage?
    @State private var masterHDRCIImage: CIImage?
    @State private var masterHasOpticalHDR: Bool = false
    @State private var originalMasterPreviewImage: UIImage?
    @State private var masterLayoutToken: Int = 0
    @State private var previewUIImage: UIImage?
    @State private var previewIsHDR: Bool = false
    @State private var previewHeadroom: Float = 1.0
    @State private var presetThumbnails: [UUID: UIImage] = [:]

    @State private var showHistogram: Bool = true
    @State private var histogramMode: HistogramDisplayMode = .rgbOverlay
    @State private var editorHistogram: ImageHistogram = .empty
    @State private var originalHistogram: ImageHistogram = .empty

    @State private var isPressingOriginal: Bool = false
    @State private var isComparingOriginalPinned: Bool = false
    @State private var activeTab: EditorModeTab = .tone
    @State private var activeColorToneSubmode: ColorToneSubmode = .wbMatrix
    @State private var selectedDialByTab: [EditorModeTab: AdjustmentDialID] = [
        .tone: .exposure,
        .color: .saturation,
        .calibration: .redHue,
        .character: .vignette
    ]

    @State private var pickedPhotoItem: PhotosPickerItem?
    @State private var exportedCubeURL: URL?
    @State private var masterRawData: Data?
    @State private var sharePayload: ShareSheetPayload?
    @State private var isExportingJPEG: Bool = false

    @State private var isSavingPhoto: Bool = false
    @State private var isShowingDiscardConfirm: Bool = false
    @State private var isShowingSaveAlert: Bool = false
    @State private var saveOverwritesCurrent: Bool = false
    @State private var savedBannerTitle: String?

    @State private var renderTask: Task<Void, Never>?
    @State private var presetThumbTask: Task<Void, Never>?

    private enum ColorToneSubmode: String, CaseIterable, Identifiable {
        case wbMatrix
        case splitTone
        var id: String { rawValue }

        var localizedTitle: String {
            switch self {
            case .wbMatrix:  return L10n.tr("lab.submode.wb")
            case .splitTone: return L10n.tr("lab.submode.split")
            }
        }
    }

    private var isPhotoEditMode: Bool {
        targetCaptureItem != nil && captureStore != nil
    }

    private var isShowingOriginal: Bool {
        isPressingOriginal || isComparingOriginalPinned
    }

    private var hasRecipeChangedFromInitial: Bool {
        workingRecipe != initialRecipe || workingHDRMode != initialHDRMode
    }

    private var hasAnyNonNeutralChange: Bool {
        workingRecipe != .neutral || workingHDRMode.isEnabled
    }

    public init(
        presetStore: PresetStore,
        renderPipeline: FilmRenderPipeline,
        initialMasterImage: CGImage?,
        initialReferenceFilename: String?,
        initialRecipeOverride: FilmRecipe? = nil,
        initialPresetTitleOverride: String? = nil,
        initialHDRModeOverride: PhotoHDRMode? = nil,
        targetCaptureItem: CapturedPhotoItem? = nil,
        captureStore: CapturedPhotoStore? = nil,
        initialPreviewPlaceholder: UIImage? = nil
    ) {
        self.presetStore = presetStore
        self.renderPipeline = renderPipeline
        self.initialMasterImage = initialMasterImage
        self.initialPreviewPlaceholder = initialPreviewPlaceholder
        self.initialReferenceFilename = initialReferenceFilename
        self.targetCaptureItem = targetCaptureItem
        self.captureStore = captureStore

        let active = presetStore.activePreset
        let baseRecipe = initialRecipeOverride ?? active.recipe
        let resolvedBaseName: String = {
            if let custom = initialPresetTitleOverride, !custom.isEmpty {
                return L10n.presetDisplayName(custom)
            }
            return active.name
        }()
        let baseDraftTitle: String = {
            if let customTitle = initialPresetTitleOverride,
               !customTitle.isEmpty,
               customTitle != BuiltinPresets.neutral.name,
               customTitle != "无预设" {
                return Self.cleanedMicroTweakTitle(from: customTitle)
            }
            if active.id == BuiltinPresets.neutralID {
                return L10n.tr("lab.custom_preset")
            }
            return active.isBuiltIn ? L10n.fmt("camera.preset_tweak_fmt", active.name) : active.name
        }()

        self.initialRecipe = baseRecipe
        let resolvedInitialHDR = initialHDRModeOverride ?? targetCaptureItem?.hdrModeAtCapture ?? .standard
        self.initialHDRMode = resolvedInitialHDR
        self.initialPresetBaseName = resolvedBaseName

        _workingRecipe = State(initialValue: baseRecipe)
        _workingHDRMode = State(initialValue: resolvedInitialHDR)
        _activePresetBaseName = State(initialValue: resolvedBaseName)
        _editingExistingUserPresetID = State(initialValue: (initialRecipeOverride == nil && !active.isBuiltIn) ? active.id : nil)
        _draftPresetName = State(initialValue: baseDraftTitle)

        if let initialMasterImage {
            _masterCGImage = State(initialValue: Self.downsampleIfNeeded(initialMasterImage, maxEdge: 1600))
        } else if targetCaptureItem == nil {
            _masterCGImage = State(initialValue: Self.makeSyntheticColorTestCard())
        } else {
            _masterCGImage = State(initialValue: nil)
        }
        _previewUIImage = State(initialValue: initialPreviewPlaceholder)
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topEditorBar

                photoCanvasArea

                bottomEditorDock
            }

            if isSavingPhoto || isExportingJPEG {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(.appleCameraYellow)
                            .scaleEffect(1.15)
                        Text(L10n.tr(isExportingJPEG ? "lab.exporting_jpg" : "lab.saving"))
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .viewfinderScrimSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous), opacity: 0.84)
                }
                .transition(.opacity)
            }
        }
        .sheet(item: $sharePayload) { payload in
            ActivityShareSheet(activityItems: payload.items)
        }
        .preferredColorScheme(.dark)
        .tint(.appleCameraYellow)
        .statusBarHidden(true)
        .onChange(of: activeTab) { _, _ in
            Haptics.tick()
        }
        .onChange(of: currentSelectedDial) { _, _ in
            Haptics.tick()
        }
        .confirmationDialog(L10n.tr("lab.discard_title"), isPresented: $isShowingDiscardConfirm, titleVisibility: .visible) {
            Button(L10n.tr("lab.discard_action"), role: .destructive) {
                Haptics.warning()
                dismiss()
            }
            Button(L10n.tr("lab.keep_editing"), role: .cancel) {
                Haptics.tap()
            }
        }
        .alert(L10n.tr("presets.save_live"), isPresented: $isShowingSaveAlert) {
            TextField(L10n.tr("lab.preset_placeholder"), text: $draftPresetName)
            Button(L10n.tr("common.cancel"), role: .cancel) {
                Haptics.tap()
            }
            Button(L10n.tr("lab.save_and_enable")) {
                commitSavePreset()
            }
        } message: {
            Text(L10n.tr("lab.save_message"))
        }
        .task {
            await prepareMasterImageAndInitialRender()
        }
        .onChange(of: workingRecipe) { _, _ in
            scheduleAsyncPreviewRender(fullQualityImmediately: false)
        }
        .onChange(of: workingHDRMode) { _, _ in
            scheduleAsyncPreviewRender(fullQualityImmediately: true)
        }
        .onChange(of: pickedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Haptics.tap()
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    await loadDecodedEditingSources(fromData: data)
                }
            }
        }
        .onDisappear {
            renderTask?.cancel()
            presetThumbTask?.cancel()
        }
    }

    private var topEditorBar: some View {
        HStack(spacing: 12) {
            Button {
                Haptics.tap()
                if hasRecipeChangedFromInitial {
                    isShowingDiscardConfirm = true
                } else {
                    dismiss()
                }
            } label: {
                Text(L10n.tr("common.cancel"))
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 4)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
            .disabled(isSavingPhoto)

            Spacer(minLength: 4)

            HStack(spacing: 8) {
                if hasRecipeChangedFromInitial || hasAnyNonNeutralChange {
                    revertControl
                }

                Button {
                    Haptics.soft()
                    withAnimation(.easeInOut(duration: 0.14)) {
                        isComparingOriginalPinned.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isShowingOriginal ? "eye.fill" : "eye")
                            .font(.footnote.weight(.semibold))
                        Text(L10n.tr("common.original"))
                            .font(.footnote.weight(.semibold))
                    }
                    .foregroundStyle(isShowingOriginal ? .black : .white.opacity(0.90))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        isShowingOriginal ? Color.appleCameraYellow : Color.white.opacity(0.14),
                        in: Capsule()
                    )
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
                .accessibilityLabel(L10n.tr(isShowingOriginal ? "lab.original_toggle_on" : "lab.original_toggle_off"))
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                if !isPhotoEditMode {
                    PhotosPicker(selection: $pickedPhotoItem, matching: .images) {
                        Image(systemName: "photo.badge.arrow.down")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.white.opacity(0.90))
                            .frame(width: 36, height: 36)
                            .background(Color.white.opacity(0.14), in: Circle())
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(L10n.tr("lab.import_photo_a11y"))
                }

                moreActionsMenu

                primaryConfirmAction
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Color.black)
    }

    @ViewBuilder
    private var revertControl: some View {
        if (initialRecipe != .neutral || initialHDRMode.isEnabled) && hasRecipeChangedFromInitial {
            Menu {
                Button {
                    Haptics.detent()
                    workingRecipe = initialRecipe
                    workingHDRMode = initialHDRMode
                    activePresetBaseName = initialPresetBaseName
                } label: {
                    Label(L10n.tr("lab.restore_initial"), systemImage: "arrow.uturn.backward")
                }
                Button(role: .destructive) {
                    Haptics.detent()
                    workingRecipe = .neutral
                    workingHDRMode = .off
                    activePresetBaseName = BuiltinPresets.neutral.name
                    editingExistingUserPresetID = nil
                    draftPresetName = L10n.tr("lab.custom_preset")
                } label: {
                    Label(L10n.tr("lab.reset_to_original"), systemImage: "circle.slash")
                }
            } label: {
                Text(L10n.tr("common.revert"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.red.opacity(0.16), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        } else {
            Button {
                Haptics.detent()
                if hasRecipeChangedFromInitial {
                    workingRecipe = initialRecipe
                    workingHDRMode = initialHDRMode
                    activePresetBaseName = initialPresetBaseName
                } else {
                    workingRecipe = .neutral
                    workingHDRMode = .off
                    activePresetBaseName = BuiltinPresets.neutral.name
                    editingExistingUserPresetID = nil
                    draftPresetName = L10n.tr("lab.custom_preset")
                }
            } label: {
                Text(L10n.tr("common.revert"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.red.opacity(0.16), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var moreActionsMenu: some View {
        Menu {
            Section(L10n.tr("lab.section.preset")) {
                if editingExistingUserPresetID != nil {
                    Button {
                        Haptics.tap()
                        saveOverwritesCurrent = true
                        commitSavePreset()
                    } label: {
                        Label(L10n.fmt("lab.update_preset_fmt", draftPresetName), systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                Button {
                    Haptics.tap()
                    saveOverwritesCurrent = false
                    prepareDraftPresetNameForSave()
                    isShowingSaveAlert = true
                } label: {
                    Label(L10n.tr("lab.save_as_preset_ellipsis"), systemImage: "plus.circle")
                }
            }

            Section(L10n.tr("lab.section.export")) {
                Button {
                    Haptics.tap()
                    exportCurrentGradeAsJPEG()
                } label: {
                    Label(L10n.tr("lab.export_jpg"), systemImage: "photo.badge.arrow.down")
                }
                .disabled(isExportingJPEG || isSavingPhoto)

                if let cubeURL = exportedCubeURL {
                    ShareLink(item: cubeURL) {
                        Label(L10n.tr("lab.export_cube"), systemImage: "square.and.arrow.up")
                    }
                }
            }

            Section(L10n.tr("lab.section.hdr")) {
                ForEach(PhotoHDRMode.allCases, id: \.self) { mode in
                    Button {
                        Haptics.tap()
                        workingHDRMode = mode
                    } label: {
                        HStack {
                            Text(mode.displayTitle)
                            if workingHDRMode == mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }

            Section(L10n.tr("histogram.title")) {
                Button {
                    Haptics.tap()
                    showHistogram.toggle()
                } label: {
                    Label(L10n.tr(showHistogram ? "histogram.hide" : "histogram.show"), systemImage: showHistogram ? "eye.slash" : "chart.bar.xaxis")
                }
                ForEach(HistogramDisplayMode.allCases, id: \.self) { mode in
                    Button {
                        Haptics.tick()
                        showHistogram = true
                        histogramMode = mode
                    } label: {
                        HStack {
                            Text(mode.displayTitle)
                            if showHistogram && histogramMode == mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }

            Section(L10n.tr("common.reset")) {
                if hasRecipeChangedFromInitial {
                    Button {
                        Haptics.detent()
                        workingRecipe = initialRecipe
                        workingHDRMode = initialHDRMode
                        activePresetBaseName = initialPresetBaseName
                    } label: {
                        Label(L10n.tr("lab.restore_initial"), systemImage: "arrow.uturn.backward")
                    }
                }
                Button {
                    Haptics.detent()
                    workingRecipe = .neutral
                    workingHDRMode = .off
                    activePresetBaseName = BuiltinPresets.neutral.name
                    editingExistingUserPresetID = nil
                    draftPresetName = L10n.tr("lab.custom_preset")
                } label: {
                    Label(L10n.tr("lab.reset_to_original"), systemImage: "circle.slash")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title3.weight(.medium))
                .foregroundStyle(.white.opacity(0.90))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(L10n.tr("lab.more_options_a11y"))
    }

    @ViewBuilder
    private var primaryConfirmAction: some View {
        if isPhotoEditMode {
            Button {
                Haptics.tap()
                if hasRecipeChangedFromInitial {
                    reDevelopTargetPhotoAndDismiss()
                } else {
                    dismiss()
                }
            } label: {
                Text(L10n.tr("common.done"))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.appleCameraYellow, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
            .disabled(isSavingPhoto)
        } else if editingExistingUserPresetID != nil {
            Menu {
                Button {
                    Haptics.tap()
                    saveOverwritesCurrent = true
                    commitSavePreset()
                } label: {
                    Label(L10n.fmt("lab.update_preset_fmt", draftPresetName), systemImage: "arrow.triangle.2.circlepath")
                }

                Button {
                    Haptics.tap()
                    saveOverwritesCurrent = false
                    isShowingSaveAlert = true
                } label: {
                    Label(L10n.tr("lab.save_as_new_ellipsis"), systemImage: "plus.circle")
                }
            } label: {
                Text(L10n.tr("presets.save_live"))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.appleCameraYellow, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        } else {
            Button {
                Haptics.tap()
                saveOverwritesCurrent = false
                prepareDraftPresetNameForSave()
                isShowingSaveAlert = true
            } label: {
                Text(L10n.tr("presets.save_live"))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.appleCameraYellow, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
        }
    }

    private var photoCanvasArea: some View {
        let displayImage: UIImage? = {
            if isShowingOriginal {
                return originalMasterPreviewImage ?? masterCGImage.map { UIImage(cgImage: $0) }
            }
            return previewUIImage ?? originalMasterPreviewImage ?? masterCGImage.map { UIImage(cgImage: $0) }
        }()
        let displayPrefersHDR = isShowingOriginal ? masterHasOpticalHDR : previewIsHDR

        return ZStack {
            Color.black

            if let image = displayImage {
                EditableZoomablePhotoCanvas(
                    image: image,
                    layoutToken: masterLayoutToken,
                    prefersHDR: displayPrefersHDR,
                    onLongPressChanged: { pressing in
                        if isPressingOriginal != pressing {
                            isPressingOriginal = pressing
                            if pressing {
                                Haptics.soft()
                            } else {
                                Haptics.tick()
                            }
                        }
                    }
                )
            } else {
                ProgressView().tint(.white)
            }

            VStack {
                if isShowingOriginal {
                    Text(L10n.tr("common.original"))
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Color.appleCameraYellow, in: Capsule())
                        .transition(.opacity)
                } else if let savedTitle = savedBannerTitle {
                    Label(savedTitle, systemImage: "checkmark.circle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .viewfinderScrimSurface(in: Capsule(), opacity: 0.80)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                Spacer()
            }
            .padding(.top, 10)
            .allowsHitTesting(false)

            VStack {
                HStack(alignment: .top, spacing: 10) {
                    if !isShowingOriginal {
                        Menu {
                            Section(L10n.tr("lab.section.hdr")) {
                                ForEach(PhotoHDRMode.allCases, id: \.self) { mode in
                                    Button {
                                        Haptics.tap()
                                        workingHDRMode = mode
                                    } label: {
                                        HStack {
                                            Text(mode.displayTitle)
                                            if workingHDRMode == mode {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: workingHDRMode.isEnabled ? "sun.max.fill" : "sun.max")
                                    .font(.caption2.weight(.bold))
                                Text(workingHDRMode.shortBadge)
                                    .font(.caption.weight(.bold))
                                    .fontDesign(.rounded)
                            }
                            .foregroundStyle(workingHDRMode.isEnabled ? Color.appleCameraYellow : .white.opacity(0.84))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .viewfinderScrimSurface(in: Capsule(), opacity: 0.72)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel(L10n.fmt("lab.hdr_a11y_fmt", workingHDRMode.displayTitle))
                    }

                    Spacer()

                    if !isShowingOriginal {
                        if showHistogram {
                            StaticHistogramHUDView(
                                histogram: editorHistogram,
                                mode: $histogramMode,
                                hdrHeadroom: previewHeadroom,
                                onHide: {
                                    Haptics.tap()
                                    showHistogram = false
                                }
                            )
                        } else {
                            Button {
                                Haptics.tap()
                                showHistogram = true
                            } label: {
                                Image(systemName: "chart.bar.xaxis")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.86))
                                    .frame(width: 34, height: 34)
                                    .viewfinderScrimSurface(in: Circle(), opacity: 0.68)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.92))
                            .accessibilityLabel(L10n.tr("lab.histogram_a11y"))
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)

                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private var bottomEditorDock: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)

            Group {
                switch activeTab {
                case .presets:
                    presetStripDock
                case .whiteBalance:
                    colorToneMatrixAndWheelsDock
                default:
                    adjustmentDialsAndRulerDock
                }
            }
            .transition(.opacity)

            modeTabBar
        }
        .background(Color.black)
    }

    private var presetStripDock: some View {
        let presetsList: [FilmPreset] = [BuiltinPresets.neutral] + presetStore.userPresets + BuiltinPresets.filmPresets

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(activePresetBaseName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(L10n.tr("lab.preset_strip_hint"))
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                }

                Spacer()

                pipelineSwitcherMenu

                if isPhotoEditMode {
                    Button {
                        Haptics.tap()
                        saveOverwritesCurrent = false
                        prepareDraftPresetNameForSave()
                        isShowingSaveAlert = true
                    } label: {
                        Label(L10n.tr("presets.save_live"), systemImage: "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.appleCameraYellow)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(Color.appleCameraYellow.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)

            if workingRecipe.pipeline == .appleAutoEnhance {
                appleDeepFusionInlineBar
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(presetsList) { preset in
                        let isMatched = (workingRecipe == preset.recipe)
                        Button {
                            Haptics.tap()
                            workingRecipe = preset.recipe
                            activePresetBaseName = preset.name
                            if preset.isBuiltIn {
                                editingExistingUserPresetID = nil
                                draftPresetName = preset.id == BuiltinPresets.neutralID
                                    ? L10n.tr("lab.custom_preset")
                                    : L10n.fmt("camera.preset_tweak_fmt", preset.name)
                            } else {
                                editingExistingUserPresetID = preset.id
                                draftPresetName = preset.name
                            }
                        } label: {
                            VStack(spacing: 5) {
                                ZStack(alignment: .topTrailing) {
                                    Group {
                                        if let thumb = presetThumbnails[preset.id] {
                                            Image(uiImage: thumb)
                                                .resizable()
                                                .scaledToFill()
                                        } else {
                                            PresetFallbackSwatch(recipe: preset.recipe)
                                        }
                                    }
                                    .frame(width: 68, height: 68)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(
                                                isMatched ? Color.appleCameraYellow : Color.white.opacity(0.16),
                                                lineWidth: isMatched ? 2.2 : 0.7
                                            )
                                    )

                                    if !preset.isBuiltIn {
                                        Image(systemName: "bookmark.fill")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(Color.appleCameraYellow)
                                            .padding(4)
                                            .background(.black.opacity(0.55), in: Circle())
                                            .padding(4)
                                    }
                                }

                                Text(preset.name)
                                    .font(.system(size: 10, weight: isMatched ? .bold : .medium))
                                    .foregroundStyle(isMatched ? Color.appleCameraYellow : Color.white.opacity(0.80))
                                    .lineLimit(1)
                                    .frame(width: 72)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if !preset.isBuiltIn {
                                Button(role: .destructive) {
                                    Haptics.warning()
                                    try? presetStore.deleteUserPreset(id: preset.id)
                                    presetThumbnails.removeValue(forKey: preset.id)
                                    if editingExistingUserPresetID == preset.id {
                                        editingExistingUserPresetID = nil
                                    }
                                } label: {
                                    Label(L10n.fmt("lab.delete_preset_fmt", preset.name), systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(height: 98)
            .padding(.bottom, 6)
        }
    }

    private var appleDeepFusionInlineBar: some View {
        let current = workingRecipe.appleFusionStrength
        let presetDefault = matchedBuiltinPresetRecipe?.appleFusionStrength ?? 0.65
        let isModified = abs(current - presetDefault) > 0.015

        return HStack(spacing: 10) {
            HStack(spacing: 4) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 11, weight: .semibold))
                Text(L10n.tr("ctrl.auto_enhance"))
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.82))

            PrecisionRulerSlider(
                value: Binding(
                    get: { workingRecipe.appleFusionStrength },
                    set: { workingRecipe.appleFusionStrength = min(1.0, max(0.0, $0)) }
                ),
                range: 0.0...1.0,
                baseline: 0.0,
                presetAnchor: presetDefault,
                onDoubleTapReset: {
                    withAnimation(.snappy(duration: 0.16)) {
                        workingRecipe.appleFusionStrength = presetDefault
                    }
                }
            )
            .frame(height: 32)
            .accessibilityLabel(L10n.tr("ctrl.auto_enhance"))
            .accessibilityValue(String(format: "%.0f%%", current * 100.0))

            Button {
                guard isModified else { return }
                Haptics.detent()
                withAnimation(.snappy(duration: 0.16)) {
                    workingRecipe.appleFusionStrength = presetDefault
                }
            } label: {
                Text(String(format: "%.0f%%", current * 100.0))
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(isModified ? Color.appleCameraYellow : .white.opacity(0.76))
                    .frame(width: 38, alignment: .trailing)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.fmt("camera.reset_single_fmt", L10n.tr("ctrl.auto_enhance")))
        }
        .padding(.horizontal, 16)
    }

    private var matchedBuiltinPresetRecipe: FilmRecipe? {
        BuiltinPresets.all.first(where: { $0.recipe.pipeline == workingRecipe.pipeline && $0.id != BuiltinPresets.neutralID })?.recipe
    }

    private func presetAnchorValue(for dial: AdjustmentDialID) -> Float? {
        guard let base = matchedBuiltinPresetRecipe else { return nil }
        switch dial {
        case .deepFusion:  return base.appleFusionStrength
        case .exposure:    return base.exposureEV
        case .contrast:    return base.contrast
        case .highlights:  return -base.highlightRollOff
        case .shadows:     return -base.shadowToe
        case .whitePoint:  return base.whitePoint
        case .blackPoint:  return base.blackFloorLift
        case .saturation:  return base.baseSaturation
        case .midtoneSat:  return base.midtoneSaturationBoost
        case .dirPurity:   return base.dirCouplerPurity
        case .colorChrome: return base.colorChromeDensity
        case .redHue:      return base.redHueShift
        case .greenHue:    return base.greenHueShift
        case .blueHue:     return base.blueHueShift
        case .vignette:    return base.vignetteAmount
        case .grain:       return base.grainIntensity
        case .halation:    return base.halationAmount
        case .monochrome, .monoRed, .monoGreen: return nil
        }
    }

    private var pipelineSwitcherMenu: some View {
        Menu {
            Section(L10n.tr("lab.pipeline_menu_title")) {
                ForEach(FilmColorPipeline.allCases) { engine in
                    Button {
                        Haptics.tap()
                        let wasInherentMono = workingRecipe.pipeline.isInherentMonochrome
                        workingRecipe.pipeline = engine
                        if engine.isInherentMonochrome {
                            workingRecipe.isMonochrome = true
                        } else if wasInherentMono {
                            workingRecipe.isMonochrome = false
                        }
                        ensureValidDialSelected(for: activeTab)
                    } label: {
                        if workingRecipe.pipeline == engine {
                            Label(engine.localizedName, systemImage: "checkmark")
                        } else {
                            Text(engine.localizedName)
                        }
                        Text(engine.technicalSummary)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "cpu")
                    .font(.system(size: 10, weight: .semibold))
                Text(workingRecipe.pipeline.shortBadge)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .opacity(0.75)
            }
            .foregroundStyle(workingRecipe.pipeline == .standard ? Color.white.opacity(0.78) : Color.appleCameraYellow)
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                workingRecipe.pipeline == .standard ? Color.white.opacity(0.10) : Color.appleCameraYellow.opacity(0.14),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    workingRecipe.pipeline == .standard ? Color.white.opacity(0.16) : Color.appleCameraYellow.opacity(0.32),
                    lineWidth: 0.5
                )
            )
        }
        .accessibilityLabel(L10n.tr("lab.pipeline_a11y"))
    }

    private var colorToneMatrixAndWheelsDock: some View {
        let isWBModified = abs(workingRecipe.wbTemperatureShift) > 0.005 || abs(workingRecipe.wbTintShift) > 0.005
        let isSplitModified = simd_length(workingRecipe.shadowTint) > 0.002
            || simd_length(workingRecipe.highlightTint) > 0.002
            || abs(workingRecipe.splitBalance - 0.50) > 0.015

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(ColorToneSubmode.allCases) { mode in
                        let selected = (activeColorToneSubmode == mode)
                        Button {
                            Haptics.tap()
                            withAnimation(.snappy(duration: 0.18)) {
                                activeColorToneSubmode = mode
                            }
                        } label: {
                            Text(mode.localizedTitle)
                                .font(.system(size: 11, weight: selected ? .bold : .medium))
                                .foregroundStyle(selected ? .black : .white.opacity(0.80))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4.5)
                                .background(
                                    selected ? Color.appleCameraYellow : Color.white.opacity(0.11),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer()

                if activeColorToneSubmode == .wbMatrix {
                    Text(String(format: "A/B %+.0f · G/M %+.0f",
                                workingRecipe.wbTemperatureShift * 100.0,
                                workingRecipe.wbTintShift * 100.0))
                        .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(isWBModified ? Color.appleCameraYellow : .white.opacity(0.55))

                    if isWBModified {
                        Button(L10n.tr("common.reset")) {
                            Haptics.detent()
                            withAnimation(.snappy(duration: 0.16)) {
                                workingRecipe.wbTemperatureShift = 0.0
                                workingRecipe.wbTintShift = 0.0
                            }
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.appleCameraYellow)
                        .buttonStyle(.plain)
                    }
                } else if isSplitModified {
                    Button(L10n.tr("lab.reset_split")) {
                        Haptics.detent()
                        withAnimation(.snappy(duration: 0.16)) {
                            workingRecipe.shadowTint = .zero
                            workingRecipe.highlightTint = .zero
                            workingRecipe.splitBalance = 0.50
                        }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.appleCameraYellow)
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)

            if activeColorToneSubmode == .wbMatrix {
                WhiteBalanceMatrixPad(
                    xValue: $workingRecipe.wbTemperatureShift,
                    yValue: $workingRecipe.wbTintShift,
                    xRange: -0.80...0.80,
                    yRange: -0.80...0.80,
                    baselineX: 0.0,
                    baselineY: 0.0,
                    yTopIsMin: true
                )
                .frame(height: 132)
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            } else {
                VStack(spacing: 8) {
                    HStack(spacing: 24) {
                        Spacer()
                        ColorGradingWheel(
                            rgbTint: $workingRecipe.shadowTint,
                            title: L10n.tr("ctrl.shadows"),
                            diameter: 96
                        )
                        Spacer()
                        ColorGradingWheel(
                            rgbTint: $workingRecipe.highlightTint,
                            title: L10n.tr("ctrl.highlights"),
                            diameter: 96
                        )
                        Spacer()
                    }

                    HStack(spacing: 10) {
                        Text(L10n.tr("camera.split_balance"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.75))

                        PrecisionRulerSlider(
                            value: $workingRecipe.splitBalance,
                            range: 0.15...0.85,
                            baseline: 0.50,
                            presetAnchor: matchedBuiltinPresetRecipe?.splitBalance,
                            onDoubleTapReset: {
                                withAnimation(.snappy(duration: 0.16)) {
                                    workingRecipe.splitBalance = 0.50
                                }
                            }
                        )

                        Text(String(format: "%.0f%%", workingRecipe.splitBalance * 100.0))
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(abs(workingRecipe.splitBalance - 0.50) > 0.015 ? Color.appleCameraYellow : .white.opacity(0.6))
                            .frame(width: 34, alignment: .trailing)
                    }
                    .padding(.horizontal, 18)
                }
                .padding(.bottom, 4)
            }
        }
    }

    private var adjustmentDialsAndRulerDock: some View {
        let dials = dialsForTab(activeTab)
        let activeDial = currentSelectedDial

        return VStack(spacing: 8) {
            GeometryReader { geo in
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(dials) { dial in
                                let isSelected = (dial == activeDial)
                                if dial == .monochrome {
                                    MonochromeDialButton(
                                        isMonochromeOn: workingRecipe.isMonochrome || workingRecipe.pipeline.isInherentMonochrome,
                                        onTap: {
                                            Haptics.tap()
                                            withAnimation(.snappy(duration: 0.18)) {
                                                let currentlyMono = workingRecipe.isMonochrome || workingRecipe.pipeline.isInherentMonochrome
                                                if currentlyMono {
                                                    workingRecipe.isMonochrome = false
                                                    if workingRecipe.pipeline.isInherentMonochrome {
                                                        workingRecipe.pipeline = .standard
                                                    }
                                                    selectedDialByTab[.color] = .saturation
                                                } else {
                                                    workingRecipe.isMonochrome = true
                                                    selectedDialByTab[.color] = .monoRed
                                                }
                                            }
                                        }
                                    )
                                    .id(dial)
                                } else {
                                    NativePhotoDialButton(
                                        dial: dial,
                                        value: dialValue(for: dial),
                                        isSelected: isSelected,
                                        onSelect: {
                                            withAnimation(.snappy(duration: 0.18)) {
                                                selectedDialByTab[activeTab] = dial
                                            }
                                        },
                                        onDoubleTapReset: {
                                            Haptics.detent()
                                            withAnimation(.snappy(duration: 0.16)) {
                                                resetDial(dial)
                                            }
                                        }
                                    )
                                    .id(dial)
                                }
                            }
                        }
                        .padding(.horizontal, 18)
                        .frame(minWidth: geo.size.width, alignment: dials.count <= 4 ? .center : .leading)
                    }
                    .onChange(of: activeDial) { _, newDial in
                        withAnimation(.snappy(duration: 0.2)) {
                            proxy.scrollTo(newDial, anchor: .center)
                        }
                    }
                }
            }
            .frame(height: 74)
            .padding(.top, 10)

            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    Text(activeDial.detailTitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(1)

                    Spacer()

                    let modified = isDialModified(activeDial)
                    Button {
                        guard modified else { return }
                        Haptics.detent()
                        withAnimation(.snappy(duration: 0.16)) {
                            resetDial(activeDial)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if modified {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 9.5, weight: .bold))
                            }
                            Text(activeDial.formatFull(dialValue(for: activeDial)))
                                .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                        }
                        .foregroundStyle(modified ? Color.appleCameraYellow : Color.white.opacity(0.60))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(
                            modified ? Color.appleCameraYellow.opacity(0.14) : Color.clear,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.fmt("camera.reset_single_fmt", activeDial.shortTitle))
                }
                .padding(.horizontal, 18)

                PrecisionRulerSlider(
                    value: dialBinding(for: activeDial),
                    range: activeDial.range,
                    baseline: activeDial.rulerOrigin,
                    presetAnchor: presetAnchorValue(for: activeDial),
                    accentGradient: activeDial.spectrumColors ?? [],
                    onDoubleTapReset: {
                        withAnimation(.snappy(duration: 0.16)) {
                            resetDial(activeDial)
                        }
                    }
                )
                .padding(.horizontal, 18)
            }
            .padding(.bottom, 6)
        }
    }

    private var modeTabBar: some View {
        HStack(spacing: 0) {
            ForEach(EditorModeTab.allCases) { tab in
                let isSelected = (activeTab == tab)
                let hasEdits = tabHasModifications(tab)

                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        activeTab = tab
                        ensureValidDialSelected(for: tab)
                    }
                } label: {
                    VStack(spacing: 4) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: tab.symbol)
                                .font(.body.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? Color.appleCameraYellow : Color.white.opacity(0.72))
                                .frame(width: 28, height: 22)

                            if hasEdits && tab != .presets {
                                Circle()
                                    .fill(Color.appleCameraYellow)
                                    .frame(width: 5, height: 5)
                                    .offset(x: 2, y: 0)
                            }
                        }

                        Text(tab.localizedTitle)
                            .font(.caption2.weight(isSelected ? .bold : .medium))
                            .foregroundStyle(isSelected ? Color.appleCameraYellow : Color.white.opacity(0.68))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .padding(.bottom, 6)
    }

    private var currentSelectedDial: AdjustmentDialID {
        let dials = dialsForTab(activeTab).filter { $0 != .monochrome }
        if let saved = selectedDialByTab[activeTab], dials.contains(saved) {
            return saved
        }
        return dials.first ?? .exposure
    }

    private func ensureValidDialSelected(for tab: EditorModeTab) {
        let dials = dialsForTab(tab).filter { $0 != .monochrome }
        guard let first = dials.first else { return }
        if let current = selectedDialByTab[tab], dials.contains(current) {
            return
        }
        selectedDialByTab[tab] = first
    }

    private func dialsForTab(_ tab: EditorModeTab) -> [AdjustmentDialID] {
        switch tab {
        case .presets, .whiteBalance:
            return []
        case .tone:
            if workingRecipe.pipeline == .appleAutoEnhance {
                return [.deepFusion, .exposure, .contrast, .highlights, .shadows, .whitePoint, .blackPoint]
            }
            return [.exposure, .contrast, .highlights, .shadows, .whitePoint, .blackPoint]
        case .color:
            if workingRecipe.isMonochrome {
                return [.monochrome, .monoRed, .monoGreen]
            } else {
                return [.monochrome, .saturation, .midtoneSat, .dirPurity, .colorChrome]
            }
        case .calibration:
            return [.redHue, .greenHue, .blueHue]
        case .character:
            return [.vignette, .grain, .halation]
        }
    }

    private func tabHasModifications(_ tab: EditorModeTab) -> Bool {
        switch tab {
        case .presets:
            return workingRecipe != .neutral
        case .whiteBalance:
            return abs(workingRecipe.wbTemperatureShift) > 0.005
                || abs(workingRecipe.wbTintShift) > 0.005
                || simd_length(workingRecipe.shadowTint) > 0.002
                || simd_length(workingRecipe.highlightTint) > 0.002
                || abs(workingRecipe.splitBalance - 0.50) > 0.015
        case .color:
            if workingRecipe.isMonochrome { return true }
            return dialsForTab(.color).contains { $0 != .monochrome && isDialModified($0) }
        default:
            return dialsForTab(tab).contains { isDialModified($0) }
        }
    }

    private func isDialModified(_ dial: AdjustmentDialID) -> Bool {
        if dial == .monochrome {
            return workingRecipe.isMonochrome
        }
        if dial == .deepFusion {
            let ref = matchedBuiltinPresetRecipe?.appleFusionStrength ?? dial.defaultValue
            return abs(dialValue(for: dial) - ref) > dial.epsilon
        }
        return abs(dialValue(for: dial) - dial.defaultValue) > dial.epsilon
    }

    private func dialValue(for dial: AdjustmentDialID) -> Float {
        switch dial {
        case .deepFusion:  return workingRecipe.appleFusionStrength
        case .exposure:    return workingRecipe.exposureEV
        case .contrast:    return workingRecipe.contrast
        case .highlights:  return -workingRecipe.highlightRollOff
        case .shadows:     return -workingRecipe.shadowToe
        case .whitePoint:  return workingRecipe.whitePoint
        case .blackPoint:  return workingRecipe.blackFloorLift
        case .monochrome:  return workingRecipe.isMonochrome ? 1.0 : 0.0
        case .monoRed:     return workingRecipe.monoChannelWeights.x
        case .monoGreen:   return workingRecipe.monoChannelWeights.y
        case .saturation:  return workingRecipe.baseSaturation
        case .midtoneSat:  return workingRecipe.midtoneSaturationBoost
        case .dirPurity:   return workingRecipe.dirCouplerPurity
        case .colorChrome: return workingRecipe.colorChromeDensity
        case .redHue:      return workingRecipe.redHueShift
        case .greenHue:    return workingRecipe.greenHueShift
        case .blueHue:     return workingRecipe.blueHueShift
        case .vignette:    return workingRecipe.vignetteAmount
        case .grain:       return workingRecipe.grainIntensity
        case .halation:    return workingRecipe.halationAmount
        }
    }

    private func setDialValue(_ val: Float, for dial: AdjustmentDialID) {
        switch dial {
        case .deepFusion:  workingRecipe.appleFusionStrength = min(1.0, max(0.0, val))
        case .exposure:    workingRecipe.exposureEV = val
        case .contrast:    workingRecipe.contrast = val
        case .highlights:  workingRecipe.highlightRollOff = -val
        case .shadows:     workingRecipe.shadowToe = -val
        case .whitePoint:  workingRecipe.whitePoint = val
        case .blackPoint:  workingRecipe.blackFloorLift = val
        case .monochrome:
            workingRecipe.isMonochrome = (val > 0.5)
            if !workingRecipe.isMonochrome && workingRecipe.pipeline.isInherentMonochrome {
                workingRecipe.pipeline = .standard
            }
        case .monoRed:     workingRecipe.monoChannelWeights.x = val
        case .monoGreen:   workingRecipe.monoChannelWeights.y = val
        case .saturation:  workingRecipe.baseSaturation = val
        case .midtoneSat:  workingRecipe.midtoneSaturationBoost = val
        case .dirPurity:   workingRecipe.dirCouplerPurity = val
        case .colorChrome: workingRecipe.colorChromeDensity = val
        case .redHue:      workingRecipe.redHueShift = val
        case .greenHue:    workingRecipe.greenHueShift = val
        case .blueHue:     workingRecipe.blueHueShift = val
        case .vignette:    workingRecipe.vignetteAmount = val
        case .grain:       workingRecipe.grainIntensity = val
        case .halation:    workingRecipe.halationAmount = val
        }
    }

    private func dialBinding(for dial: AdjustmentDialID) -> Binding<Float> {
        Binding(
            get: { dialValue(for: dial) },
            set: { setDialValue($0, for: dial) }
        )
    }

    private func resetDial(_ dial: AdjustmentDialID) {
        if dial == .monochrome {
            workingRecipe.isMonochrome = false
            if workingRecipe.pipeline.isInherentMonochrome {
                workingRecipe.pipeline = .standard
            }
        } else if dial == .deepFusion {
            setDialValue(matchedBuiltinPresetRecipe?.appleFusionStrength ?? dial.defaultValue, for: dial)
        } else {
            setDialValue(dial.defaultValue, for: dial)
        }
    }

    private struct MasterCIPair: @unchecked Sendable {
        let sdr: CIImage?
        let hdr: CIImage?
        let hasOpticalHDR: Bool
    }

    private struct DecodedEditingPayload: @unchecked Sendable {
        let masterSDRCG: CGImage
        let originalPreviewCG: CGImage?
        let sdrCI: CIImage
        let hdrCI: CIImage?
        let hasOpticalHDR: Bool
        let originalHistogram: ImageHistogram
    }

    private struct RenderPreviewPayload: @unchecked Sendable {
        let uiImage: UIImage
        let isHDR: Bool
        let headroom: Float
        let histogram: ImageHistogram
    }

    private func prepareMasterImageAndInitialRender() async {
        if let item = targetCaptureItem, let store = captureStore {
            if let rawData = await store.loadMasterRawDataAsync(for: item) {
                await loadDecodedEditingSources(fromData: rawData)
                return
            }
            let loaded = await store.loadMasterCGImageAsync(for: item, maxPixelSize: 1600)
            let resolved = loaded ?? Self.makeSyntheticColorTestCard()
            await applyFallbackMasterCGImage(resolved)
            return
        }

        if let existing = masterCGImage {
            await applyFallbackMasterCGImage(existing)
        } else {
            await applyFallbackMasterCGImage(Self.makeSyntheticColorTestCard())
        }
    }

    private func loadDecodedEditingSources(fromData data: Data) async {
        let pipeline = renderPipeline
        let payload: DecodedEditingPayload? = await Task.detached(priority: .userInitiated) {
            guard let sources = pipeline.decodeSourceImages(data: data, isRAW: false, hdrMode: .vivid) else {
                return nil
            }
            let sdrScaled = Self.downsampleCIImageIfNeeded(sources.sdr, maxEdge: 1600)
            let hdrScaled = sources.hdr.map { Self.downsampleCIImageIfNeeded($0, maxEdge: 1600) }
            guard let masterCG = pipeline.photoCIContext.createCGImage(
                sdrScaled,
                from: sdrScaled.extent,
                format: .RGBA8,
                colorSpace: pipeline.outputColorSpace
            ) else {
                return nil
            }

            let origPreviewCG: CGImage? = {
                if sources.hasOpticalHDR,
                   let hdrCI = hdrScaled,
                   let pq = CGColorSpace(name: CGColorSpace.displayP3_PQ) {
                    if #available(iOS 26.0, macOS 26.0, *) {
                        let peak = HDRPipelineHelper.measureLinearPeak(
                            of: hdrCI,
                            using: pipeline.photoCIContext,
                            workingColorSpace: pipeline.workingColorSpace
                        )
                        let tagged = hdrCI.settingContentHeadroom(max(1.0, peak))
                        if let cg = pipeline.photoCIContext.createCGImage(
                            tagged,
                            from: tagged.extent,
                            format: .RGBAh,
                            colorSpace: pipeline.workingColorSpace,
                            deferred: false
                        ) {
                            return cg
                        }
                    }
                    return pipeline.photoCIContext.createCGImage(hdrCI, from: hdrCI.extent, format: .RGBA16, colorSpace: pq)
                }
                return masterCG
            }()

            let hist = HistogramCalculator.compute(
                from: sources.hasOpticalHDR ? (hdrScaled ?? sdrScaled) : sdrScaled,
                using: pipeline.photoCIContext,
                workingColorSpace: pipeline.workingColorSpace,
                outputColorSpace: pipeline.outputColorSpace,
                binCount: 128,
                includeHDR: sources.hasOpticalHDR
            )

            return DecodedEditingPayload(
                masterSDRCG: masterCG,
                originalPreviewCG: origPreviewCG,
                sdrCI: sdrScaled,
                hdrCI: hdrScaled,
                hasOpticalHDR: sources.hasOpticalHDR,
                originalHistogram: hist
            )
        }.value

        if let payload {
            masterRawData = data
            masterCGImage = payload.masterSDRCG
            masterSDRCIImage = payload.sdrCI
            masterHDRCIImage = payload.hdrCI
            masterHasOpticalHDR = payload.hasOpticalHDR
            originalMasterPreviewImage = UIImage(cgImage: payload.originalPreviewCG ?? payload.masterSDRCG)
            originalHistogram = payload.originalHistogram
            masterLayoutToken &+= 1
            scheduleAsyncPreviewRender(fullQualityImmediately: true)
            schedulePresetThumbnailGeneration(for: payload.masterSDRCG)
        } else if let fallbackCG = CapturedPhotoStore.decodeOrientedCGImage(from: data, maxPixelSize: 1600) {
            masterRawData = data
            await applyFallbackMasterCGImage(fallbackCG)
        }
    }

    private func applyFallbackMasterCGImage(_ cg: CGImage) async {
        let hist = await Task.detached(priority: .userInitiated) {
            HistogramCalculator.compute(from: cg, binCount: 128)
        }.value
        masterCGImage = cg
        masterSDRCIImage = CIImage(cgImage: cg)
        masterHDRCIImage = nil
        masterHasOpticalHDR = false
        originalMasterPreviewImage = UIImage(cgImage: cg)
        originalHistogram = hist
        masterLayoutToken &+= 1
        scheduleAsyncPreviewRender(fullQualityImmediately: true)
        schedulePresetThumbnailGeneration(for: cg)
    }

    private func schedulePresetThumbnailGeneration(for master: CGImage) {
        presetThumbTask?.cancel()
        let presetsList: [FilmPreset] = [BuiltinPresets.neutral] + presetStore.userPresets + BuiltinPresets.filmPresets
        let pipeline = renderPipeline

        presetThumbTask = Task {
            let generated: [UUID: UIImage] = await Task.detached(priority: .utility) {
                let small = Self.downsampleIfNeeded(master, maxEdge: 160)
                var map: [UUID: UIImage] = [:]
                for preset in presetsList {
                    if Task.isCancelled { break }
                    if let cg = pipeline.renderGradedCGImage(
                        from: small,
                        recipe: preset.recipe,
                        lutDimension: CubeLUTGenerator.previewDimension
                    ) {
                        map[preset.id] = UIImage(cgImage: cg)
                    }
                }
                return map
            }.value
            guard !Task.isCancelled else { return }
            presetThumbnails = generated
        }
    }

    private func scheduleAsyncPreviewRender(fullQualityImmediately: Bool) {
        guard let master = masterCGImage else { return }
        renderTask?.cancel()
        let recipeSnapshot = workingRecipe
        let hdrModeSnapshot = workingHDRMode
        let ciPair = MasterCIPair(
            sdr: masterSDRCIImage,
            hdr: masterHDRCIImage,
            hasOpticalHDR: masterHasOpticalHDR
        )
        let pipeline = renderPipeline
        let store = presetStore
        let exportTitle = draftPresetName.isEmpty ? "Calo_Custom" : draftPresetName

        renderTask = Task {
            if !fullQualityImmediately {
                let fastPayload: RenderPreviewPayload? = await Task.detached(priority: .userInitiated) {
                    guard let res = pipeline.renderGradedPreviewCGImage(
                        from: master,
                        sourceHDRCIImage: ciPair.hdr,
                        sourceSDRCIImage: ciPair.sdr,
                        hasOpticalHDR: ciPair.hasOpticalHDR,
                        recipe: recipeSnapshot,
                        hdrMode: hdrModeSnapshot,
                        lutDimension: CubeLUTGenerator.previewDimension
                    ) else {
                        return nil
                    }
                    return RenderPreviewPayload(
                        uiImage: UIImage(cgImage: res.cgImage),
                        isHDR: res.isHDR,
                        headroom: res.headroom,
                        histogram: res.histogram
                    )
                }.value
                guard !Task.isCancelled else { return }
                if let fastPayload {
                    previewUIImage = fastPayload.uiImage
                    previewIsHDR = fastPayload.isHDR
                    previewHeadroom = fastPayload.headroom
                    editorHistogram = fastPayload.histogram
                }
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
            }

            let (hiResPayload, cubeURL): (RenderPreviewPayload?, URL?) = await Task.detached(priority: .utility) {
                let payload: RenderPreviewPayload? = pipeline.renderGradedPreviewCGImage(
                    from: master,
                    sourceHDRCIImage: ciPair.hdr,
                    sourceSDRCIImage: ciPair.sdr,
                    hasOpticalHDR: ciPair.hasOpticalHDR,
                    recipe: recipeSnapshot,
                    hdrMode: hdrModeSnapshot,
                    lutDimension: CubeLUTGenerator.defaultDimension
                ).map { res in
                    RenderPreviewPayload(
                        uiImage: UIImage(cgImage: res.cgImage),
                        isHDR: res.isHDR,
                        headroom: res.headroom,
                        histogram: res.histogram
                    )
                }
                let url = try? store.exportCubeFile(
                    title: exportTitle,
                    id: UUID(uuidString: "99999999-0000-0000-0000-000000000001")!,
                    recipe: recipeSnapshot,
                    colorSpace: .sRGB
                )
                return (payload, url)
            }.value

            guard !Task.isCancelled else { return }
            if let hiResPayload {
                previewUIImage = hiResPayload.uiImage
                previewIsHDR = hiResPayload.isHDR
                previewHeadroom = hiResPayload.headroom
                editorHistogram = hiResPayload.histogram
            }
            if let cubeURL {
                exportedCubeURL = cubeURL
            }
        }
    }

    private func prepareDraftPresetNameForSave() {
        if let matched = ([BuiltinPresets.neutral] + presetStore.allPresets).first(where: { $0.recipe == workingRecipe }) {
            if matched.id == BuiltinPresets.neutralID {
                draftPresetName = L10n.fmt("camera.custom_preset_numbered_fmt", presetStore.userPresets.count + 1)
            } else if matched.isBuiltIn {
                draftPresetName = L10n.fmt("camera.preset_tweak_fmt", matched.name)
            } else {
                draftPresetName = matched.name
            }
        } else if draftPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draftPresetName = Self.cleanedMicroTweakTitle(from: activePresetBaseName)
        }
    }

    private func resolvedTitleForReDevelop() -> String {
        let allCandidates = [BuiltinPresets.neutral] + presetStore.allPresets
        if let exact = allCandidates.first(where: { $0.recipe == workingRecipe }) {
            return exact.name
        }
        if activePresetBaseName == BuiltinPresets.neutral.name || activePresetBaseName == "无预设" || activePresetBaseName.isEmpty {
            return L10n.tr("lab.custom_grade")
        }
        return Self.cleanedMicroTweakTitle(from: activePresetBaseName)
    }

    private func commitSavePreset() {
        do {
            let saved = try presetStore.saveUserPresetFromPhotoGrade(
                name: draftPresetName,
                subtitle: L10n.tr("camera.live_preset_subtitle"),
                recipe: workingRecipe,
                referencePhotoFilename: initialReferenceFilename,
                existingPresetID: saveOverwritesCurrent ? editingExistingUserPresetID : nil,
                activateImmediatelyForSOOC: true
            )
            editingExistingUserPresetID = saved.id
            draftPresetName = saved.name
            activePresetBaseName = saved.name
            Haptics.success()
            showTransientBanner(L10n.fmt("lab.enabled_preset_fmt", saved.name))

            if let master = masterCGImage {
                schedulePresetThumbnailGeneration(for: master)
            }

            let store = presetStore
            Task.detached(priority: .utility) {
                let url = try? store.exportCubeFile(for: saved, colorSpace: .sRGB)
                await MainActor.run {
                    if let url { self.exportedCubeURL = url }
                }
            }
        } catch {
            Haptics.error()
        }
    }

    private func reDevelopTargetPhotoAndDismiss() {
        guard let item = targetCaptureItem, let store = captureStore, !isSavingPhoto else { return }
        isSavingPhoto = true
        let masterURL = store.masterImageURL(for: item)
        let recipe = workingRecipe
        let hdrMode = workingHDRMode
        let title = resolvedTitleForReDevelop()
        let pipeline = renderPipeline
        let pStore = presetStore
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let redevelopMeta = PhotoCaptureMetadata(
            capturedAt: item.capturedAt,
            timeZone: .current,
            location: nil,
            softwareName: "Calo",
            softwareVersion: appVersion,
            presetName: title,
            recipe: recipe,
            oisStatus: item.oisStatusAtCapture,
            hdrMode: hdrMode,
            extraKeywords: ["ReDeveloped"]
        )

        let bakedExt = (item.bakedFilename as NSString).pathExtension.lowercased()
        let targetExportFormat: PhotoExportFormat = (bakedExt == "jpg" || bakedExt == "jpeg") ? .jpeg : .heic

        Task {
            let newBakedData: Data? = await Task.detached(priority: .userInitiated) {
                guard let data = try? Data(contentsOf: masterURL) else { return nil }
                let tempPreset = FilmPreset(name: title, recipe: recipe)
                return pipeline.renderStraightOutOfCameraPhoto(
                    rawOrCompressedData: data,
                    isRAW: false,
                    preset: tempPreset,
                    store: pStore,
                    captureMetadata: redevelopMeta,
                    hdrMode: hdrMode,
                    exportFormat: targetExportFormat
                )
            }.value

            isSavingPhoto = false
            if let newBakedData {
                store.updateReDevelopedPhoto(
                    itemID: item.id,
                    newBakedData: newBakedData,
                    newPresetName: title,
                    newRecipe: recipe,
                    newHDRMode: hdrMode
                )
                Haptics.success()
                dismiss()
            } else {
                Haptics.error()
                showTransientBanner(L10n.tr("lab.save_failed"))
            }
        }
    }

    private func exportCurrentGradeAsJPEG() {
        guard !isExportingJPEG, !isSavingPhoto else { return }
        isExportingJPEG = true
        let rawDataSnapshot = masterRawData
        let fallbackCG = masterCGImage
        let recipe = workingRecipe
        let hdrMode = workingHDRMode
        let title = resolvedTitleForReDevelop()
        let pipeline = renderPipeline
        let pStore = presetStore
        let capturedAt = targetCaptureItem?.capturedAt ?? Date()
        let oisStatus = targetCaptureItem?.oisStatusAtCapture
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let exportMeta = PhotoCaptureMetadata(
            capturedAt: capturedAt,
            timeZone: .current,
            location: nil,
            softwareName: "Calo",
            softwareVersion: appVersion,
            presetName: title,
            recipe: recipe,
            oisStatus: oisStatus,
            hdrMode: hdrMode,
            extraKeywords: ["ExportedJPG"]
        )

        Task {
            let url: URL? = await Task.detached(priority: .userInitiated) {
                let sourceData: Data?
                if let rawDataSnapshot {
                    sourceData = rawDataSnapshot
                } else if let fallbackCG {
                    sourceData = FilmRenderPipeline.encodeCGImage(fallbackCG, utType: .png, quality: 1.0)
                } else {
                    sourceData = nil
                }
                guard let sourceData else { return nil }
                let tempPreset = FilmPreset(name: title, recipe: recipe)
                guard let jpgData = pipeline.renderStraightOutOfCameraPhoto(
                    rawOrCompressedData: sourceData,
                    isRAW: false,
                    preset: tempPreset,
                    store: pStore,
                    captureMetadata: exportMeta,
                    hdrMode: hdrMode,
                    exportQuality: 0.92,
                    exportFormat: .jpeg
                ) else {
                    return nil
                }
                return CapturedPhotoStore.writeTemporaryJPEGExportData(
                    jpgData,
                    presetName: title,
                    capturedAt: capturedAt
                )
            }.value

            isExportingJPEG = false
            if let url {
                sharePayload = ShareSheetPayload(items: [url])
            } else {
                Haptics.error()
                showTransientBanner(L10n.tr("lab.save_failed"))
            }
        }
    }

    private func showTransientBanner(_ text: String) {
        withAnimation(.snappy) {
            savedBannerTitle = text
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            withAnimation(.easeOut) {
                if savedBannerTitle == text {
                    savedBannerTitle = nil
                }
            }
        }
    }

    private static func cleanedMicroTweakTitle(from base: String) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("微调")
            || trimmed.hasSuffix("微調")
            || trimmed.hasSuffix("自调")
            || trimmed.hasSuffix("自調")
            || trimmed.hasSuffix("Edited")
            || trimmed.hasSuffix("Custom")
            || trimmed.hasSuffix("調整") {
            return trimmed
        }
        return L10n.fmt("lab.custom_tweak_suffix_fmt", trimmed)
    }

    private nonisolated static func downsampleCIImageIfNeeded(_ image: CIImage, maxEdge: CGFloat) -> CIImage {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else { return image }
        let normalized = extent.origin == .zero
            ? image
            : image.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
        let longest = max(extent.width, extent.height)
        guard longest > maxEdge else {
            return normalized.cropped(to: CGRect(origin: .zero, size: extent.size))
        }
        let scale = maxEdge / longest
        let targetW = max(2.0, (extent.width * scale).rounded())
        let targetH = max(2.0, (extent.height * scale).rounded())
        return normalized
            .transformed(by: CGAffineTransform(scaleX: targetW / extent.width, y: targetH / extent.height))
            .cropped(to: CGRect(x: 0, y: 0, width: targetW, height: targetH))
    }

    private nonisolated static func downsampleIfNeeded(_ image: CGImage, maxEdge: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > maxEdge else { return image }
        let scale = CGFloat(maxEdge) / CGFloat(longest)
        let newW = max(1, Int(CGFloat(image.width) * scale))
        let newH = max(1, Int(CGFloat(image.height) * scale))
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: newW,
            height: newH,
            bitsPerComponent: 8,
            bytesPerRow: newW * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        return ctx.makeImage() ?? image
    }

    public static func makeSyntheticColorTestCard(width: Int = 960, height: Int = 720) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!

        let patches: [(CGFloat, CGFloat, CGFloat)] = [
            (0.18, 0.44, 0.76),
            (0.82, 0.64, 0.52),
            (0.24, 0.50, 0.22),
            (0.78, 0.22, 0.18),
            (0.88, 0.72, 0.22),
            (0.22, 0.56, 0.58)
        ]

        let patchW = CGFloat(width) / CGFloat(patches.count)
        for (i, rgb) in patches.enumerated() {
            ctx.setFillColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0)
            ctx.fill(CGRect(x: CGFloat(i) * patchW, y: CGFloat(height) * 0.35, width: patchW + 1, height: CGFloat(height) * 0.65))
        }

        let steps = 32
        let stepW = CGFloat(width) / CGFloat(steps)
        for s in 0..<steps {
            let v = CGFloat(s) / CGFloat(steps - 1)
            ctx.setFillColor(red: v, green: v, blue: v, alpha: 1.0)
            ctx.fill(CGRect(x: CGFloat(s) * stepW, y: 0, width: stepW + 1, height: CGFloat(height) * 0.35))
        }

        return ctx.makeImage()!
    }
}

private enum EditorModeTab: String, CaseIterable, Identifiable, Hashable {
    case presets
    case tone
    case color
    case whiteBalance
    case calibration
    case character

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .presets:      return L10n.tr("lab.tab.presets")
        case .tone:         return L10n.tr("lab.tab.tone")
        case .color:        return L10n.tr("lab.tab.color")
        case .whiteBalance: return L10n.tr("lab.tab.wb")
        case .calibration:  return L10n.tr("lab.tab.rgb")
        case .character:    return L10n.tr("lab.tab.film")
        }
    }

    var symbol: String {
        switch self {
        case .presets:      return "film.stack"
        case .tone:         return "sun.max"
        case .color:        return "drop.halffull"
        case .whiteBalance: return "square.grid.3x3"
        case .calibration:  return "circle.hexagongrid"
        case .character:    return "sparkles"
        }
    }
}

private enum AdjustmentDialID: String, Identifiable, Hashable {
    case deepFusion
    case exposure
    case contrast
    case highlights
    case shadows
    case whitePoint
    case blackPoint
    case monochrome
    case monoRed
    case monoGreen
    case saturation
    case midtoneSat
    case dirPurity
    case colorChrome
    case redHue
    case greenHue
    case blueHue
    case vignette
    case grain
    case halation

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .deepFusion:  return L10n.tr("ctrl.auto_enhance")
        case .exposure:    return L10n.tr("ctrl.exposure")
        case .contrast:    return L10n.tr("ctrl.contrast")
        case .highlights:  return L10n.tr("ctrl.highlights")
        case .shadows:     return L10n.tr("ctrl.shadows")
        case .whitePoint:  return L10n.tr("ctrl.white_point")
        case .blackPoint:  return L10n.tr("ctrl.black_point")
        case .monochrome:  return L10n.tr("lab.mono_off")
        case .monoRed:     return L10n.tr("lab.dial.mono_red")
        case .monoGreen:   return L10n.tr("lab.dial.mono_green")
        case .saturation:  return L10n.tr("ctrl.saturation")
        case .midtoneSat:  return L10n.tr("info.midtone_sat")
        case .dirPurity:   return L10n.tr("info.purity")
        case .colorChrome: return L10n.tr("info.color_chrome")
        case .redHue:      return L10n.tr("info.red_hue")
        case .greenHue:    return L10n.tr("info.green_hue")
        case .blueHue:     return L10n.tr("info.blue_hue")
        case .vignette:    return L10n.tr("info.vignette")
        case .grain:       return L10n.tr("info.grain")
        case .halation:    return L10n.tr("info.halation")
        }
    }

    var detailTitle: String {
        switch self {
        case .deepFusion:  return L10n.tr("lab.detail.auto_enhance")
        case .exposure:    return L10n.tr("lab.detail.exposure")
        case .contrast:    return L10n.tr("lab.detail.contrast")
        case .highlights:  return L10n.tr("lab.detail.highlights")
        case .shadows:     return L10n.tr("lab.detail.shadows")
        case .whitePoint:  return L10n.tr("lab.detail.white_point")
        case .blackPoint:  return L10n.tr("lab.detail.black_point")
        case .monochrome:  return L10n.tr("lab.detail.monochrome")
        case .monoRed:     return L10n.tr("lab.detail.mono_red")
        case .monoGreen:   return L10n.tr("lab.detail.mono_green")
        case .saturation:  return L10n.tr("lab.detail.saturation")
        case .midtoneSat:  return L10n.tr("lab.detail.midtone_sat")
        case .dirPurity:   return L10n.tr("lab.detail.purity")
        case .colorChrome: return L10n.tr("lab.detail.color_chrome")
        case .redHue:      return L10n.tr("lab.detail.red_hue")
        case .greenHue:    return L10n.tr("lab.detail.green_hue")
        case .blueHue:     return L10n.tr("lab.detail.blue_hue")
        case .vignette:    return L10n.tr("lab.detail.vignette")
        case .grain:       return L10n.tr("lab.detail.grain")
        case .halation:    return L10n.tr("lab.detail.halation")
        }
    }

    var symbol: String {
        switch self {
        case .deepFusion:  return "wand.and.stars"
        case .exposure:    return "plusminus.circle"
        case .contrast:    return "circle.lefthalf.filled"
        case .highlights:  return "sun.haze"
        case .shadows:     return "moon"
        case .whitePoint:  return "circle.fill"
        case .blackPoint:  return "circle.bottomhalf.filled"
        case .monochrome:  return "circle.grid.cross.left.filled"
        case .monoRed:     return "r.circle"
        case .monoGreen:   return "g.circle"
        case .saturation:  return "drop.halffull"
        case .midtoneSat:  return "waveform.path.ecg"
        case .dirPurity:   return "sparkles"
        case .colorChrome: return "paintpalette"
        case .redHue:      return "r.square"
        case .greenHue:    return "g.square"
        case .blueHue:     return "b.square"
        case .vignette:    return "circle.dashed"
        case .grain:       return "aqi.medium"
        case .halation:    return "sun.dust"
        }
    }

    var range: ClosedRange<Float> {
        switch self {
        case .deepFusion:  return 0.0...1.0
        case .exposure:    return -1.0...1.0
        case .contrast:    return -0.60...0.85
        case .highlights:  return -0.85...0.85
        case .shadows:     return -0.50...0.50
        case .whitePoint:  return -0.25...0.25
        case .blackPoint:  return -0.12...0.12
        case .monochrome:  return 0.0...1.0
        case .monoRed:     return 0.05...0.85
        case .monoGreen:   return 0.05...0.85
        case .saturation:  return 0.20...1.40
        case .midtoneSat:  return -0.35...0.65
        case .dirPurity:   return 0.0...0.80
        case .colorChrome: return 0.0...0.85
        case .redHue:      return -0.80...0.80
        case .greenHue:    return -0.80...0.80
        case .blueHue:     return -0.80...0.80
        case .vignette:    return 0.0...0.65
        case .grain:       return 0.0...0.60
        case .halation:    return 0.0...0.50
        }
    }

    var rulerOrigin: Float {
        switch self {
        case .deepFusion: return 0.0
        default:          return defaultValue
        }
    }

    var defaultValue: Float {
        switch self {
        case .deepFusion: return 0.65
        case .saturation: return 1.0
        case .monoRed:    return 0.299
        case .monoGreen:  return 0.587
        default:          return 0.0
        }
    }

    var epsilon: Float {
        switch self {
        case .blackPoint: return 0.003
        default: return 0.006
        }
    }

    var spectrumColors: [Color]? {
        switch self {
        case .redHue:
            return [Color(red: 0.92, green: 0.24, blue: 0.54), Color(red: 0.92, green: 0.26, blue: 0.24), Color(red: 1.0, green: 0.54, blue: 0.20)]
        case .greenHue:
            return [Color(red: 0.16, green: 0.76, blue: 0.64), Color(red: 0.30, green: 0.78, blue: 0.34), Color(red: 0.78, green: 0.84, blue: 0.22)]
        case .blueHue:
            return [Color(red: 0.36, green: 0.34, blue: 0.94), Color(red: 0.22, green: 0.54, blue: 0.96), Color(red: 0.18, green: 0.76, blue: 0.88)]
        default:
            return nil
        }
    }

    func normalizedDeviation(for value: Float) -> Double {
        let origin = rulerOrigin
        let delta = value - origin
        if delta >= 0 {
            let maxPos = max(1e-5, range.upperBound - origin)
            return min(1.0, Double(delta / maxPos))
        } else {
            let maxNeg = max(1e-5, origin - range.lowerBound)
            return max(-1.0, Double(delta / maxNeg))
        }
    }

    func formatCompact(_ value: Float) -> String {
        switch self {
        case .exposure:
            return String(format: "%+.1f", value)
        case .whitePoint:
            return String(format: "%+.0f", (value / 0.25) * 100.0)
        case .blackPoint:
            return String(format: "%+.0f", (value / 0.12) * 100.0)
        case .saturation:
            return String(format: "%+.0f", (value - 1.0) * 100.0)
        case .monoRed, .monoGreen:
            return String(format: "%.0f", value * 100.0)
        case .deepFusion:
            return String(format: "%.0f%%", value * 100.0)
        case .dirPurity, .colorChrome, .vignette, .grain, .halation:
            return String(format: "%.0f", value * 100.0)
        default:
            return String(format: "%+.0f", value * 100.0)
        }
    }

    func formatFull(_ value: Float) -> String {
        switch self {
        case .exposure:
            return String(format: "%+.2f EV", value)
        case .whitePoint:
            return String(format: "%+.0f", (value / 0.25) * 100.0)
        case .blackPoint:
            return String(format: "%+.0f", (value / 0.12) * 100.0)
        case .saturation:
            return String(format: "%.0f%%", value * 100.0)
        case .deepFusion:
            return String(format: "%.0f%%", value * 100.0)
        case .monoRed, .monoGreen:
            return String(format: "%.0f%%", value * 100.0)
        case .dirPurity, .colorChrome, .vignette, .grain, .halation:
            return String(format: "%.0f", value * 100.0)
        default:
            return String(format: "%+.0f", value * 100.0)
        }
    }
}

private struct NativePhotoDialButton: View {
    let dial: AdjustmentDialID
    let value: Float
    let isSelected: Bool
    let onSelect: () -> Void
    let onDoubleTapReset: () -> Void

    private var isModified: Bool {
        abs(value - dial.defaultValue) > dial.epsilon
    }

    var body: some View {
        let dev = dial.normalizedDeviation(for: value)
        let ringColor: Color = isSelected ? Color.appleCameraYellow : (isModified ? Color.white : Color.clear)

        VStack(spacing: 5) {
            ZStack {
                Circle()
                    .fill(isSelected ? Color.white.opacity(0.14) : Color.white.opacity(0.07))
                    .frame(width: 46, height: 46)

                Circle()
                    .strokeBorder(Color.white.opacity(isSelected ? 0.30 : 0.14), lineWidth: 1.5)
                    .frame(width: 46, height: 46)

                if abs(dev) > 0.01 {
                    if dev > 0 {
                        Circle()
                            .trim(from: 0, to: CGFloat(dev))
                            .stroke(ringColor, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 44, height: 44)
                    } else {
                        Circle()
                            .trim(from: CGFloat(1.0 + dev), to: 1.0)
                            .stroke(ringColor, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 44, height: 44)
                    }
                }

                if isModified && !isSelected {
                    Text(dial.formatCompact(value))
                        .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 4)
                } else {
                    Image(systemName: dial.symbol)
                        .font(.system(size: 17, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.appleCameraYellow : Color.white.opacity(0.84))
                }
            }

            Text(dial.shortTitle)
                .font(.system(size: 10, weight: isSelected ? .bold : .medium))
                .foregroundStyle(isSelected ? Color.appleCameraYellow : (isModified ? Color.white.opacity(0.92) : Color.white.opacity(0.56)))
                .lineLimit(1)
        }
        .frame(width: 54)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onDoubleTapReset()
        }
        .onTapGesture(count: 1) {
            onSelect()
        }
    }
}

private struct MonochromeDialButton: View {
    let isMonochromeOn: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(isMonochromeOn ? Color.appleCameraYellow : Color.white.opacity(0.07))
                        .frame(width: 46, height: 46)

                    Circle()
                        .strokeBorder(
                            isMonochromeOn ? Color.appleCameraYellow : Color.white.opacity(0.16),
                            lineWidth: 1.5
                        )
                        .frame(width: 46, height: 46)

                    Image(systemName: "circle.grid.cross.left.filled")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(isMonochromeOn ? .black : .white.opacity(0.84))
                }

                Text(L10n.tr(isMonochromeOn ? "lab.mono_on" : "lab.mono_off"))
                    .font(.system(size: 10, weight: isMonochromeOn ? .bold : .medium))
                    .foregroundStyle(isMonochromeOn ? Color.appleCameraYellow : Color.white.opacity(0.56))
                    .lineLimit(1)
            }
            .frame(width: 54)
        }
        .buttonStyle(.plain)
    }
}

private struct PresetFallbackSwatch: View {
    let recipe: FilmRecipe

    var body: some View {
        let shadow = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(0.18, 0.24, 0.34), recipe: recipe)
        let mid    = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(0.24, 0.50, 0.26), recipe: recipe)
        let warm   = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(0.84, 0.62, 0.44), recipe: recipe)

        LinearGradient(
            colors: [
                Color(red: Double(shadow.x), green: Double(shadow.y), blue: Double(shadow.z)),
                Color(red: Double(mid.x), green: Double(mid.y), blue: Double(mid.z)),
                Color(red: Double(warm.x), green: Double(warm.y), blue: Double(warm.z))
            ],
            startPoint: .bottomLeading,
            endPoint: .topTrailing
        )
    }
}

private struct EditableZoomablePhotoCanvas: UIViewRepresentable {
    let image: UIImage
    let layoutToken: Int
    let prefersHDR: Bool
    let onLongPressChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> CanvasScrollView {
        let scrollView = CanvasScrollView()
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 6.0
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.delegate = context.coordinator

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.preferredImageDynamicRange = prefersHDR ? .high : .standard
        imageView.isUserInteractionEnabled = true
        scrollView.addSubview(imageView)
        scrollView.imageView = imageView

        context.coordinator.imageView = imageView
        context.coordinator.scrollView = scrollView
        context.coordinator.lastLayoutToken = layoutToken

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.18
        longPress.allowableMovement = 24
        scrollView.addGestureRecognizer(longPress)

        return scrollView
    }

    func updateUIView(_ uiView: CanvasScrollView, context: Context) {
        context.coordinator.parent = self
        let oldAspect = uiView.imageView?.image.map { $0.size.width / max(1, $0.size.height) }
        let newAspect = image.size.width / max(1, image.size.height)
        uiView.imageView?.preferredImageDynamicRange = prefersHDR ? .high : .standard
        uiView.imageView?.image = image

        let tokenChanged = (context.coordinator.lastLayoutToken != layoutToken)
        let aspectChanged = oldAspect.map { abs($0 - newAspect) > 0.02 } ?? true
        if tokenChanged || aspectChanged {
            context.coordinator.lastLayoutToken = layoutToken
            uiView.layoutFittedImageIfNeeded(force: true)
        }
    }

    final class CanvasScrollView: UIScrollView {
        weak var imageView: UIImageView?
        private var lastBoundsSize: CGSize = .zero

        override func layoutSubviews() {
            super.layoutSubviews()
            if bounds.size != lastBoundsSize {
                lastBoundsSize = bounds.size
                layoutFittedImageIfNeeded(force: true)
            } else {
                centerImageContent()
            }
        }

        func layoutFittedImageIfNeeded(force: Bool) {
            guard let imageView, let img = imageView.image, bounds.width > 0, bounds.height > 0 else { return }
            if !force && imageView.frame.size != .zero { return }

            let imgSize = img.size
            guard imgSize.width > 0, imgSize.height > 0 else { return }
            let scale = min(bounds.width / imgSize.width, bounds.height / imgSize.height)
            let fittedSize = CGSize(width: imgSize.width * scale, height: imgSize.height * scale)

            setZoomScale(1.0, animated: false)
            imageView.frame = CGRect(origin: .zero, size: fittedSize)
            contentSize = fittedSize
            centerImageContent()
        }

        func centerImageContent() {
            guard let imageView else { return }
            let offsetX = max(0, (bounds.width - imageView.frame.width) * 0.5)
            let offsetY = max(0, (bounds.height - imageView.frame.height) * 0.5)
            contentInset = UIEdgeInsets(top: offsetY, left: offsetX, bottom: offsetY, right: offsetX)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: EditableZoomablePhotoCanvas
        weak var imageView: UIImageView?
        weak var scrollView: CanvasScrollView?
        var lastLayoutToken: Int = -1

        init(parent: EditableZoomablePhotoCanvas) {
            self.parent = parent
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView as? CanvasScrollView)?.centerImageContent()
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scrollView, let imageView else { return }
            Haptics.soft()
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let point = recognizer.location(in: imageView)
                let targetScale: CGFloat = 2.5
                let w = scrollView.bounds.width / targetScale
                let h = scrollView.bounds.height / targetScale
                let zoomRect = CGRect(x: point.x - w * 0.5, y: point.y - h * 0.5, width: w, height: h)
                scrollView.zoom(to: zoomRect, animated: true)
            }
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began:
                parent.onLongPressChanged(true)
            case .ended, .cancelled, .failed:
                parent.onLongPressChanged(false)
            default:
                break
            }
        }
    }
}
#endif
