#if os(iOS)
import SwiftUI
import UIKit
import GRFilmCore

/// 原生 iOS 系统照片风格全屏看图器：
/// - 异步降采样加载 + 有界缓存，杜绝主线程解码卡顿与 OOM 闪退
/// - 缩放状态与 SwiftUI `body` 重绘完全解耦，彻底修复捏合放大瞬间回弹 1.0x 的 Bug
/// - 支持双指无级缩放 (1x ~ 6x)、双击定点放大、单击隐藏工具栏、上滑或点 `i` 查看完整 EXIF/GPS/配方详情
/// - 点击「调色」无缝进入原生系统相册风格全屏编辑页（`.fullScreenCover`），告别二级表单弹窗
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
        ZStack {
            Color.black.ignoresSafeArea()

            if captureStore.items.isEmpty {
                ContentUnavailableView(
                    "暂无已拍照片",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("按下快门拍摄后，直出照片将保存在这里与系统相册中。")
                )
                .environment(\.colorScheme, .dark)
            } else {
                TabView(selection: $selectedID) {
                    ForEach(captureStore.items) { item in
                        AsyncZoomablePhotoPage(
                            item: item,
                            captureStore: captureStore,
                            onSingleTap: {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    isChromeHidden.toggle()
                                }
                            },
                            onSwipeUpForInfo: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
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

            if !isChromeHidden {
                VStack(spacing: 0) {
                    topOverlayBar
                    Spacer()
                    if let item = currentItem {
                        bottomFilmstripBar(activeItem: item)
                    }
                }
                .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(isChromeHidden)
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
                initialPreviewPlaceholder: captureStore.cachedImage(for: targetItem, maxPixelSize: 2400)
            )
        }
    }

    private var topOverlayBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("关闭相册")

            Spacer()

            if let item = currentItem {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    isShowingPhotoInfo = true
                } label: {
                    VStack(spacing: 1) {
                        HStack(spacing: 4) {
                            Text(item.presetNameAtCapture)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if item.lastEditedAt != nil {
                                Circle()
                                    .fill(Color.yellow)
                                    .frame(width: 4.5, height: 4.5)
                            }
                        }
                        Text(item.capturedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.68))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看照片详情")
            }

            Spacer()

            if let item = currentItem {
                Menu {
                    Button {
                        isShowingPhotoInfo = true
                    } label: {
                        Label("照片详情（EXIF / 位置 / 配方）", systemImage: "info.circle")
                    }

                    Button {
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
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel("更多照片操作")
            } else {
                Color.clear.frame(width: 36, height: 36)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(
            LinearGradient(
                colors: [.black.opacity(0.55), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        )
    }

    private func bottomFilmstripBar(activeItem: CapturedPhotoItem) -> some View {
        VStack(spacing: 10) {
            if captureStore.items.count > 1 {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 6) {
                            ForEach(captureStore.items) { item in
                                let isCurrent = (item.id == activeItem.id)
                                Button {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        selectedID = item.id
                                    }
                                } label: {
                                    AsyncFilmstripThumb(
                                        item: item,
                                        captureStore: captureStore,
                                        isCurrent: isCurrent
                                    )
                                }
                                .buttonStyle(.plain)
                                .id(item.id)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .onChange(of: activeItem.id) { _, newID in
                        withAnimation(.snappy(duration: 0.2)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
                .frame(height: 44)
            }

            HStack(spacing: 0) {
                // 1. 分享
                ShareLink(item: captureStore.bakedImageURL(for: activeItem)) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel("分享照片")

                Spacer()

                // 2. 照片详情（原生相册 i 图标）
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    isShowingPhotoInfo = true
                } label: {
                    Image(systemName: isShowingPhotoInfo ? "info.circle.fill" : "info.circle")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(isShowingPhotoInfo ? Color.yellow : .white)
                        .frame(width: 40, height: 40)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看照片详情信息")

                Spacer()

                // 3. 进入全屏调色编辑页
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    developingTargetItem = activeItem
                } label: {
                    Label("调色", systemImage: "slider.horizontal.3")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("进入全屏调色编辑页")

                Spacer()

                // 4. 删除
                Button(role: .destructive) {
                    deleteCurrentItem(activeItem)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel("删除照片")
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
        }
        .padding(.top, 10)
        .background(
            LinearGradient(
                colors: [.clear, .black.opacity(0.60)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        )
    }

    private func deleteCurrentItem(_ item: CapturedPhotoItem) {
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

/// 异步降采样缩略图单元格（160px 缓存，杜绝相册 OOM，跟随 revision 实时刷新）
private struct AsyncFilmstripThumb: View {
    let item: CapturedPhotoItem
    let captureStore: CapturedPhotoStore
    let isCurrent: Bool

    @State private var thumbImage: UIImage?

    private var thumbToken: String {
        "\(item.id.uuidString)_r\(item.revision)_\(item.presetNameAtCapture)"
    }

    var body: some View {
        let side: CGFloat = isCurrent ? 42 : 34
        Group {
            if let ui = thumbImage ?? captureStore.cachedImage(for: item, maxPixelSize: 160) {
                Image(uiImage: ui)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.white.opacity(0.12)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(isCurrent ? Color.yellow : .clear, lineWidth: 1.5)
        )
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
            if let cached = captureStore.cachedImage(for: item, maxPixelSize: 2400) {
                loadedImage = cached
                return
            }
            loadedImage = await captureStore.loadBakedImageAsync(for: item, maxPixelSize: 2400)
        }
    }
}

/// 原生 UIKit `UIScrollView` 驱动的无级缩放看图页：
/// - `imageView` 精确按图片真实宽高比布局并自动居中 `contentInset`，放大平移无多余黑边
/// - 仅在 `token` 真正切换图片或重冲版本变化时才更新图片，绝不因父视图刷新打断缩放手势
/// - 未放大状态（`zoomScale <= 1.02`）支持向上轻扫拉起照片详情面板，复刻 iOS 系统相册手感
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
