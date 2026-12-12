# 理光 GR、富士、柯达色彩处理管线与开源逆向调研

本文档汇总了 `GRFilmCamera` MVP 色彩引擎所依据的固件逆向结论、开源物理胶片项目与 iOS 原生实现映射。

## 1. 理光 GR（Ricoh GR II / GR III）色彩管线逆向结论

### 1.1 GR II 固件逆向：Positive Film (`POSI`, `style_id=9`) 并非简单 RGB LUT
社区研究者通过对 GR II 固件（NAND Dump + IDA 反汇编）并与桌面端 Ricoh Digital Camera Utility (DCU) 交叉校验，还原了理光正片模式的真实内部管线：

```text
16-bit RGB
  → 基础 Ricoh ISP 色彩响应映射 (Base Color Mapping)
  → 亮度提取 (Luma Extraction)
  → 三次多项式对比度曲线: y = c0 + c1·x + c2·x² + c3·x³
  → 亮度归一化与 RGB 重建 (Luma Normalization & RGB Reconstruction)
  → 亮度耦合饱和度: S = base_sat × f(L)  (base_sat ≈ 0.939，中间调显著增益，高光与暗部快速滚降)
  → 多项式锐化与多项式暗角 (Polynomial Sharpness & Vignetting)
```

- **核心启发**：单纯在 Lightroom 拉线性对比度和全局饱和度，无法复现理光正片“中间调浓郁通透、暗部迅速收敛但不死黑、高光不刺眼”的特征，因为理光的核心变换是 **Luma-coupled（亮度驱动耦合）** 的。

### 1.2 `bonyback1/sony-pmca-ricoh-mod`：GR III 硬件 ISP 寄存器级拆解
该项目将理光 GR III 的正片（Positive Film）、负片（Negative Film）、高对比黑白（Hi-BW）与森山大道风格拆解为三段耦合管线：
1. **Pre-ISP 白平衡偏移（LB / CC）**：在进入色调曲线前先注入琥珀/蓝（LB）与绿/洋红（CC）偏移，奠定胶片冷暖基底。
2. **带曝光补偿烘焙的非线性 Gamma 曲线**：
   - **正片（Positive Film）**：烘焙 `-0.33 EV` 欠曝压制高光溢出，强化中间调密度。
   - **负片（Negative Film）**：烘焙 `+0.33 EV` 提亮宽容度，并将黑位（Black Floor）抬升约 `3.5%`（约 `36 / 1024`），配合柔和的高光滚降（Highlight Roll-off），形成哑光相纸质感。
3. **行和归一化的 3×3 色彩矩阵（Row-Sum Normalized 3×3 RGB Matrix）**：保持中性灰白平衡不漂移（每行之和为 `1.0`），同时交叉耦合通道，生成标志性的 **“冷青暗部 + 暖琥珀高光 + 青蓝天空 + 黄绿植被”**。

## 2. 富士（Fujifilm）胶片模拟逆向与色彩矩阵研究

### 2.1 `rjcalow/Fujifilm-xpro1-CC-patch`：固件级 Classic Chrome 移植
通过对 X-Pro1 / X-E2 固件模块（Module `0x44` RAW 转换与色彩模式表）的逆向分析，确认了富士机内胶片模拟由两个解耦表驱动：
- **独立色度矩阵（Chroma Matrix）**：例如 `Classic Chrome` 对红色色度的压制远强于标准 `Provia`（约为 Provia 红色饱和响应的 `0.63~0.87` 倍），并将蓝通道向青灰偏移，营造纪实杂志感。
- **色调曲线族（Tone Curve Family）**：硬朗的暗部下潜与平滑的高光肩部独立于色度矩阵选择。
- **Color Chrome Effect（色彩强化）**：针对高饱和红/橙/蓝区域适度压暗亮度（Luma Darkening on High Chroma），避免数码高饱和溢出成“荧光色块”，模拟反转片/相纸的高色彩密度。

### 2.2 `shenmintao/V-Log-Alchemy` & `Raw-Alchemy`
通过 ACES AP0（线性空间）到富士 `F-Gamut` / `F-Log2C` 的精确逆向 IDT 矩阵变换，验证了跨传感器复现富士 `Classic Chrome`、`Classic Neg.`、`Reala Ace` 的核心前提：**必须先在线性色彩空间对齐色彩矩阵，再进入非线性色调映射**。

## 3. 柯达（Kodak）物理乳剂与印相模拟研究

### 3.1 `andreavolpato/spektrafilm`（原 `agx-emulsion`）与 `SpektraLab` / `SpektraCam`
基于柯达（Portra 400、Gold 200、Vision3）官方分光感光度与密度手册构建的开源物理管线，核心机制包括：
1. **对数曝光 H&D 密度特征曲线（Log-Exposure to CMY Density）**：在 `log10(exposure + eps)` 空间进行 S 型趾部（Toe）与肩部（Shoulder）压缩，再模拟 RA4 相纸印相（如 Kodak Endura / Fujifilm Crystal Archive）的二次非线性反演与放大机 Y/M 滤色片微调。
2. **DIR 耦合剂层间效应（Developer Inhibitor Release Couplers）**：某一乳剂层显影密度高时会释放抑制剂抑制相邻通道密度，从而在不拉爆灰阶对比度的前提下提升色彩纯度（Interlayer Purity）。
3. **物理红光光晕（Halation）**：强高光穿透三层感光乳剂到达片基后反射散射，处于最底层的**红光感光层**受影响最显著（典型比例约 `Red 3% : Green 0.3% : Blue 0.1%` 的高斯散射叠加）。
4. **多层染料云颗粒（Dye-Cloud Grain）**：颗粒强度并非全图均匀白噪声，而是随亮度/密度呈钟形分布（中间调与暗部过渡区最明显，极亮高光与纯黑处收敛）。

## 4. `GRFilmCamera` MVP 的原生管线落地

为了在 iPhone 上兼顾 **60fps 零延迟实时取景** 与 **单张调色一键保存直出预设**：

1. **色彩烘焙层（33³ 3D LUT + Metal 空间特效）**：
   - 将参数模型中的 `Pre-ISP EV & WB (LB/CC)` → `行归一化 3×3 矩阵 + DIR 层间纯度` → `Color Chrome 高饱和压暗` → `Luma 三次多项式 / H&D S 曲线 + 哑光黑位抬升` → `Luma 驱动饱和度 f(L)` → `冷暖分离色调` 实时烘焙为 `33×33×33` 浮点 3D LUT（Swift SIMD 仅需 `< 2 ms`，并支持一键导出标准 `.cube` 文件）。
   - 将无法放入 1D/3D 点变换的空间光学效应——**红光片基散射 Halation**、**密度耦合胶片颗粒 Grain**、**多项式暗角 Vignette**——通过 GPU Metal / Core Image 着色器在 `CVMetalTextureCache` / `CIContext(mtlDevice:)` 上零拷贝执行。
2. **单张调色 -> 直出预设闭环**：
   - 每次快门按下时保留一份干净的传感器基准缓冲（RAW 线性解码帧或未套滤镜主图）。
   - 用户基于刚拍的照片在 **调色台（Photo Lab）** 调整任意参数并点击“保存为直出预设”，系统即持久化 JSON 配方 + 33³ LUT，并将其绑定为相机当前激活预设，后续取景器与快门成片全部按该预设直出。
3. **为什么核心渲染用纯原生 Swift + Metal 而不是 Rust / Go**：
   - iOS 相机每帧 `CVPixelBuffer` 位于统一内存的 IOSurface 中，`Metal` 与 `Core Image` 可通过 `CVMetalTextureCache` 零拷贝直接由 Apple GPU 并行处理；若经 FFI 传入 Go（带 GC 运行时停顿）或 CPU 端 Rust，会引入昂贵的像素缓冲拷贝且吞吐远低于 GPU Shader。
   - Swift 6 的 `SIMD`（`simd_float3` / `simd_float3x3`）计算 `33³ = 35,937` 个 LUT 节点耗时不到 `2 ms`，完全无需外部 FFI 即可获得原生极速响应。
