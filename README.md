# GRFilmCamera (iOS 原生胶片/理光 GR 风格直出相机)

纯原生 **Swift 6 + SwiftUI + AVFoundation + Metal + Core Image** 架构的 Display P3 广色域胶片直出相机。

## 核心架构与特性

1. **统一线性 Display P3 + OKLab 色彩科学管线 (`Sources/GRFilmCore/`)**
   - `CIContext` 采用 `extendedLinearDisplayP3` + `.RGBAh` 16-bit 线性浮点工作空间，输出完整 **Display P3** 广色域无 Alpha HEIC 并保留全部 EXIF / TIFF / GPS 元数据。
   - **OKLab 感知均匀色彩解算**：亮度守恒指数白平衡、行和归一化 3×3 基底矩阵、C² 光滑余弦瓣三原色色相校准、软上限 DIR 耦合纯度、富士 Color Chrome 明度密度、严格单调幂次 S 影调曲线、C¹ 连续高光肩部压缩与恒定明度/色相的 OKLab 色域边界回缩（杜绝通道硬截断色块与色相漂移）。
   - 内置 **7 款基准预设**：`GR Positive`、`GR Negative`、`GR Hi-BW`、`Classic Chrome`、`Classic Neg.`、`Portra 400`、`Kodachrome 64`，支持单张实拍调色后一键保存为直出预设并导出标准 33³ `.cube`。

2. **遵循 Apple AVCam / AVCamFilter 最佳实践的采集与实时预览 (`iOSApp/`)**
   - **零 SwiftUI 帧刷开销**：实时取景采用传感器原生高效 Full-Range YUV (`420f`)，`AVCaptureVideoDataOutputSampleBufferDelegate` 直接推送至 `MetalPreviewRenderer`（与 `CIContext` 共享 `MTLCommandQueue`，通过 `CIRenderDestination` 在 Display P3 `MTKView` 渲染）。
   - **完整光学控制与生命周期**：`AVCaptureDevice.RotationCoordinator` 同步横竖屏旋转、`subjectAreaDidChangeNotification` 自动恢复连续对焦与测光、26/35/52mm 等效焦段切换、EV 曝光补偿、闪光灯、`AVCaptureEventInteraction` 物理音量键快门，以及前后台/弹窗自动暂停省电。
   - **标准静态拍照与单遍冲印**：按 `resolvedSettings.uniqueID` 隔离并行抓拍会话；明确区分 `HEIF`、`Apple ProRAW` 与纯 `Bayer RAW`（按机型真实硬件能力开放），一次解码同时输出无 Alpha HEIC 成片、正向 2048px 副底片与轻量缩略图。

3. **以画面亮度、色彩与常见拍摄参数为核心的前端交互**
   - **第一级主界面**：顶部集中常见拍摄参数（闪光灯、HEIF/ProRAW/RAW、九宫格、画质优先级），取景窗底部提供 26/35/52mm 焦段切换，快门上方直接提供 **亮度(EV) / 白点 / 黑点 / 高光 / 暗部 / 对比 / 色温 / 色调 / 饱和** 的 60fps 精密刻度滑轨直调（拖动时后台 `17³` LUT ~1ms 实时跟手，停顿自动升级 `33³`）。
   - **第二级预设抽屉**：点击顶部预设胶囊展开半屏 `PresetPickerSheet`（实时取景不中断），按品牌/自定义分组切换预设或一键保存当前现场调节为新直出预设。
   - **高性能相册与深度调色台**：`PhotoGalleryView` 异步降采样缓存与居中无级缩放；`PhotoLabEditorView` 支持深度三原色色相、分离色调、可选空间质感与 `.cube` 导出。

## 验证与运行

```bash
swift test
swift run grfilm-cli
```

使用 Xcode 打开 `GRFilmCamera.xcodeproj` 连接真机签名即可运行。
