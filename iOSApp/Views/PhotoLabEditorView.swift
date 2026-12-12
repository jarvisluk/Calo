#if os(iOS)
import SwiftUI
import PhotosUI
import UIKit
import simd
import GRFilmCore

/// 严格对齐原生 Apple Photos Dark Editor HIG 的 60fps 异步胶片调色台：
/// - 纯黑暗房样张舞台 + systemYellow 苹果激活色 + 全范围 Dynamic Type 缩放 + 原生控件样式
/// - 拖标尺时后台线程先用 17³ LUT（~1ms）实时出图，松手 120ms 后自动升级 33³ 全精度渲染
/// - 完整支持影调、色彩、2D 白平衡矩阵 + 360° 色调分离、OKLab 三原色色相与可选胶片光学质感
public struct PhotoLabEditorView: View {
    @Environment(\.dismiss) private var dismiss

    public let presetStore: PresetStore
    public let renderPipeline: FilmRenderPipeline
    public let initialMasterImage: CGImage?
    public let initialReferenceFilename: String?
    public let targetCaptureItem: CapturedPhotoItem?
    public let captureStore: CapturedPhotoStore?

    @ScaledMetric(relativeTo: .body) private var wbPadHeight: CGFloat = 170
    @ScaledMetric(relativeTo: .body) private var wheelDiameter: CGFloat = 128

    @State private var workingRecipe: FilmRecipe
    @State private var editingExistingUserPresetID: UUID?
    @State private var draftPresetName: String
    @State private var masterCGImage: CGImage
    @State private var previewUIImage: UIImage?
    @State private var isPressingOriginal: Bool = false
    @State private var selectedSection: LabCategory = .tone
    @State private var pickedPhotoItem: PhotosPickerItem?
    @State private var exportedCubeURL: URL?

    @State private var isShowingSaveAlert = false
    @State private var saveOverwritesCurrent = false
    @State private var savedBannerTitle: String?
    @State private var renderTask: Task<Void, Never>?

    enum LabCategory: String, CaseIterable, Identifiable {
        case tone = "影调"
        case color = "色彩"
        case whiteBalance = "色调"
        case calibration = "三原色"
        case character = "质感"

        var id: String { rawValue }
    }

    public init(
        presetStore: PresetStore,
        renderPipeline: FilmRenderPipeline,
        initialMasterImage: CGImage?,
        initialReferenceFilename: String?,
        initialRecipeOverride: FilmRecipe? = nil,
        initialPresetTitleOverride: String? = nil,
        targetCaptureItem: CapturedPhotoItem? = nil,
        captureStore: CapturedPhotoStore? = nil
    ) {
        self.presetStore = presetStore
        self.renderPipeline = renderPipeline
        self.initialMasterImage = initialMasterImage
        self.initialReferenceFilename = initialReferenceFilename
        self.targetCaptureItem = targetCaptureItem
        self.captureStore = captureStore

        let active = presetStore.activePreset
        let baseRecipe = initialRecipeOverride ?? active.recipe
        let baseTitle: String = {
            if let customTitle = initialPresetTitleOverride, customTitle != BuiltinPresets.neutral.name {
                return "\(customTitle) 微调"
            }
            if active.id == BuiltinPresets.neutralID {
                return "自定义直出"
            }
            return active.isBuiltIn ? "\(active.name) 自调" : active.name
        }()

        _workingRecipe = State(initialValue: baseRecipe)
        _editingExistingUserPresetID = State(initialValue: (initialRecipeOverride == nil && !active.isBuiltIn) ? active.id : nil)
        _draftPresetName = State(initialValue: baseTitle)
        _masterCGImage = State(initialValue: Self.downsampleIfNeeded(initialMasterImage ?? Self.makeSyntheticColorTestCard(), maxEdge: 1400))
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                samplePreviewHeader

                Rectangle()
                    .fill(Color.white.opacity(0.10))
                    .frame(height: 0.5)

                List {
                    Section {
                        Picker("调整维度", selection: $selectedSection) {
                            ForEach(LabCategory.allCases) { cat in
                                Text(cat.rawValue).tag(cat)
                            }
                        }
                        .pickerStyle(.segmented)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowBackground(Color.clear)
                    }

                    switch selectedSection {
                    case .tone:
                        toneCurveSection
                    case .color:
                        colorSaturationSection
                    case .whiteBalance:
                        whiteBalanceAndSplitSection
                    case .calibration:
                        primaryCalibrationSection
                    case .character:
                        filmCharacterSection
                    }

                    presetManagementSection
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(Color.black)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("调色台")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        Haptics.tap()
                        dismiss()
                    }
                    .foregroundStyle(.white.opacity(0.88))
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Section("切换胶片色彩基底") {
                            Button("还原无滤镜标准色") {
                                Haptics.detent()
                                workingRecipe = .neutral
                                editingExistingUserPresetID = nil
                                draftPresetName = "自定义直出"
                            }
                            ForEach(presetStore.allPresets) { preset in
                                Button {
                                    Haptics.tap()
                                    workingRecipe = preset.recipe
                                    if preset.isBuiltIn {
                                        editingExistingUserPresetID = nil
                                        draftPresetName = "\(preset.name) 自调"
                                    } else {
                                        editingExistingUserPresetID = preset.id
                                        draftPresetName = preset.name
                                    }
                                } label: {
                                    Label(preset.name, systemImage: preset.isBuiltIn ? "film" : "bookmark.fill")
                                }
                            }
                        }

                        if targetCaptureItem != nil, captureStore != nil {
                            Section("当前照片重冲") {
                                Button {
                                    Haptics.tap()
                                    reDevelopTargetPhoto()
                                } label: {
                                    Label("用当前配方重冲覆盖此照片", systemImage: "photo.badge.checkmark")
                                }
                            }
                        }

                        if let cubeURL = exportedCubeURL {
                            Section("3D LUT 导出") {
                                ShareLink(item: cubeURL) {
                                    Label("导出当前配方 33³ .cube", systemImage: "square.and.arrow.up")
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(.white.opacity(0.88))
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    if editingExistingUserPresetID != nil {
                        Menu("存储") {
                            Button {
                                Haptics.tap()
                                saveOverwritesCurrent = true
                                commitSavePreset()
                            } label: {
                                Label("更新“\(draftPresetName)”并设为直出", systemImage: "arrow.triangle.2.circlepath")
                            }

                            Button {
                                Haptics.tap()
                                saveOverwritesCurrent = false
                                isShowingSaveAlert = true
                            } label: {
                                Label("另存为新直出预设…", systemImage: "plus.circle")
                            }
                        }
                        .fontWeight(.semibold)
                    } else {
                        Button("存储") {
                            Haptics.tap()
                            saveOverwritesCurrent = false
                            isShowingSaveAlert = true
                        }
                        .fontWeight(.semibold)
                    }
                }
            }
            .alert("存储为相机直出预设", isPresented: $isShowingSaveAlert) {
                TextField("预设名称（如：理光街拍直出）", text: $draftPresetName)
                Button("取消", role: .cancel) {
                    Haptics.tap()
                }
                Button("存储并启用直出") {
                    commitSavePreset()
                }
            } message: {
                Text("保存后将烘焙为 Display P3 33³ 3D LUT 并设为当前相机预设，后续取景与快门成片均按此色彩直出。")
            }
            .onChange(of: selectedSection) { _, _ in
                Haptics.tick()
            }
            .onChange(of: workingRecipe.isMonochrome) { _, _ in
                Haptics.tap()
            }
            .task {
                scheduleAsyncPreviewRender(fullQualityImmediately: true)
            }
            .onChange(of: workingRecipe) { _, _ in
                scheduleAsyncPreviewRender(fullQualityImmediately: false)
            }
            .onChange(of: pickedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Haptics.tap()
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self) {
                        let orientedCG = await Task.detached(priority: .userInitiated) {
                            CapturedPhotoStore.decodeOrientedCGImage(from: data, maxPixelSize: 1400)
                        }.value
                        if let cg = orientedCG {
                            masterCGImage = cg
                            scheduleAsyncPreviewRender(fullQualityImmediately: true)
                        }
                    }
                }
            }
            .onDisappear {
                renderTask?.cancel()
            }
        }
        .preferredColorScheme(.dark)
        .tint(.appleCameraYellow)
    }

    private var samplePreviewHeader: some View {
        ZStack(alignment: .bottom) {
            Color.black

            Group {
                if isPressingOriginal {
                    Image(decorative: masterCGImage, scale: 1.0, orientation: .up)
                        .resizable()
                        .scaledToFit()
                } else if let uiImage = previewUIImage {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.vertical, 6)

            VStack {
                HStack {
                    if isPressingOriginal {
                        Text("原片")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .viewfinderScrimSurface(in: Capsule(), opacity: 0.76)
                    } else if let savedTitle = savedBannerTitle {
                        Label(savedTitle, systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .viewfinderScrimSurface(in: Capsule(), opacity: 0.80)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    Spacer()

                    PhotosPicker(selection: $pickedPhotoItem, matching: .images) {
                        Image(systemName: "photo.badge.arrow.down")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .viewfinderScrimSurface(in: Circle(), opacity: 0.72)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("更换参考照片")
                }
                .padding(10)
                Spacer()
            }
        }
        .frame(height: 256)
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: 0.15, maximumDistance: 30, pressing: { pressing in
            if isPressingOriginal != pressing {
                isPressingOriginal = pressing
                if pressing {
                    Haptics.soft()
                } else {
                    Haptics.tick()
                }
            }
        }, perform: {})
    }

    // MARK: - 1. 影调曲线分区
    private var toneCurveSection: some View {
        Section {
            HIGSliderRow(
                title: "曝光补偿",
                symbol: "plusminus.circle",
                value: $workingRecipe.exposureEV,
                range: -1.0...1.0,
                defaultValue: 0.0,
                format: "%+.2f EV"
            )
            HIGSliderRow(
                title: "对比度",
                symbol: "circle.lefthalf.filled",
                value: $workingRecipe.contrast,
                range: -0.60...0.85,
                defaultValue: 0.0
            )
            HIGSliderRow(
                title: "高光",
                symbol: "sun.haze",
                value: Binding(
                    get: { -workingRecipe.highlightRollOff },
                    set: { workingRecipe.highlightRollOff = -$0 }
                ),
                range: -0.85...0.85,
                defaultValue: 0.0
            )
            HIGSliderRow(
                title: "暗部",
                symbol: "moon",
                value: Binding(
                    get: { -workingRecipe.shadowToe },
                    set: { workingRecipe.shadowToe = -$0 }
                ),
                range: -0.50...0.50,
                defaultValue: 0.0
            )
            HIGSliderRow(
                title: "白点",
                symbol: "circle.fill",
                value: $workingRecipe.whitePoint,
                range: -0.25...0.25,
                defaultValue: 0.0
            )
            HIGSliderRow(
                title: "黑点",
                symbol: "circle.bottomhalf.filled",
                value: $workingRecipe.blackFloorLift,
                range: -0.12...0.12,
                defaultValue: 0.0,
                format: "%+.3f"
            )
        } header: {
            Text("曝光与影调曲线")
        } footer: {
            Text("长按上方样张可对比原片；高光与暗部向左压暗、向右提亮；双击滑条或标题复位默认。")
        }
    }

    // MARK: - 2. 饱和度与色彩密度分区
    private var colorSaturationSection: some View {
        Section("饱和度与色彩密度") {
            Toggle(isOn: $workingRecipe.isMonochrome) {
                Label("黑白模式", systemImage: "circle.grid.cross.left.filled")
                    .font(.body)
            }
            .tint(.appleCameraYellow)

            if workingRecipe.isMonochrome {
                HIGSliderRow(
                    title: "红色滤镜权重（压暗蓝天）",
                    symbol: "r.circle",
                    value: $workingRecipe.monoChannelWeights.x,
                    range: 0.05...0.85,
                    defaultValue: 0.299
                )
                HIGSliderRow(
                    title: "绿色滤镜权重（肤色亮度）",
                    symbol: "g.circle",
                    value: $workingRecipe.monoChannelWeights.y,
                    range: 0.05...0.85,
                    defaultValue: 0.587
                )
            } else {
                HIGSliderRow(
                    title: "基础饱和度",
                    symbol: "drop.halffull",
                    value: $workingRecipe.baseSaturation,
                    range: 0.2...1.40,
                    defaultValue: 1.0
                )
                HIGSliderRow(
                    title: "中间调饱和增益",
                    symbol: "waveform.path.ecg",
                    value: $workingRecipe.midtoneSaturationBoost,
                    range: -0.35...0.65,
                    defaultValue: 0.0
                )
                HIGSliderRow(
                    title: "色彩纯净度（DIR 耦合）",
                    symbol: "sparkles",
                    value: $workingRecipe.dirCouplerPurity,
                    range: 0.0...0.80,
                    defaultValue: 0.0
                )
                HIGSliderRow(
                    title: "高饱和色彩密度（Color Chrome）",
                    symbol: "paintpalette",
                    value: $workingRecipe.colorChromeDensity,
                    range: 0.0...0.85,
                    defaultValue: 0.0
                )
            }
        }
    }

    // MARK: - 3. OKLab 三原色平滑色相校准
    private var primaryCalibrationSection: some View {
        Section {
            HIGSliderRow(
                title: "红色色相（品红 ↔ 暖橙红）",
                symbol: "r.square.fill",
                value: $workingRecipe.redHueShift,
                range: -0.80...0.80,
                defaultValue: 0.0
            )
            HIGSliderRow(
                title: "绿色色相（翠青 ↔ 暖黄绿）",
                symbol: "g.square.fill",
                value: $workingRecipe.greenHueShift,
                range: -0.80...0.80,
                defaultValue: 0.0
            )
            HIGSliderRow(
                title: "蓝色色相（深钴蓝 ↔ 理光青蓝）",
                symbol: "b.square.fill",
                value: $workingRecipe.blueHueShift,
                range: -0.80...0.80,
                defaultValue: 0.0
            )
        } header: {
            Text("OKLab 三原色平滑色相校准")
        } footer: {
            Text("基于 OKLab 余弦瓣平滑旋转色相角，无色阶断层且严格保持中性黑白灰零偏色。")
        }
    }

    // MARK: - 4. 二维白平衡偏移矩阵 + 360° 双色轮色调分离
    private var whiteBalanceAndSplitSection: some View {
        let isWBModified = abs(workingRecipe.wbTemperatureShift) > 0.005 || abs(workingRecipe.wbTintShift) > 0.005
        let isSplitModified = simd_length(workingRecipe.shadowTint) > 0.002
            || simd_length(workingRecipe.highlightTint) > 0.002
            || abs(workingRecipe.splitBalance - 0.50) > 0.015
        let clampedWheel = min(144, max(112, wheelDiameter))

        return Group {
            Section {
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Label("2D 白平衡矩阵", systemImage: "square.grid.3x3")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(String(format: "A/B %+.0f · G/M %+.0f",
                                    workingRecipe.wbTemperatureShift * 100.0,
                                    workingRecipe.wbTintShift * 100.0))
                            .font(.subheadline.monospacedDigit().weight(.medium))
                            .foregroundStyle(isWBModified ? Color.appleCameraYellow : .secondary)

                        if isWBModified {
                            Button {
                                Haptics.detent()
                                withAnimation(.snappy(duration: 0.18)) {
                                    workingRecipe.wbTemperatureShift = 0.0
                                    workingRecipe.wbTintShift = 0.0
                                }
                            } label: {
                                Text("复位")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Color.appleCameraYellow)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(Color.appleCameraYellow.opacity(0.16), in: Capsule())
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
                        }
                    }

                    WhiteBalanceMatrixPad(
                        xValue: $workingRecipe.wbTemperatureShift,
                        yValue: $workingRecipe.wbTintShift,
                        xRange: -0.80...0.80,
                        yRange: -0.80...0.80,
                        baselineX: 0.0,
                        baselineY: 0.0,
                        yTopIsMin: true
                    )
                    .frame(height: min(210, max(150, wbPadHeight)))
                }
                .padding(.vertical, 4)
            } header: {
                Text("亮度守恒二维白平衡矩阵")
            } footer: {
                Text("X 轴控制冷蓝 (B) 与暖琥珀 (A)，Y 轴控制青绿 (G) 与洋红 (M)；双击矩阵归零。")
            }

            Section {
                VStack(spacing: 10) {
                    if isSplitModified {
                        HStack {
                            Spacer()
                            Button {
                                Haptics.detent()
                                withAnimation(.snappy(duration: 0.18)) {
                                    workingRecipe.shadowTint = .zero
                                    workingRecipe.highlightTint = .zero
                                    workingRecipe.splitBalance = 0.50
                                }
                            } label: {
                                Text("复位色调分离")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Color.appleCameraYellow)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(Color.appleCameraYellow.opacity(0.16), in: Capsule())
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
                        }
                    }

                    HStack {
                        Spacer()
                        ColorGradingWheel(
                            rgbTint: $workingRecipe.shadowTint,
                            title: "暗部色调",
                            diameter: clampedWheel
                        )
                        Spacer()
                        ColorGradingWheel(
                            rgbTint: $workingRecipe.highlightTint,
                            title: "高光色调",
                            diameter: clampedWheel
                        )
                        Spacer()
                    }
                }
                .padding(.vertical, 6)

                HIGSliderRow(
                    title: "暗部 / 高光分离平衡",
                    symbol: "scale.3d",
                    value: $workingRecipe.splitBalance,
                    range: 0.15...0.85,
                    defaultValue: 0.50
                )
            } header: {
                Text("360° 色调分离（Split Toning）")
            } footer: {
                Text("自由旋转暗部与高光的色相与浓度，纯黑与纯白两端自动收敛，绝不染脏画面；双击任意色轮复位。")
            }
        }
    }

    // MARK: - 5. 可选胶片光学质感
    private var filmCharacterSection: some View {
        Section {
            HIGSliderRow(
                title: "镜头光学暗角",
                symbol: "circle.dashed",
                value: $workingRecipe.vignetteAmount,
                range: 0.0...0.65,
                defaultValue: 0.0
            )
            HIGSliderRow(
                title: "单色银盐颗粒",
                symbol: "aqi.medium",
                value: $workingRecipe.grainIntensity,
                range: 0.0...0.60,
                defaultValue: 0.0
            )
            HIGSliderRow(
                title: "高光红晕（Halation）",
                symbol: "sun.dust",
                value: $workingRecipe.halationAmount,
                range: 0.0...0.50,
                defaultValue: 0.0
            )
        } header: {
            Text("可选空间光学质感")
        } footer: {
            Text("默认关闭颗粒与暗角以保持通透；如需胶片质感可按需轻度叠加，由 Metal 管线统一渲染。")
        }
    }

    @ViewBuilder
    private var presetManagementSection: some View {
        if !presetStore.userPresets.isEmpty {
            Section("我保存的直出预设") {
                ForEach(presetStore.userPresets) { userPreset in
                    Button {
                        Haptics.tap()
                        workingRecipe = userPreset.recipe
                        editingExistingUserPresetID = userPreset.id
                        draftPresetName = userPreset.name
                        presetStore.activePresetID = userPreset.id
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(userPreset.name)
                                    .font(.body.weight(presetStore.activePresetID == userPreset.id ? .semibold : .regular))
                                    .foregroundStyle(presetStore.activePresetID == userPreset.id ? Color.appleCameraYellow : .primary)
                                Text(userPreset.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if presetStore.activePresetID == userPreset.id {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Color.appleCameraYellow)
                            }
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button("删除", role: .destructive) {
                            Haptics.warning()
                            try? presetStore.deleteUserPreset(id: userPreset.id)
                            if editingExistingUserPresetID == userPreset.id {
                                editingExistingUserPresetID = nil
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 后台两级异步渲染
    private func scheduleAsyncPreviewRender(fullQualityImmediately: Bool) {
        renderTask?.cancel()
        let recipeSnapshot = workingRecipe
        let master = masterCGImage
        let pipeline = renderPipeline
        let store = presetStore
        let exportTitle = draftPresetName.isEmpty ? "GRFilm_Custom" : draftPresetName

        renderTask = Task {
            if !fullQualityImmediately {
                let fastCG = await Task.detached(priority: .userInitiated) {
                    pipeline.renderGradedCGImage(
                        from: master,
                        recipe: recipeSnapshot,
                        lutDimension: CubeLUTGenerator.previewDimension
                    )
                }.value
                guard !Task.isCancelled else { return }
                if let fastCG {
                    previewUIImage = UIImage(cgImage: fastCG)
                }
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
            }

            let (hiResCG, cubeURL) = await Task.detached(priority: .utility) {
                let cg = pipeline.renderGradedCGImage(
                    from: master,
                    recipe: recipeSnapshot,
                    lutDimension: CubeLUTGenerator.defaultDimension
                )
                let url = try? store.exportCubeFile(
                    title: exportTitle,
                    id: UUID(uuidString: "99999999-0000-0000-0000-000000000001")!,
                    recipe: recipeSnapshot,
                    colorSpace: .sRGB
                )
                return (cg, url)
            }.value

            guard !Task.isCancelled else { return }
            if let hiResCG {
                previewUIImage = UIImage(cgImage: hiResCG)
            }
            if let cubeURL {
                exportedCubeURL = cubeURL
            }
        }
    }

    private func commitSavePreset() {
        do {
            let saved = try presetStore.saveUserPresetFromPhotoGrade(
                name: draftPresetName,
                subtitle: "实拍样张调色直出预设",
                recipe: workingRecipe,
                referencePhotoFilename: initialReferenceFilename,
                existingPresetID: saveOverwritesCurrent ? editingExistingUserPresetID : nil,
                activateImmediatelyForSOOC: true
            )
            editingExistingUserPresetID = saved.id
            draftPresetName = saved.name
            Haptics.success()
            showTransientBanner("已启用“\(saved.name)”直出")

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

    private func reDevelopTargetPhoto() {
        guard let item = targetCaptureItem, let store = captureStore else { return }
        let masterURL = store.masterImageURL(for: item)
        let recipe = workingRecipe
        let title = draftPresetName.isEmpty ? "自定义重冲" : draftPresetName
        let pipeline = renderPipeline
        let pStore = presetStore
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let redevelopMeta = PhotoCaptureMetadata(
            capturedAt: item.capturedAt,
            timeZone: .current,
            location: nil, // 保留副底片中已有的原始 GPS 位置信息
            softwareName: "GR Film Cam",
            softwareVersion: appVersion,
            presetName: title,
            recipe: recipe,
            oisStatus: item.oisStatusAtCapture,
            extraKeywords: ["ReDeveloped"]
        )

        Task {
            let newBakedData: Data? = await Task.detached(priority: .userInitiated) {
                guard let data = try? Data(contentsOf: masterURL) else { return nil }
                let tempPreset = FilmPreset(name: title, recipe: recipe)
                return pipeline.renderStraightOutOfCameraPhoto(
                    rawOrCompressedData: data,
                    isRAW: false,
                    preset: tempPreset,
                    store: pStore,
                    captureMetadata: redevelopMeta
                )
            }.value

            if let newBakedData {
                store.updateReDevelopedPhoto(
                    itemID: item.id,
                    newBakedData: newBakedData,
                    newPresetName: title,
                    newRecipe: recipe
                )
                Haptics.success()
                showTransientBanner("已重冲并更新照片")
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

    private static func downsampleIfNeeded(_ image: CGImage, maxEdge: Int) -> CGImage {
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

/// 原生 Apple Photos 编辑风格参数标尺行（随 Dynamic Type 自动缩放 + 双击滑条/标题复位）
private struct HIGSliderRow: View {
    let title: String
    let symbol: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    var defaultValue: Float = 0.0
    var format: String = "%+.2f"

    @ScaledMetric(relativeTo: .subheadline) private var symbolWidth: CGFloat = 22

    private var isModified: Bool {
        abs(value - defaultValue) > 0.005
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.callout)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(isModified ? Color.appleCameraYellow : .secondary)
                    .frame(width: symbolWidth)

                Text(title)
                    .font(.callout)
                    .foregroundStyle(.primary)

                Spacer()

                Text(String(format: format, value))
                    .font(.subheadline.monospacedDigit().weight(isModified ? .semibold : .regular))
                    .foregroundStyle(isModified ? Color.appleCameraYellow : .secondary)
                    .fixedSize()
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                Haptics.detent()
                withAnimation(.snappy(duration: 0.18)) {
                    value = defaultValue
                }
            }

            PrecisionRulerSlider(
                value: $value,
                range: range,
                baseline: defaultValue
            )
        }
        .padding(.vertical, 2)
    }
}
#endif
