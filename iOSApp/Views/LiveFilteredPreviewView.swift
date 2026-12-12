#if os(iOS)
import SwiftUI
import MetalKit
import CoreImage
import ImageIO
import os
import GRFilmCore

/// 脱离 SwiftUI 视图树刷新的零拷贝 GPU 实时滤镜渲染控制器（遵循 Apple AVCamFilter 标准架构）
/// - 复用 `FilmRenderPipeline` 的同一个 `MTLDevice` 与 `MTLCommandQueue`
/// - 使用 `CIRenderDestination` 惰性获取 `CAMetalLayer` drawable，并配置 Display P3 广色域显示
/// - 在 GPU 端完成方向旋转（无需 AVFoundation 连接层做昂贵的像素缓冲拷贝旋转）
public final class MetalPreviewRenderer: NSObject, MTKViewDelegate, @unchecked Sendable {
    public let renderPipeline: FilmRenderPipeline

    private struct FramePayload: @unchecked Sendable {
        let pixelBuffer: CVPixelBuffer
        let orientation: CGImagePropertyOrientation
        let bypassFilter: Bool
        let snapshot: ActivePresetRenderSnapshot
    }

    private struct FrameSlot: @unchecked Sendable {
        var latestFrame: FramePayload?
        var drawScheduled: Bool = false
        var lastRenderedCIImage: CIImage?
    }

    private let lock = OSAllocatedUnfairLock(initialState: FrameSlot())
    @MainActor private weak var mtkView: MTKView?

    public init(renderPipeline: FilmRenderPipeline) {
        self.renderPipeline = renderPipeline
        super.init()
    }

    @MainActor
    public func attach(to view: MTKView) {
        self.mtkView = view
        view.device = renderPipeline.metalDevice ?? MTLCreateSystemDefaultDevice()
        view.framebufferOnly = false
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.backgroundColor = .black
        if let metalLayer = view.layer as? CAMetalLayer {
            metalLayer.colorspace = renderPipeline.outputColorSpace
            metalLayer.framebufferOnly = false
        }
        view.delegate = self
    }

    /// 由 `AVCaptureVideoDataOutputSampleBufferDelegate` 在视频队列直接调用，绝不触碰 SwiftUI `@Observable`
    public func enqueueFrame(
        pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        bypassFilter: Bool,
        snapshot: ActivePresetRenderSnapshot
    ) {
        let payload = FramePayload(
            pixelBuffer: pixelBuffer,
            orientation: orientation,
            bypassFilter: bypassFilter,
            snapshot: snapshot
        )

        let shouldDispatch: Bool = lock.withLock { slot in
            // 原子替换为最新帧，旧未绘制帧立刻释放回 AVFoundation buffer pool，绝不饿死缓冲池
            slot.latestFrame = payload
            if slot.drawScheduled {
                return false
            }
            slot.drawScheduled = true
            return true
        }

        if shouldDispatch {
            DispatchQueue.main.async { [weak self] in
                self?.triggerDrawOnMain()
            }
        }
    }

    @MainActor
    private func triggerDrawOnMain() {
        mtkView?.draw()
    }

    /// 导出最近一帧取景画面用于真机画质对齐审计（所见 vs 所得对比）
    public func captureLatestPreviewJPEG(quality: Float = 0.90) -> Data? {
        let latest: CIImage? = lock.withLock { $0.lastRenderedCIImage }
        guard let ci = latest, !ci.extent.isEmpty else { return nil }
        guard let cg = renderPipeline.ciContext.createCGImage(
            ci,
            from: ci.extent,
            format: .RGBA8,
            colorSpace: renderPipeline.outputColorSpace
        ) else {
            return nil
        }
        return FilmRenderPipeline.encodeCGImage(cg, utType: .jpeg, quality: quality)
    }

    @MainActor
    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    @MainActor
    public func draw(in view: MTKView) {
        let payload: FramePayload? = lock.withLock { slot in
            slot.drawScheduled = false
            let frame = slot.latestFrame
            slot.latestFrame = nil
            return frame
        }

        guard let frame = payload,
              let commandQueue = renderPipeline.commandQueue,
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return
        }

        let drawableSize = view.drawableSize
        guard drawableSize.width > 0, drawableSize.height > 0 else { return }

        // 1. GPU 端直接对原生 YUV PixelBuffer 做方向校正与色彩渲染（零 CPU 拷贝）
        var ciImage = CIImage(cvPixelBuffer: frame.pixelBuffer).oriented(frame.orientation)
        if !frame.bypassFilter {
            ciImage = renderPipeline.applyFilmRecipe(
                to: ciImage,
                recipe: frame.snapshot.preset.recipe,
                prebakedCubeData: frame.snapshot.cubeData,
                lutDimension: frame.snapshot.lutDimension,
                applySpatialEffects: true
            )
        }

        let imgExtent = ciImage.extent
        guard imgExtent.width > 0, imgExtent.height > 0 else { return }

        // 2. Aspect-Fill 居中铺满取景窗（当取景窗为 4:3 且视频流为 4:3 时精确 1:1 零裁切）
        let scaleX = drawableSize.width / imgExtent.width
        let scaleY = drawableSize.height / imgExtent.height
        let scale = max(scaleX, scaleY)

        let scaledWidth = imgExtent.width * scale
        let scaledHeight = imgExtent.height * scale
        let offsetX = (drawableSize.width - scaledWidth) * 0.5 - imgExtent.origin.x * scale
        let offsetY = (drawableSize.height - scaledHeight) * 0.5 - imgExtent.origin.y * scale

        let transformed = ciImage
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))

        // 3. 使用 Apple 推荐的 CIRenderDestination 惰性获取 drawable，避免阻塞 CAMetalLayer 池
        guard let drawable = view.currentDrawable else { return }
        let destination = CIRenderDestination(
            width: Int(drawableSize.width),
            height: Int(drawableSize.height),
            pixelFormat: view.colorPixelFormat,
            commandBuffer: commandBuffer,
            mtlTextureProvider: { () -> MTLTexture in
                drawable.texture
            }
        )
        destination.colorSpace = renderPipeline.outputColorSpace
        destination.isFlipped = true

        do {
            _ = try renderPipeline.ciContext.startTask(toRender: transformed, to: destination)
            commandBuffer.present(drawable)
            commandBuffer.commit()
        } catch {
            // 渲染失败时安全丢弃本帧，避免卡死取景流
        }

        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--audit-capture") {
            let captured = ciImage
            lock.withLock { $0.lastRenderedCIImage = captured }
        }
        #endif
    }
}

/// 极简 SwiftUI 包装器：仅负责创建与托管 `MTKView`，永不因帧率更新触发 SwiftUI `body` 重绘
public struct LiveFilteredPreviewView: UIViewRepresentable {
    public let renderer: MetalPreviewRenderer

    public init(renderer: MetalPreviewRenderer) {
        self.renderer = renderer
    }

    public func makeUIView(context: Context) -> MTKView {
        let mtkView = MTKView(frame: .zero, device: renderer.renderPipeline.metalDevice)
        renderer.attach(to: mtkView)
        return mtkView
    }

    public func updateUIView(_ uiView: MTKView, context: Context) {
        // 渲染全部由 MetalPreviewRenderer 在视频队列与 MTKView 之间直连完成，此处无需触发重绘
    }
}
#endif
