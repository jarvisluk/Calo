#if os(iOS)
import SwiftUI
import UIKit
import GRFilmCore

/// 严格使用原生 `NavigationStack` + 系统顶/底 `.toolbar` 的 Apple Photos 全屏看图器：
/// - 顶栏与底栏由系统原生导航栏 / 底部工具栏驱动（在 iOS 26 自动呈现原生 Liquid Glass，且全范围跟随 Dynamic Type 缩放）
/// - 底部竖窄条 Scrubber 随翻页自动居中联动，并支持点击 `i` / 标题 / 上滑查看完整 EXIF / GPS / 配方详情
/// - 点击「调色」以 `.fullScreenCover` 进入全屏原生照片编辑器，彻底告别二级表单弹窗
/// - 异步降采样缓存 + UIKit `UIScrollView` 无级缩放（1x~6x），跟随 `item.revision` 实时刷新重冲成片
public struct PhotoGalleryView: View {
    @Environment(\.dismiss) private var dismiss

    public let captureStore: CapturedPhotoStore
    public let presetStore: PresetStore
    public let renderPipeline: FilmRenderPipeline

    @State private var selectedID: UUID?
    @State private var isChromeHidden: Bool = false
    @State private var isShowingPhotoInfo: Bool = false
    @State private var developingTargetItem: CapturedPhotoItem?

    public init(
        captureStore: CapturedPhotoStore,
        presetStore: PresetStore,
        renderPipeline: FilmRenderPipeline,
        initialSelectedID: UUID? = nil
    ) {
        self.captureStore = captureStore
        self.presetStore = presetStore
        self.renderPipeline = renderPipeline
        _selectedID = State(initialValue: initialSelectedID ?? captureStore.latestItem?.id)
    }

    private var currentItem: CapturedPhotoItem? {
        if let id = selectedID, let found = captureStore.items.first(where: { $0.id == id }) {
            return found
        }
        return captureStore.latestItem
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if captureStore.items.isEmpty {
                    ContentUnavailableView(
                        "暂无已拍照片",
                        systemImage: "photo.on.rectangle.angled",
                        description: Text("按下快门拍摄后，直出照片将保存在这里与系统相册中。")
                    )
                } else {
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
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Haptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .accessibilityLabel("返回取景器")
                }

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
                                    Text(item.presetNameAtCapture)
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
                        .accessibilityLabel("查看照片详情")
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    if let item = currentItem {
                        Menu {
                            Button {
                                Haptics.tap()
                                isShowingPhotoInfo = true
                            } label: {
                                Label("照片详情（EXIF / 位置 / 配方）", systemImage: "info.circle")
                            }

                            Button {
                                Haptics.tap()
                                developingTargetItem = item
                            } label: {
                                Label("进入全屏调色 / 重冲", systemImage: "slider.horizontal.3")
                            }

                            ShareLink(item: captureStore.bakedImageURL(for: item)) {
                                Label("分享直出原图", systemImage: "square.and.arrow.up")
                            }

                            Divider()

                            Button(role: .destructive) {
                                deleteCurrentItem(item)
                            } label: {
                                Label("从相机胶卷移除", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("照片更多操作")
                    }
                }

                ToolbarItemGroup(placement: .bottomBar) {
                    if let activeItem = currentItem {
                        ShareLink(item: captureStore.bakedImageURL(for: activeItem)) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("分享照片")

                        Spacer()

                        Button {
                            Haptics.tap()
                            isShowingPhotoInfo = true
                        } label: {
                            Image(systemName: isShowingPhotoInfo ? "info.circle.fill" : "info.circle")
                                .foregroundStyle(isShowingPhotoInfo ? Color.appleCameraYellow : .white)
                        }
                        .accessibilityLabel("查看照片详情信息")

                        Spacer()

                        Button {
                            Haptics.tap()
                            developingTargetItem = activeItem
                        } label: {
                            Label("调色", systemImage: "slider.horizontal.3")
                        }
                        .accessibilityLabel("进入全屏调色编辑页")

                        Spacer()

                        Button(role: .destructive) {
                            deleteCurrentItem(activeItem)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .accessibilityLabel("删除照片")
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(.white)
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
            dismiss()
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
