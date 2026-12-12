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

## 4. `GRFilmCamera` 多流派独立管线落地（色彩科学 + 空间光学双层解耦）

为了在 iPhone 上兼顾 **60fps 零延迟实时取景**、**不同品牌真正的管线级差异** 与 **单张调色一键保存直出预设**，`GRFilmCore` 通过 `FilmColorPipeline` 为每个流派实现了各自独立的数学色彩管线与 GPU 空间光学管线（不再把所有预设塞进同一套均质参数公式）：

1. **8 条独立色彩科学管线（`Sources/GRFilmCore/Rendering/Pipelines/`，全部采用 Fritsch-Carlson PCHIP 保单调三次样条插值实测数据表，SIMD 实时烘焙为 33³ Display P3 3D LUT 并导出 `.cube`）**：
   - **`standard`（标准原色）**：未调节时零损耗跳过 LUT 直通原图；微调时走现代线性 Display P3 + OKLab 感知均匀管线。
   - **`ricohPositive`（理光 GR 正片 ISP）**：采用 `bonyback1/sony-pmca-ricoh-mod`（Apache-2.0，`GR3-P-V3 Plady.cube`）实测分解的 **17 节点中性亮度表** 与 **11 节点亮度耦合饱和度实测包络 `f(L)`**（暗部收敛 `0.74×`、中亮部饱满 `1.12~1.24×`），按理光 GR ISP 顺序执行 `亮度提取 → 实测 PCHIP 曲线 → 亮度归一化 RGB 重建 → 后置 3×3 矩阵`。
   - **`ricohNegative`（理光 GR 负片 ISP）**：采用 `GR3-N-V3 Plady.cube` 实测分解的 **17 节点宽容度亮度表** 与 **11 节点亮部递减饱和度包络**（`0.89× → 0.78× → 0.64×`），结合 `D_min` 哑光相纸黑位底座与模拟彩度软上限。
   - **`ricohHiBW`（理光高反差黑白）**：采用 `sony-pmca-ricoh-mod`（`dpreview_gr3_reference.json`）实测 DPReview GR III ColorChecker 8 节点高反差黑白灰阶表（`richtone-mono`: `52→4, 85→18, 122→70, 160→155, 200→220, 243→254`）+ 线性红橙光学色镜卷积，跳过全部彩色 OKLab 阶段。
   - **`fujiClassicChrome`（富士 Classic Chrome）**：完整复现 `rjcalow/Fujifilm-xpro1-CC-patch` 从富士 X-E2 固件（`FWUP0004.DAT`）提取的三段硬件管线：**线性前置相对 3×3 矩阵 (`M3_CC · M3_PROVIA⁻¹`)** → **Curve #38 相对 PROVIA #1 的 25 节点硬件影调表 (`CC38 ∘ PROVIA1⁻¹`)** → **YCbCr 空间相对 2×2 色度矩阵 (`Cr×0.795, Cb×0.684 - 0.043·Cr`)** + Color Chrome FX Blue。
   - **`fujiClassicNeg`（富士 Classic Neg.）**：以 **Fujifilm Superia X-TRA 400（AF3-070E）** 33 节点实测三通道 H&D 密度表 + **Fujifilm Crystal Archive Type II RA-4 相纸** 33 节点实测表与真实分光吸收矩阵（按相纸 `710/550/480 nm` 感光峰值积分）为物理印相基底，叠加 Classic Neg. 二维明度×色相扭转（暗绿冷翠、中红暖铜、亮肤通透）。
   - **`kodakPortraRA4`（柯达 C-41 负片 + RA-4 印相）**：采用 **Kodak Portra 400（E-4050，Status M）** 33 节点实测 H&D 表 → CMY 密度域 DIR 层间抑制 → 按 **Kodak Portra Endura RA-4（E-4021）** 实测感光峰值（`705/550/475 nm`）积分的负片→相纸光学吸收矩阵 → Endura 33 节点实测 H&D 表 → Endura 观片染料 Beer-Lambert 反射率。
   - **`kodakKodachromeK14`（柯达 K-14 外耦反转片）**：采用 **Kodak Kodachrome 64（E-88，Status A）** 33 节点实测直正反转 H&D 剩余染料曲线（`Dmax = 2.909 / 2.802 / 2.258`）→ 实测 K-14 外耦 CMY 染料光学吸收矩阵 Beer-Lambert 透射率（`10^(-M_K64 · D)`）。

> **实测数据来源与许可说明**：
> - Kodak Portra 400 (E-4050)、Kodak Portra Endura (E-4021)、Kodak Kodachrome 64 (E-88)、Fujifilm Superia X-TRA 400 (AF3-070E) 与 Fujifilm Crystal Archive Type II 实测特性曲线与染料光谱吸收数据取自官方技术手册数字化剖面，经 Andrea Volpato [`spektrafilm`](https://github.com/andreavolpato/spektrafilm) 项目处理（Profile Data: CC BY-SA 4.0），本仓库将其重采样为 33 节点 PCHIP 表并积分提取 Display P3 / RA-4 相纸光学吸收矩阵，完整标注出处见 `Sources/GRFilmCore/Rendering/Pipelines/EmpiricalFilmData.swift`。
> - Ricoh GR III 正/负/高反差黑白实测曲线取自 [`bonyback1/sony-pmca-ricoh-mod`](https://github.com/bonyback1/sony-pmca-ricoh-mod)（Apache-2.0）。
> - Fujifilm X-E2 Classic Chrome 固件表取自 [`rjcalow/Fujifilm-xpro1-CC-patch`](https://github.com/rjcalow/Fujifilm-xpro1-CC-patch)（`cc_port_data.json`）。
2. **流派专属 GPU 空间光学管线（`SpatialOpticalPipeline.swift`，零拷贝 Core Image / Metal 图）**：
   - **固有微反差与片基光泽**：GR Positive 28mm 锐利微反差、GR Negative 极高光柔润空气感、GR Hi-BW 森山银盐边缘咬合力、Fuji 纪实柔和清晰度、Portra 400 双核红光片基极高光散射、Kodachrome 64 极细高解析幻灯片锐度。
   - **物理颗粒与防光晕分流**：Hi-BW 严格使用**无色银盐高光光晕与双尺度团簇银盐颗粒**（彻底杜绝黑白画面出现红晕或彩噪）；Portra 400 采用**双半径红/暖橙片基光晕与高斯柔化 C-41 染料云颗粒**；Kodachrome 64 采用**碳黑 Remjet 紧致高光边缘与极细微粒**；富士采用**双八度有机 Film Grain Effect**；镜头暗角按 28mm / 35mm / Fujinon 光学衰减曲线区分。
3. **单张调色 -> 直出预设闭环**：
   - 每次快门按下时保留一份干净的传感器基准缓冲（RAW 线性解码帧或未套滤镜主图）。
   - 用户基于刚拍的照片在 **调色台（Photo Lab）** 不仅可调整参数，还可以直接切换底层的 `FilmColorPipeline` 色彩/空间光学管线并一键保存为直出预设，完整写入 JSON 配方、EXIF `Engine` 字段与 `.cube` 头部注释。
4. **为什么核心渲染用纯原生 Swift + Metal 而不是 Rust / Go**：
   - iOS 相机每帧 `CVPixelBuffer` 位于统一内存的 IOSurface 中，`Metal` 与 `Core Image` 可通过 `CVMetalTextureCache` 零拷贝直接由 Apple GPU 并行处理；若经 FFI 传入 Go（带 GC 运行时停顿）或 CPU 端 Rust，会引入昂贵的像素缓冲拷贝且吞吐远低于 GPU Shader。
   - Swift 6 的 `SIMD`（`simd_float3` / `simd_float3x3`）计算 `33³ = 35,937` 个 LUT 节点在 Release 模式下仅需数毫秒，完全无需外部 FFI 即可获得原生极速响应。

---

## 6. 线性 RAW 单遍 EDR 解码、Pre-LUT 软肩调理与光学 HDR 白心保护

### 6.1 实测审计发现的旧版 RAW 管线缺陷
在 `extendedLinearDisplayP3` (`RGBAf`) 下对旧版 `decodeRAWImage` 执行 Core Image 实测审计后发现四项可量化问题：
1. **`CIRAWFilter.boostShadowAmount = 0.0` 误设压黑暗部**：Apple SDK `CIRAWFilter.h` 明确规定 `boostShadowAmount` 范围 `0...2`，`1.0` 为中性、`< 1.0` 会主动压黑暗部；旧版在 Bayer RAW 设为 `0.0` 且叠加 `exposure = -0.18`，导致暗部与中灰被双重压沉。
2. **`CIHighlightShadowAdjust(0.88 / 0.85)` 反向放大 `> 1.0` 线性高光并偏色**：在 `extendedLinearDisplayP3` 中，`highlightAmount = 0.88` 不仅压暗 `[0.35, 0.90]` 常规亮部与偏移饱和肤色/蓝天色相（如亮肤色 `(0.85, 0.58, 0.42)` 的 B 通道被压至 `0.387`），还会将 `> 1.0` 传感器高光呈多项式放大（`2.0 → 2.337`、`4.0 → 6.852`、`6.0 → 14.532`），进入 `[0, 1]` 3D LUT 后立即硬切。
3. **双遍 DNG 解码与 ProRAW LTM 错位**：旧版在开启 HDR 时实例化两次 `CIRAWFilter`，且 ProRAW SDR (`0.65`) 与 HDR (`0.55`) 的 `localToneMapAmount` 不一致，使 `HDRReconstructProcessorKernel` 在常规亮部引入伪高光比率。
4. **重复锐化与 `CubeLUTGenerator` `postMax > 1.0` 阶跃**：旧版开启 `CIRAWFilter.sharpnessAmount = 0.15` 且未归零 `contrastAmount` / `detailAmount`，与 `SpatialOpticalPipeline` 发生双重锐化；同时 `applyLinearHighlightProtection` 在 `postMax > 1.0` 处存在从 `1.0` 跌落至 `0.963` 的非连续跳变。

### 6.2 升级方案与实测收益
- **单遍 RAW EDR 解码 (`RAWDecodeProfile` + `decodeRAWBranches`)**：全格式归零 `sharpnessAmount / contrastAmount / detailAmount`，修复 `boostShadowAmount = 1.0`，按 EXIF ISO 对数曲线自适应 Bayer 彩噪抑制（ISO 100 `0.22` → ISO 3200+ `0.72`），固定 `extendedDynamicRangeAmount >= 1.0` 仅解码一次 DNG 并同时分叉 SDR 与 HDR，确保 ProRAW LTM 在双路严格一致；新增 `.cleanFilmic`（默认流派自适应洁净胶片解码）与 `.pureLinear`（零苹果全局/局部曲线的纯净线性底片模式）。
- **Pre-LUT Metal/CPU 线性调理核 (`LinearRAWConditionerKernel`)**：
  1. `< 0` 超 Display P3 色域沿等亮度射线软回缩至色域边界；
  2. `[0.0, knee]`（默认 `0.80` 线性 ≈ `0.906` Display P3）100% 比特级直通，零暗部/肤色污染；
  3. `> knee` 采用 $C^2$ 连续峰值守恒软肩 $M' = t_0 + h \cdot \frac{u}{(1 + u^{1.5})^{2/3}}$ 与过驱胶片白心去饱和，将 `1.0...6.0+` 传感器宽容度平顺带入 3D LUT（`1.0 → 0.9260` 线性 / `0.967` P3，`2.0 → 0.9914`，`4.0 → 0.9979`）；同时替换 `HDRPipelineHelper.toneMapToSDR` 的旧版回退路径。
- **HDR 光学白心去饱和 (`HDRReconstructProcessorKernel`)**：在 `reconstructOpticalHDR` 与 `reconstructSyntheticHDR`（Metal GPU 与 CPU 回退同步）中，对 `peak > 1.0` 的 XDR 高光核心按 `0.42 * over / (over + 1.25)` 柔向发光白心收敛，消除高 headroom 荧光过饱和，同时保证 `<= 1.0` SDR 与黑白单色零改动。
- **OKLab 肤色保护 (`CubeLUTGenerator.skinToneProtectionWeight` & `FujifilmPipelines`)**：对 OKLab 自然肤色区间（`h ≈ +40°~+65°`、中低彩度 `C ∈ [0.02, 0.15]`）施加色相偏移与 `colorChromeDensity` 阻尼保护，保持人像面色通透自然而不削弱中性灰或高饱和红/蓝的表现力。
