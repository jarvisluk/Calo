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
        let softwareZoomFactor: CGFloat
        let snapshot: ActivePresetRenderSnapshot
    }

    private struct FrameSlot: @unchecked Sendable {
        var latestFrame: FramePayload?
        var drawScheduled: Bool = false
        var lastRenderedCIImage: CIImage?
        var pendingSnapZoom: CGFloat?
        var histogramEnabled: Bool = true
        var histogramInFlight: Bool = false
        var lastHistogramSampleTime: CFAbsoluteTime = 0
        var onHistogramUpdate: (@Sendable (ImageHistogram) -> Void)?
    }

    private struct UncheckedTextureBox: @unchecked Sendable {
        let texture: MTLTexture
    }

    private let lock = OSAllocatedUnfairLock(initialState: FrameSlot())
    private let histogramQueue = DispatchQueue(label: "com.jarvislu.grfilmcamera.histogram", qos: .utility)
    private let histogramSampleSize = (width: 96, height: 72)
    private let histogramReadbackLock = OSAllocatedUnfairLock(initialState: [UInt8](repeating: 0, count: 96 * 72 * 4))
    @MainActor private weak var mtkView: MTKView?
    @MainActor private var displayedSoftwareZoom: CGFloat = 1.0
    @MainActor private var stagingHistogramTexture: MTLTexture?

    public init(renderPipeline: FilmRenderPipeline) {
        self.renderPipeline = renderPipeline
        super.init()
    }

    public func setHistogramEnabled(_ enabled: Bool) {
        lock.withLock { $0.histogramEnabled = enabled }
    }

    public func setHistogramHandler(_ handler: (@Sendable (ImageHistogram) -> Void)?) {
        lock.withLock { $0.onHistogramUpdate = handler }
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

    /// 在硬件 `videoZoomFactor` 同步切换时调用，直接对齐虚拟裁切倍率，杜绝 1.5× ↔ 2× 切换出现跳变过冲
    public func snapSoftwareZoom(_ factor: CGFloat) {
        let clamped = max(1.0, factor)
        lock.withLock { $0.pendingSnapZoom = clamped }
    }

    /// 由 `AVCaptureVideoDataOutputSampleBufferDelegate` 在视频队列直接调用，绝不触碰 SwiftUI `@Observable`
    public func enqueueFrame(
        pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        bypassFilter: Bool,
        softwareZoomFactor: CGFloat = 1.0,
        snapshot: ActivePresetRenderSnapshot
    ) {
        let payload = FramePayload(
            pixelBuffer: pixelBuffer,
            orientation: orientation,
            bypassFilter: bypassFilter,
            softwareZoomFactor: max(1.0, softwareZoomFactor),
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
        let (payload, snapZoom): (FramePayload?, CGFloat?) = lock.withLock { slot in
            slot.drawScheduled = false
            let frame = slot.latestFrame
            slot.latestFrame = nil
            let snap = slot.pendingSnapZoom
            slot.pendingSnapZoom = nil
            return (frame, snap)
        }

        if let snapZoom {
            displayedSoftwareZoom = snapZoom
        }

        guard let frame = payload,
              let commandQueue = renderPipeline.commandQueue,
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return
        }

        let drawableSize = view.drawableSize
        guard drawableSize.width > 0, drawableSize.height > 0 else { return }

        // 仅在硬件未变焦（如 1× ↔ 1.5× 超采样虚拟取景）时做 60fps 丝滑缓动
        let targetZoom = frame.softwareZoomFactor
        let zoomDelta = targetZoom - displayedSoftwareZoom
        if abs(zoomDelta) < 0.008 {
            displayedSoftwareZoom = targetZoom
        } else {
            displayedSoftwareZoom += zoomDelta * 0.34
        }

        // 1. GPU 端直接对原生 YUV PixelBuffer 做方向校正与中心虚拟裁切（在 LUT/暗角前裁切，确保与成片 1:1 所见即所得）
        var ciImage = CIImage(cvPixelBuffer: frame.pixelBuffer).oriented(frame.orientation)
        if displayedSoftwareZoom > 1.001 {
            ciImage = renderPipeline.centerCrop(ciImage, factor: displayedSoftwareZoom)
        }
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

            // 按 12Hz 节流在同一次 GPU 提交内顺带渲染 96×72 直方图采样，绝不阻塞主线程或取景帧率
            let now = CFAbsoluteTimeGetCurrent()
            let (shouldSampleHist, histHandler): (Bool, (@Sendable (ImageHistogram) -> Void)?) = lock.withLock { slot in
                guard slot.histogramEnabled,
                      !slot.histogramInFlight,
                      now - slot.lastHistogramSampleTime >= 0.08,
                      let handler = slot.onHistogramUpdate else {
                    return (false, nil)
                }
                slot.histogramInFlight = true
                slot.lastHistogramSampleTime = now
                return (true, handler)
            }

            if shouldSampleHist, let histHandler {
                if let histTex = ensureHistogramTexture(on: commandQueue.device) {
                    let w = histogramSampleSize.width
                    let h = histogramSampleSize.height
                    let normalizedForHist = imgExtent.origin == .zero
                        ? ciImage
                        : ciImage.transformed(by: CGAffineTransform(translationX: -imgExtent.origin.x, y: -imgExtent.origin.y))
                    let histBounds = CGRect(x: 0, y: 0, width: w, height: h)
                    let histScaled = normalizedForHist
                        .transformed(by: CGAffineTransform(
                            scaleX: CGFloat(w) / imgExtent.width,
                            y: CGFloat(h) / imgExtent.height
                        ))
                        .cropped(to: histBounds)
                    let histDest = CIRenderDestination(mtlTexture: histTex, commandBuffer: commandBuffer)
                    histDest.colorSpace = renderPipeline.outputColorSpace
                    histDest.isFlipped = false
                    do {
                        _ = try renderPipeline.ciContext.startTask(toRender: histScaled, to: histDest)
                        let texBox = UncheckedTextureBox(texture: histTex)
                        let rowBytes = w * 4
                        commandBuffer.addCompletedHandler { [weak self] _ in
                            guard let self else { return }
                            self.histogramQueue.async { [weak self] in
                                guard let self else { return }
                                defer { self.lock.withLock { $0.histogramInFlight = false } }
                                let histogram = self.histogramReadbackLock.withLock { buf -> ImageHistogram in
                                    texBox.texture.getBytes(
                                        &buf,
                                        bytesPerRow: rowBytes,
                                        from: MTLRegionMake2D(0, 0, w, h),
                                        mipmapLevel: 0
                                    )
                                    return buf.withUnsafeBufferPointer { ptr in
                                        guard let base = ptr.baseAddress else { return .empty }
                                        return HistogramCalculator.compute(
                                            fromRGBA8: base,
                                            width: w,
                                            height: h,
                                            bytesPerRow: rowBytes,
                                            binCount: ImageHistogram.defaultBinCount,
                                            isBGRA: false
                                        )
                                    }
                                }
                                histHandler(histogram)
                            }
                        }
                    } catch {
                        lock.withLock { $0.histogramInFlight = false }
                    }
                } else {
                    lock.withLock { $0.histogramInFlight = false }
                }
            }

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

    @MainActor
    private func ensureHistogramTexture(on device: MTLDevice) -> MTLTexture? {
        if let existing = stagingHistogramTexture,
           existing.width == histogramSampleSize.width,
           existing.height == histogramSampleSize.height {
            return existing
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: histogramSampleSize.width,
            height: histogramSampleSize.height,
            mipmapped: false
        )
        desc.storageMode = .shared
        desc.usage = [.shaderWrite, .renderTarget, .shaderRead]
        let created = device.makeTexture(descriptor: desc)
        stagingHistogramTexture = created
        return created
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
