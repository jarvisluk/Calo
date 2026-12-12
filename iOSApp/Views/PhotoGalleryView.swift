#if os(iOS)
import SwiftUI
import UIKit
import GRFilmCore

/// 系统分享表单通用包装（用于异步导出 JPG 后调起原生 UIActivityViewController）
internal struct ShareSheetPayload: Identifiable {
    let id = UUID()
    let items: [Any]
}

internal struct ActivityShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private struct JPEGExportLoadingOverlay: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.42).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                    .tint(.appleCameraYellow)
                    .scaleEffect(1.1)
                Text(L10n.tr("lab.exporting_jpg"))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            .viewfinderScrimSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous), opacity: 0.84)
        }
        .transition(.opacity)
    }
}

/// 相册排布模式：原比例瀑布流（默认，完整呈现横竖构图）或 Apple Photos 紧凑三列方格网格
private enum GalleryLayoutMode: String {
    case waterfall
    case squareGrid
}

/// 严格使用原生 `NavigationStack` + 系统顶/底 `.toolbar` 的相机胶卷相册：
/// - 首页提供「照片瀑布流 / 紧凑方格网格」双视图，集中展示本软件拍摄的全部照片（支持多选批量分享/删除、长按上下文菜单）
/// - 点击任意照片通过原生导航栈推入 Apple Photos 全屏看图器（1×–6× 无级缩放、底部 Scrubber、EXIF/GPS/配方详情与全屏调色重冲）
public struct PhotoGalleryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    public let captureStore: CapturedPhotoStore
    public let presetStore: PresetStore
    public let renderPipeline: FilmRenderPipeline

    @State private var navigationPath: [UUID] = []
    @State private var layoutMode: GalleryLayoutMode = .waterfall
    @State private var isSelecting: Bool = false
    @State private var selectedItemIDs: Set<UUID> = []
    @State private var isConfirmingBatchDelete: Bool = false
    @State private var contextInfoItem: CapturedPhotoItem?
    @State private var developingTargetItem: CapturedPhotoItem?
    @State private var sharePayload: ShareSheetPayload?
    @State private var isExportingJPEG: Bool = false

    private let initialSelectedID: UUID?

    public init(
        captureStore: CapturedPhotoStore,
        presetStore: PresetStore,
        renderPipeline: FilmRenderPipeline,
        initialSelectedID: UUID? = nil
    ) {
        self.captureStore = captureStore
        self.presetStore = presetStore
        self.renderPipeline = renderPipeline
        self.initialSelectedID = initialSelectedID
    }

    private var waterfallColumnCount: Int {
        horizontalSizeClass == .regular ? 3 : 2
    }

    private var squareGridColumnCount: Int {
        horizontalSizeClass == .regular ? 5 : 3
    }

    private var allSelected: Bool {
        !captureStore.items.isEmpty && selectedItemIDs.count == captureStore.items.count
    }

    private var selectedPhotoURLs: [URL] {
        captureStore.items
            .filter { selectedItemIDs.contains($0.id) }
            .map { captureStore.bakedImageURL(for: $0) }
    }

    /// 贪心最短列分配算法：保持照片按拍摄时间从新到旧自然流式排布，同时让瀑布流各列高度高度均衡
    private func balancedWaterfallColumns(for items: [CapturedPhotoItem], columnCount: Int) -> [[CapturedPhotoItem]] {
        let count = max(1, columnCount)
        var columns = Array(repeating: [CapturedPhotoItem](), count: count)
        var heights = Array(repeating: CGFloat(0), count: count)

        for item in items {
            var shortestIdx = 0
            for idx in 1..<count where heights[idx] < heights[shortestIdx] {
                shortestIdx = idx
            }
            columns[shortestIdx].append(item)
            let ratio = max(0.45, min(2.2, captureStore.aspectRatio(for: item)))
            heights[shortestIdx] += (1.0 / ratio) + 0.06
        }
        return columns
    }

    public var body: some View {
        NavigationStack(path: $navigationPath) {
            ZStack {
                Color(uiColor: .systemBackground).ignoresSafeArea()

                if captureStore.items.isEmpty {
                    ContentUnavailableView(
                        L10n.tr("gallery.empty_title"),
                        systemImage: "photo.on.rectangle.angled",
                        description: Text(L10n.tr("gallery.empty_desc"))
                    )
                } else {
                    ScrollView {
                        Group {
                            if layoutMode == .waterfall {
                                waterfallContent
                            } else {
                                squareGridContent
                            }
                        }

                        // Apple Photos 风格底部总数汇总脚标
                        Text(
                            captureStore.items.count == 1
                                ? L10n.tr("gallery.count_one")
                                : L10n.fmt("gallery.count_fmt", captureStore.items.count)
                        )
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(maxWidth: .infinity)
                            .padding(.top, 18)
                            .padding(.bottom, 28)
                    }
                    .scrollIndicators(.visible)
                }
            }
            .navigationTitle(L10n.tr("gallery.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if isSelecting {
                        Button(L10n.tr(allSelected ? "common.deselect_all" : "common.select_all")) {
                            Haptics.tap()
                            if allSelected {
                                selectedItemIDs.removeAll()
                            } else {
                                selectedItemIDs = Set(captureStore.items.map(\.id))
                            }
                        }
                    } else {
                        Button {
                            Haptics.tap()
                            dismiss()
                        } label: {
                            Image(systemName: "chevron.down")
                        }
                        .accessibilityLabel(L10n.tr("gallery.back_a11y"))
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !captureStore.items.isEmpty {
                        if isSelecting {
                            Button(L10n.tr("common.done")) {
                                Haptics.tap()
                                exitSelectionMode()
                            }
                            .fontWeight(.semibold)
                        } else {
                            Button {
                                Haptics.tap()
                                withAnimation(.snappy(duration: 0.24)) {
                                    layoutMode = (layoutMode == .waterfall) ? .squareGrid : .waterfall
                                }
                            } label: {
                                Image(systemName: layoutMode == .waterfall ? "square.grid.3x3" : "rectangle.split.2x1")
                            }
                            .accessibilityLabel(L10n.tr(layoutMode == .waterfall ? "gallery.switch_grid_a11y" : "gallery.switch_waterfall_a11y"))

                            Button(L10n.tr("common.select")) {
                                Haptics.tap()
                                isSelecting = true
                                selectedItemIDs.removeAll()
                            }
                        }
                    }
                }

                if isSelecting {
                    ToolbarItemGroup(placement: .bottomBar) {
                        Menu {
                            Button {
                                Haptics.tap()
                                sharePayload = ShareSheetPayload(items: selectedPhotoURLs)
                            } label: {
                                Label(L10n.tr("gallery.share_original"), systemImage: "square.and.arrow.up")
                            }

                            Button {
                                Haptics.tap()
                                exportSelectedAsJPEG()
                            } label: {
                                Label(L10n.tr("gallery.export_jpg_batch"), systemImage: "photo.badge.arrow.down")
                            }
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .disabled(selectedItemIDs.isEmpty || isExportingJPEG)
                        .accessibilityLabel(L10n.tr("gallery.share_selected_a11y"))

                        Spacer()

                        Text(
                            selectedItemIDs.isEmpty
                                ? L10n.tr("gallery.selected_prompt")
                                : L10n.fmt("gallery.selected_count_fmt", selectedItemIDs.count)
                        )
                            .font(.subheadline.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)

                        Spacer()

                        Button(role: .destructive) {
                            Haptics.warning()
                            isConfirmingBatchDelete = true
                        } label: {
                            Image(systemName: "trash")
                        }
                        .disabled(selectedItemIDs.isEmpty)
                        .accessibilityLabel(L10n.tr("gallery.delete_selected_a11y"))
                    }
                }
            }
            .navigationDestination(for: UUID.self) { targetID in
                PhotoDetailBrowserView(
                    captureStore: captureStore,
                    presetStore: presetStore,
                    renderPipeline: renderPipeline,
                    initialSelectedID: targetID,
                    onBecameEmpty: {
                        navigationPath.removeAll()
                    }
                )
            }
            .confirmationDialog(
                selectedItemIDs.count == 1
                    ? L10n.tr("gallery.remove_confirm_title_one")
                    : L10n.fmt("gallery.remove_confirm_title_fmt", selectedItemIDs.count),
                isPresented: $isConfirmingBatchDelete,
                titleVisibility: .visible
            ) {
                Button(
                    selectedItemIDs.count == 1
                        ? L10n.tr("gallery.remove_confirm_action_one")
                        : L10n.fmt("gallery.remove_confirm_action_fmt", selectedItemIDs.count),
                    role: .destructive
                ) {
                    Haptics.warning()
                    captureStore.deleteCaptures(ids: selectedItemIDs)
                    exitSelectionMode()
                }
                Button(L10n.tr("common.cancel"), role: .cancel) {}
            } message: {
                Text(L10n.tr("gallery.remove_confirm_message"))
            }
        }
        .preferredColorScheme(.dark)
        .tint(.white)
        .task {
            await captureStore.backfillMissingAspectRatiosIfNeeded()
            if let initialID = initialSelectedID,
               navigationPath.isEmpty,
               captureStore.items.contains(where: { $0.id == initialID }) {
                navigationPath = [initialID]
            }
        }
        .sheet(item: $contextInfoItem) { item in
            PhotoInfoSheetView(
                item: item,
                captureStore: captureStore,
                onRequestEdit: {
                    contextInfoItem = nil
                    developingTargetItem = item
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .background {
            Color.clear
                .sheet(item: $sharePayload) { payload in
                    ActivityShareSheet(activityItems: payload.items)
                }
        }
        .overlay {
            if isExportingJPEG {
                JPEGExportLoadingOverlay()
            }
        }
        .fullScreenCover(item: $developingTargetItem) { targetItem in
            PhotoLabEditorView(
                presetStore: presetStore,
                renderPipeline: renderPipeline,
                initialMasterImage: nil,
                initialReferenceFilename: targetItem.masterFilename,
                initialRecipeOverride: targetItem.recipeAtCapture,
                initialPresetTitleOverride: targetItem.presetNameAtCapture,
                targetCaptureItem: targetItem,
                captureStore: captureStore,
                initialPreviewPlaceholder: captureStore.cachedImage(for: targetItem, maxPixelSize: 2400)
            )
        }
    }

    private var waterfallContent: some View {
        let columns = balancedWaterfallColumns(for: captureStore.items, columnCount: waterfallColumnCount)
        return HStack(alignment: .top, spacing: 8) {
            ForEach(0..<columns.count, id: \.self) { colIndex in
                LazyVStack(spacing: 8) {
                    ForEach(columns[colIndex]) { item in
                        galleryTile(item: item, isSquare: false)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
    }

    private var squareGridContent: some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 2), count: squareGridColumnCount)
        return LazyVGrid(columns: cols, spacing: 2) {
            ForEach(captureStore.items) { item in
                galleryTile(item: item, isSquare: true)
            }
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private func galleryTile(item: CapturedPhotoItem, isSquare: Bool) -> some View {
        let isSelected = selectedItemIDs.contains(item.id)
        let ratio = isSquare ? 1.0 : captureStore.aspectRatio(for: item)
        let cornerRadius: CGFloat = isSquare ? 0 : 10
        let pixelTarget = isSquare ? 360 : 560

        Button {
            if isSelecting {
                Haptics.tick()
                if isSelected {
                    selectedItemIDs.remove(item.id)
                } else {
                    selectedItemIDs.insert(item.id)
                }
            } else {
                Haptics.tap()
                navigationPath.append(item.id)
            }
        } label: {
            GalleryPhotoTileImage(
                item: item,
                captureStore: captureStore,
                aspectRatio: ratio,
                isSquareCrop: isSquare,
                maxPixelSize: pixelTarget,
                cornerRadius: cornerRadius,
                isSelecting: isSelecting,
                isSelected: isSelected
            )
        }
        .buttonStyle(CameraPressButtonStyle(pressedScale: isSquare ? 0.98 : 0.975))
        .contextMenu {
            if !isSelecting {
                Button {
                    Haptics.tap()
                    contextInfoItem = item
                } label: {
                    Label(L10n.tr("common.details"), systemImage: "info.circle")
                }

                Button {
                    Haptics.tap()
                    developingTargetItem = item
                } label: {
                    Label(L10n.tr("common.edit"), systemImage: "slider.horizontal.3")
                }

                ShareLink(item: captureStore.bakedImageURL(for: item)) {
                    Label(L10n.tr("common.share"), systemImage: "square.and.arrow.up")
                }

                Button {
                    Haptics.tap()
                    exportSingleAsJPEG(item)
                } label: {
                    Label(L10n.tr("gallery.export_jpg"), systemImage: "photo.badge.arrow.down")
                }

                Divider()

                Button(role: .destructive) {
                    Haptics.warning()
                    captureStore.deleteCapture(id: item.id)
                } label: {
                    Label(L10n.tr("common.remove"), systemImage: "trash")
                }
            }
        }
        .accessibilityLabel(tileAccessibilityLabel(for: item, isSelected: isSelected))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func tileAccessibilityLabel(for item: CapturedPhotoItem, isSelected: Bool) -> String {
        let timeStr = item.capturedAt.formatted(date: .abbreviated, time: .shortened)
        let presetName = L10n.presetDisplayName(item.presetNameAtCapture)
        if isSelecting {
            let stateText = L10n.tr(isSelected ? "gallery.selected_state" : "gallery.unselected_state")
            return "\(timeStr), \(presetName), \(stateText)"
        }
        return "\(timeStr), \(presetName)"
    }

    private func exitSelectionMode() {
        isSelecting = false
        selectedItemIDs.removeAll()
    }

    private func exportSingleAsJPEG(_ item: CapturedPhotoItem) {
        guard !isExportingJPEG else { return }
        isExportingJPEG = true
        let store = captureStore
        let pipeline = renderPipeline
        Task {
            let url = await store.exportJPEGFileAsync(for: item, using: pipeline)
            isExportingJPEG = false
            if let url {
                sharePayload = ShareSheetPayload(items: [url])
            }
        }
    }

    private func exportSelectedAsJPEG() {
        let selected = captureStore.items.filter { selectedItemIDs.contains($0.id) }
        guard !selected.isEmpty, !isExportingJPEG else { return }
        isExportingJPEG = true
        let store = captureStore
        let pipeline = renderPipeline
        Task {
            let urls = await store.exportJPEGFilesAsync(for: selected, using: pipeline)
            isExportingJPEG = false
            if !urls.isEmpty {
                sharePayload = ShareSheetPayload(items: urls)
            }
        }
    }
}

/// 瀑布流 / 方格网格单张异步缩略图卡片（严格按真实宽高比占位，零跳动、零主线程解码阻塞）
private struct GalleryPhotoTileImage: View {
    let item: CapturedPhotoItem
    let captureStore: CapturedPhotoStore
    let aspectRatio: CGFloat
    let isSquareCrop: Bool
    let maxPixelSize: Int
    let cornerRadius: CGFloat
    let isSelecting: Bool
    let isSelected: Bool

    @State private var loadedImage: UIImage?

    private var tileToken: String {
        "\(item.id.uuidString)_r\(item.revision)_\(item.presetNameAtCapture)_\(maxPixelSize)"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Color(uiColor: .secondarySystemBackground)
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                if let img = loadedImage ?? captureStore.cachedImage(for: item, maxPixelSize: maxPixelSize) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .clipShape(shape)
            .overlay {
                if cornerRadius > 0 {
                    shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                }
            }
            .overlay(alignment: .topLeading) {
                if !isSelecting && item.hdrModeAtCapture.isEnabled {
                    Text(item.hdrModeAtCapture.shortBadge)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.appleCameraYellow, in: Capsule())
                        .padding(6)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isSelecting {
                    ZStack {
                        Circle()
                            .fill(isSelected ? Color.appleCameraYellow : Color.black.opacity(0.45))
                            .frame(width: 24, height: 24)
                        Circle()
                            .strokeBorder(isSelected ? Color.appleCameraYellow : Color.white.opacity(0.9), lineWidth: 1.5)
                            .frame(width: 24, height: 24)
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.black)
                        }
                    }
                    .padding(8)
                } else if item.lastEditedAt != nil {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.appleCameraYellow)
                        .padding(5)
                        .background(Color.black.opacity(0.55), in: Circle())
                        .padding(6)
                }
            }
            .overlay {
                if isSelecting && isSelected {
                    shape.fill(Color.white.opacity(0.14))
                }
            }
            .task(id: tileToken) {
                if let cached = captureStore.cachedImage(for: item, maxPixelSize: maxPixelSize) {
                    loadedImage = cached
                    return
                }
                loadedImage = await captureStore.loadBakedImageAsync(for: item, maxPixelSize: maxPixelSize)
            }
    }
}

/// 严格使用原生 `NavigationStack` + 系统顶/底 `.toolbar` 的 Apple Photos 全屏单张看图器：
/// - 支持左右分页切换、底部竖窄条 Scrubber 联动、1×–6× 无级缩放、上滑/点击查看 EXIF / GPS / 配方详情、进入全屏调色重冲
private struct PhotoDetailBrowserView: View {
    let captureStore: CapturedPhotoStore
    let presetStore: PresetStore
    let renderPipeline: FilmRenderPipeline
    let onBecameEmpty: () -> Void

    @State private var selectedID: UUID?
    @State private var isChromeHidden: Bool = false
    @State private var isShowingPhotoInfo: Bool = false
    @State private var developingTargetItem: CapturedPhotoItem?
    @State private var sharePayload: ShareSheetPayload?
    @State private var isExportingJPEG: Bool = false

    init(
        captureStore: CapturedPhotoStore,
        presetStore: PresetStore,
        renderPipeline: FilmRenderPipeline,
        initialSelectedID: UUID,
        onBecameEmpty: @escaping () -> Void
    ) {
        self.captureStore = captureStore
        self.presetStore = presetStore
        self.renderPipeline = renderPipeline
        self.onBecameEmpty = onBecameEmpty
        _selectedID = State(initialValue: initialSelectedID)
    }

    private var currentItem: CapturedPhotoItem? {
        if let id = selectedID, let found = captureStore.items.first(where: { $0.id == id }) {
            return found
        }
        return captureStore.latestItem
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if !captureStore.items.isEmpty {
                TabView(selection: $selectedID) {
                    ForEach(captureStore.items) { item in
                        AsyncZoomablePhotoPage(
                            item: item,
                            captureStore: captureStore,
                            onSingleTap: {
                                Haptics.soft()
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    isChromeHidden.toggle()
                                }
                            },
                            onSwipeUpForInfo: {
                                Haptics.tap()
                                isShowingPhotoInfo = true
                            }
                        )
                        .tag(Optional(item.id))
                        .ignoresSafeArea()
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isChromeHidden, let activeItem = currentItem, captureStore.items.count > 1 {
                scrubberStrip(activeItem: activeItem)
                    .transition(.opacity)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isChromeHidden ? .hidden : .visible, for: .navigationBar, .bottomBar)
        .toolbarBackground(.visible, for: .navigationBar, .bottomBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                if let item = currentItem {
                    Button {
                        Haptics.tap()
                        isShowingPhotoInfo = true
                    } label: {
                        VStack(spacing: 1) {
                            Text(item.capturedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            HStack(spacing: 4) {
                                Text(L10n.presetDisplayName(item.presetNameAtCapture))
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                if item.hdrModeAtCapture.isEnabled {
                                    Text(item.hdrModeAtCapture.shortBadge)
                                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(Color.appleCameraYellow, in: Capsule())
                                }
                                if item.lastEditedAt != nil {
                                    Circle()
                                        .fill(Color.appleCameraYellow)
                                        .frame(width: 4.5, height: 4.5)
                                }
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.tr("gallery.view_details_a11y"))
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                if let item = currentItem {
                    Menu {
                        Button {
                            Haptics.tap()
                            isShowingPhotoInfo = true
                        } label: {
                            Label(L10n.tr("common.details"), systemImage: "info.circle")
                        }

                        Button {
                            Haptics.tap()
                            developingTargetItem = item
                        } label: {
                            Label(L10n.tr("common.edit"), systemImage: "slider.horizontal.3")
                        }

                        ShareLink(item: captureStore.bakedImageURL(for: item)) {
                            Label(L10n.tr("common.share"), systemImage: "square.and.arrow.up")
                        }

                        Button {
                            Haptics.tap()
                            exportDetailAsJPEG(item)
                        } label: {
                            Label(L10n.tr("gallery.export_jpg"), systemImage: "photo.badge.arrow.down")
                        }
                        .disabled(isExportingJPEG)

                        Divider()

                        Button(role: .destructive) {
                            deleteCurrentItem(item)
                        } label: {
                            Label(L10n.tr("common.remove"), systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel(L10n.tr("gallery.more_actions_a11y"))
                }
            }

            ToolbarItemGroup(placement: .bottomBar) {
                if let activeItem = currentItem {
                    ShareLink(item: captureStore.bakedImageURL(for: activeItem)) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel(L10n.tr("gallery.share_photo_a11y"))

                    Spacer()

                    Button {
                        Haptics.tap()
                        isShowingPhotoInfo = true
                    } label: {
                        Image(systemName: isShowingPhotoInfo ? "info.circle.fill" : "info.circle")
                            .foregroundStyle(isShowingPhotoInfo ? Color.appleCameraYellow : .white)
                    }
                    .accessibilityLabel(L10n.tr("gallery.view_details_a11y"))

                    Spacer()

                    Button {
                        Haptics.tap()
                        developingTargetItem = activeItem
                    } label: {
                        Label(L10n.tr("common.edit"), systemImage: "slider.horizontal.3")
                    }
                    .accessibilityLabel(L10n.tr("gallery.open_lab_a11y"))

                    Spacer()

                    Button(role: .destructive) {
                        deleteCurrentItem(activeItem)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel(L10n.tr("gallery.delete_photo_a11y"))
                }
            }
        }
        .statusBarHidden(isChromeHidden)
        .onChange(of: selectedID) { _, _ in
            Haptics.tick()
        }
        .sheet(isPresented: $isShowingPhotoInfo) {
            if let item = currentItem {
                PhotoInfoSheetView(
                    item: item,
                    captureStore: captureStore,
                    onRequestEdit: {
                        developingTargetItem = item
                    }
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
        .background {
            Color.clear
                .sheet(item: $sharePayload) { payload in
                    ActivityShareSheet(activityItems: payload.items)
                }
        }
        .overlay {
            if isExportingJPEG {
                JPEGExportLoadingOverlay()
            }
        }
        .fullScreenCover(item: $developingTargetItem) { targetItem in
            PhotoLabEditorView(
                presetStore: presetStore,
                renderPipeline: renderPipeline,
                initialMasterImage: nil,
                initialReferenceFilename: targetItem.masterFilename,
                initialRecipeOverride: targetItem.recipeAtCapture,
                initialPresetTitleOverride: targetItem.presetNameAtCapture,
                initialHDRModeOverride: targetItem.hdrModeAtCapture,
                targetCaptureItem: targetItem,
                captureStore: captureStore,
                initialPreviewPlaceholder: captureStore.cachedImage(for: targetItem, maxPixelSize: 2400, preferHDR: true)
            )
        }
    }

    private func scrubberStrip(activeItem: CapturedPhotoItem) -> some View {
        ScrollViewReader { scrubberProxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 2.5) {
                    ForEach(captureStore.items) { item in
                        let isCurrent = (item.id == activeItem.id)
                        Button {
                            Haptics.tap()
                            withAnimation(.snappy(duration: 0.22)) {
                                selectedID = item.id
                            }
                        } label: {
                            ApplePhotosScrubberThumb(
                                item: item,
                                captureStore: captureStore,
                                isCurrent: isCurrent
                            )
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .padding(.horizontal, isCurrent ? 5 : 0)
                        .id(item.id)
                    }
                }
                .padding(.horizontal, 20)
            }
            .frame(height: 46)
            .padding(.vertical, 6)
            .background(
                LinearGradient(
                    colors: [.clear, .black.opacity(0.45)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .onChange(of: selectedID) { _, newID in
                guard let newID else { return }
                withAnimation(.snappy(duration: 0.22)) {
                    scrubberProxy.scrollTo(newID, anchor: .center)
                }
            }
            .onAppear {
                scrubberProxy.scrollTo(activeItem.id, anchor: .center)
            }
        }
    }

    private func exportDetailAsJPEG(_ item: CapturedPhotoItem) {
        guard !isExportingJPEG else { return }
        isExportingJPEG = true
        let store = captureStore
        let pipeline = renderPipeline
        Task {
            let url = await store.exportJPEGFileAsync(for: item, using: pipeline)
            isExportingJPEG = false
            if let url {
                sharePayload = ShareSheetPayload(items: [url])
            }
        }
    }

    private func deleteCurrentItem(_ item: CapturedPhotoItem) {
        Haptics.warning()
        let all = captureStore.items
        if let idx = all.firstIndex(where: { $0.id == item.id }) {
            if idx + 1 < all.count {
                selectedID = all[idx + 1].id
            } else if idx > 0 {
                selectedID = all[idx - 1].id
            } else {
                selectedID = nil
            }
        }
        captureStore.deleteCapture(id: item.id)
        if captureStore.items.isEmpty {
            onBecameEmpty()
        }
    }
}

/// 原生 Apple Photos 竖窄条 Scrubber 缩略图单元格（160px 异步降采样缓存，跟随 revision 实时刷新）
private struct ApplePhotosScrubberThumb: View {
    let item: CapturedPhotoItem
    let captureStore: CapturedPhotoStore
    let isCurrent: Bool

    @State private var thumbImage: UIImage?

    private var thumbToken: String {
        "\(item.id.uuidString)_r\(item.revision)_\(item.presetNameAtCapture)"
    }

    var body: some View {
        Group {
            if let ui = thumbImage ?? captureStore.cachedImage(for: item, maxPixelSize: 160) {
                Image(uiImage: ui)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.white.opacity(0.12)
            }
        }
        .frame(width: isCurrent ? 36 : 22, height: isCurrent ? 42 : 36)
        .clipShape(RoundedRectangle(cornerRadius: isCurrent ? 4 : 2.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: isCurrent ? 4 : 2.5, style: .continuous)
                .strokeBorder(isCurrent ? Color.white.opacity(0.92) : .clear, lineWidth: 1.0)
        )
        .animation(.snappy(duration: 0.2), value: isCurrent)
        .task(id: thumbToken) {
            thumbImage = await captureStore.loadBakedImageAsync(for: item, maxPixelSize: 160)
        }
    }
}

/// 异步加载单页全屏图（按 item.id + revision 稳定持有 UIImage，重冲后立即可见，缩放或隐藏工具栏绝不重置 zoomScale）
private struct AsyncZoomablePhotoPage: View {
    let item: CapturedPhotoItem
    let captureStore: CapturedPhotoStore
    let onSingleTap: () -> Void
    let onSwipeUpForInfo: () -> Void

    @State private var loadedImage: UIImage?

    private var imageToken: String {
        "\(item.id.uuidString)_r\(item.revision)_\(item.presetNameAtCapture)"
    }

    var body: some View {
        ZStack {
            if let img = loadedImage {
                ZoomablePhotoPage(
                    image: img,
                    token: imageToken,
                    onSingleTap: onSingleTap,
                    onSwipeUpForInfo: onSwipeUpForInfo
                )
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: imageToken) {
            if let cached = captureStore.cachedImage(for: item, maxPixelSize: 2400, preferHDR: true) {
                loadedImage = cached
                return
            }
            loadedImage = await captureStore.loadBakedImageAsync(for: item, maxPixelSize: 2400, preferHDR: true)
        }
    }
}

/// 原生 UIKit `UIScrollView` 驱动的无级缩放看图页（支持 1x 状态向上轻扫唤起照片详情）
private struct ZoomablePhotoPage: UIViewRepresentable {
    let image: UIImage
    let token: String
    let onSingleTap: () -> Void
    let onSwipeUpForInfo: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ZoomContainerScrollView {
        let scrollView = ZoomContainerScrollView()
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
        imageView.preferredImageDynamicRange = .high
        imageView.isUserInteractionEnabled = true
        scrollView.addSubview(imageView)
        scrollView.imageView = imageView

        context.coordinator.imageView = imageView
        context.coordinator.scrollView = scrollView
        context.coordinator.currentToken = token

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        let swipeUp = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSwipeUp(_:)))
        swipeUp.direction = .up
        swipeUp.delegate = context.coordinator
        scrollView.addGestureRecognizer(swipeUp)

        return scrollView
    }

    func updateUIView(_ uiView: ZoomContainerScrollView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.currentToken != token {
            context.coordinator.currentToken = token
            uiView.setZoomScale(1.0, animated: false)
            uiView.imageView?.image = image
            uiView.layoutFittedImageIfNeeded(force: true)
        }
    }

    final class ZoomContainerScrollView: UIScrollView {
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

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var parent: ZoomablePhotoPage
        weak var imageView: UIImageView?
        weak var scrollView: ZoomContainerScrollView?
        var currentToken: String = ""

        init(parent: ZoomablePhotoPage) {
            self.parent = parent
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView as? ZoomContainerScrollView)?.centerImageContent()
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if gestureRecognizer is UISwipeGestureRecognizer {
                return (scrollView?.zoomScale ?? 1.0) <= 1.02
            }
            return false
        }

        @objc func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
            parent.onSingleTap()
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scrollView, let imageView else { return }
            Haptics.soft()
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let point = recognizer.location(in: imageView)
                let targetScale: CGFloat = 2.6
                let w = scrollView.bounds.width / targetScale
                let h = scrollView.bounds.height / targetScale
                let zoomRect = CGRect(x: point.x - w * 0.5, y: point.y - h * 0.5, width: w, height: h)
                scrollView.zoom(to: zoomRect, animated: true)
            }
        }

        @objc func handleSwipeUp(_ recognizer: UISwipeGestureRecognizer) {
            guard let scrollView, scrollView.zoomScale <= 1.02 else { return }
            parent.onSwipeUpForInfo()
        }
    }
}
#endif
