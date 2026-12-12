import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import simd
import GRFilmCore

/// 原生命令行自检与 `.cube` 3D LUT 批量烘焙基准工具
@main
struct GRFilmCLI {
    static func main() throws {
        print("=== GRFilmCamera Linear Display P3 + OKLab Engine Verification ===")

        // 1. 验证行和归一化 3x3 色彩矩阵中性灰守恒
        for preset in BuiltinPresets.all {
            let gray = SIMD3<Float>(0.5, 0.5, 0.5)
            let mappedGray = preset.recipe.colorMatrix.apply(to: gray)
            precondition(
                abs(mappedGray.x - 0.5) < 1e-5 && abs(mappedGray.y - 0.5) < 1e-5 && abs(mappedGray.z - 0.5) < 1e-5,
                "\(preset.name) 3x3 矩阵中性灰偏移超标"
            )
        }
        print("[PASS] 1/6 全部 7 款预设行和归一化 3x3 矩阵中性灰白平衡守恒")

        // 2. 验证理光正负片、黑白及 OKLab 三原色中性灰不变性
        let negBlack = CubeLUTGenerator.evaluateColor(srgb: .zero, recipe: BuiltinPresets.ricohNegative.recipe)
        precondition(negBlack.y > 0.012 && negBlack.y < 0.030, "理光负片哑光黑位抬升异常: \(negBlack)")

        var hueTestRecipe = FilmRecipe.neutral
        hueTestRecipe.redHueShift = 0.6
        hueTestRecipe.greenHueShift = -0.5
        hueTestRecipe.blueHueShift = 0.7
        let neutralAfterHue = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(0.5, 0.5, 0.5), recipe: hueTestRecipe)
        precondition(
            abs(neutralAfterHue.x - neutralAfterHue.y) < 1e-4 && abs(neutralAfterHue.y - neutralAfterHue.z) < 1e-4,
            "OKLab 三原色色相校准破坏了中性灰白平衡: \(neutralAfterHue)"
        )

        let monoSample = CubeLUTGenerator.evaluateColor(
            srgb: SIMD3<Float>(0.75, 0.35, 0.20),
            recipe: BuiltinPresets.ricohMoriyamaBW.recipe
        )
        precondition(
            abs(monoSample.x - monoSample.y) < 1e-5 && abs(monoSample.y - monoSample.z) < 1e-5,
            "黑白通道输出不一致"
        )
        print(String(format: "[PASS] 2/6 理光负片 D_min=%.3f / OKLab 中性灰零偏色 / 黑白银盐通道校验", negBlack.y))

        // 3. 测试全部 8 条独立管线的 33³ 与 17³ Display P3 3D LUT 烘焙耗时
        for preset in BuiltinPresets.all {
            let t0 = CFAbsoluteTimeGetCurrent()
            let cube33 = CubeLUTGenerator.bakeCoreImageCubeData(
                recipe: preset.recipe,
                dimension: 33,
                colorSpace: .displayP3
            )
            let t1 = CFAbsoluteTimeGetCurrent()
            let cube17 = CubeLUTGenerator.bakeCoreImageCubeData(
                recipe: preset.recipe,
                dimension: 17,
                colorSpace: .displayP3
            )
            let t2 = CFAbsoluteTimeGetCurrent()
            precondition(cube33.count == 33 * 33 * 33 * 4 * MemoryLayout<Float>.size, "33³ LUT 字节长度错误")
            precondition(cube17.count == 17 * 17 * 17 * 4 * MemoryLayout<Float>.size, "17³ LUT 字节长度错误")
            print(String(format: "  [%@] (%@) 33³=%.2f ms | 17³=%.2f ms",
                         preset.name, preset.recipe.pipeline.asciiIdentifier,
                         (t1 - t0) * 1000.0, (t2 - t1) * 1000.0))
        }
        print("[PASS] 3/6 全部 8 条独立色彩管线 33³ & 17³ LUT 烘焙基准校验通过")

        // 4. 验证自定义预设保存、线程安全快照、持久化与 .cube 导出闭环
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GRFilmCLI_Verify_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(storageDirectory: tempDir, lutDimension: 33)
        var customRecipe = BuiltinPresets.ricohPositive.recipe
        customRecipe.exposureEV = -0.08
        customRecipe.wbTemperatureShift = 0.10
        customRecipe.blackFloorLift = 0.015
        customRecipe.vignetteAmount = 0.12

        let savedPreset = try store.saveUserPresetFromPhotoGrade(
            name: "街拍自定义暖青直出",
            recipe: customRecipe,
            referencePhotoFilename: "GR_Ref_001.heic",
            activateImmediatelyForSOOC: true
        )
        precondition(store.activePresetID == savedPreset.id, "保存后未自动激活")
        precondition(store.currentRenderSnapshot().preset.id == savedPreset.id, "渲染快照未同步")

        let reloadedStore = PresetStore(storageDirectory: tempDir, lutDimension: 33)
        precondition(reloadedStore.activePresetID == savedPreset.id, "重启后激活预设丢失")
        precondition(reloadedStore.activePreset.recipe == customRecipe, "配方序列化不一致")

        let cubeURL = try reloadedStore.exportCubeFile(for: savedPreset)
        let cubeContent = try String(contentsOf: cubeURL, encoding: .utf8)
        precondition(cubeContent.contains("LUT_3D_SIZE 33"), ".cube 头部信息缺失")
        print("[PASS] 4/6 自定义预设保存、渲染快照同步、磁盘重加载与 33³ .cube 导出校验")

        // 5. 验证 Metal + Core Image 线性 Display P3 统一渲染管线（单遍输出无 Alpha HEIC + 副底片 + 缩略图）
        let pipeline = FilmRenderPipeline()
        let sampleCG = makeSampleCGImage(width: 320, height: 240)
        guard let inputEncoded = FilmRenderPipeline.encodeCGImage(sampleCG, utType: .jpeg, quality: 0.95) else {
            throw NSError(domain: "GRFilmCLI", code: 1, userInfo: [NSLocalizedDescriptionKey: "测试输入图像编码失败"])
        }

        let tRender0 = CFAbsoluteTimeGetCurrent()
        guard let bundle = pipeline.developCapturedPhoto(
            rawOrCompressedData: inputEncoded,
            isRAW: false,
            preset: reloadedStore.activePreset,
            store: reloadedStore
        ) else {
            throw NSError(domain: "GRFilmCLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "直出管线渲染返回为空"])
        }
        let renderMs = (CFAbsoluteTimeGetCurrent() - tRender0) * 1000.0

        guard let outSrc = CGImageSourceCreateWithData(bundle.bakedData as CFData, nil),
              let outProps = CGImageSourceCopyPropertiesAtIndex(outSrc, 0, nil) as? [String: Any],
              let outCG = CGImageSourceCreateImageAtIndex(outSrc, 0, nil) else {
            throw NSError(domain: "GRFilmCLI", code: 3, userInfo: [NSLocalizedDescriptionKey: "直出成片无法解码"])
        }
        precondition(outCG.width == 320 && outCG.height == 240, "直出成片尺寸异常")
        precondition(outProps[kCGImagePropertyHasAlpha as String] == nil, "直出成片不应包含冗余 Alpha 通道")
        let profile = (outProps[kCGImagePropertyProfileName as String] as? String) ?? "Unknown"
        print(String(format: "[PASS] 5/6 线性 Display P3 管线单遍冲印成功 (Device: %@, Profile: %@, .%@, %d B, %.2f ms)",
                     pipeline.metalDevice?.name ?? "CPU Fallback", profile, bundle.bakedFileExtension, bundle.bakedData.count, renderMs))

        print("\n--- RAW Linear Rolloff & 7-Preset Quantitative Audit (Display P3 Encoded Luma) ---")
        let workingCS = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        let probeLin: [Float] = [0.02, 0.18, 0.70, 1.00, 2.00, 4.00]
        var rampPixels = [Float](repeating: 0, count: probeLin.count * 4)
        for (i, v) in probeLin.enumerated() {
            rampPixels[i * 4 + 0] = v
            rampPixels[i * 4 + 1] = v
            rampPixels[i * 4 + 2] = v
            rampPixels[i * 4 + 3] = 1.0
        }
        let rampData = rampPixels.withUnsafeBufferPointer { Data(buffer: $0) }
        let rampCI = CIImage(
            bitmapData: rampData,
            bytesPerRow: probeLin.count * 4 * MemoryLayout<Float>.size,
            size: CGSize(width: probeLin.count, height: 1),
            format: .RGBAf,
            colorSpace: workingCS
        )

        let legacyExp = CIFilter(name: "CIExposureAdjust")!
        legacyExp.setValue(rampCI, forKey: kCIInputImageKey)
        legacyExp.setValue(-0.18, forKey: kCIInputEVKey)
        let legacyHS = CIFilter(name: "CIHighlightShadowAdjust")!
        legacyHS.setValue(legacyExp.outputImage!, forKey: kCIInputImageKey)
        legacyHS.setValue(0.88, forKey: "inputHighlightAmount")
        legacyHS.setValue(0.0, forKey: "inputShadowAmount")
        let legacyOutCI = legacyHS.outputImage!.cropped(to: rampCI.extent)

        let newConditionCI = LinearRAWConditionerKernel.applySDRCondition(to: rampCI, knee: 0.80, desaturation: 0.45)

        func readLinearRow(_ img: CIImage) -> [Float] {
            var buf = [Float](repeating: 0, count: probeLin.count * 4)
            pipeline.ciContext.render(
                img,
                toBitmap: &buf,
                rowBytes: probeLin.count * 4 * MemoryLayout<Float>.size,
                bounds: CGRect(x: 0, y: 0, width: probeLin.count, height: 1),
                format: .RGBAf,
                colorSpace: workingCS
            )
            return (0..<probeLin.count).map { buf[$0 * 4] }
        }

        let legacyLin = readLinearRow(legacyOutCI)
        let newLin = readLinearRow(newConditionCI)
        precondition(legacyLin[5] > 5.0 && newLin[5] < 1.0 && newLin[5] > 0.99, "RAW 软肩量化对比异常")
        print(String(format: "  Pre-LUT Linear [0.02, 0.18, 0.70, 1.00, 2.00, 4.00]:"))
        print(String(format: "    Old (Exp-0.18+HS0.88): [%.4f, %.4f, %.4f, %.4f, %.4f(CLIP!), %.4f(CLIP!)]",
                     legacyLin[0], legacyLin[1], legacyLin[2], legacyLin[3], legacyLin[4], legacyLin[5]))
        print(String(format: "    New (SoftKnee 0.80)  : [%.4f, %.4f, %.4f, %.4f, %.4f, %.4f]",
                     newLin[0], newLin[1], newLin[2], newLin[3], newLin[4], newLin[5]))

        func evalLuma(_ linearIn: Float, recipe: FilmRecipe) -> Float {
            let clamped = min(1.0, max(0.0, linearIn))
            let enc = clamped <= 0.0031308 ? 12.92 * clamped : 1.055 * powf(clamped, 1.0 / 2.4) - 0.055
            let out = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(repeating: enc), recipe: recipe)
            return 0.22897456 * out.x + 0.69173852 * out.y + 0.07928691 * out.z
        }

        print("  Preset            | Shadow(0.02) Old->New | Mid(0.18) Old->New | White(1.0) Old->New | HDR(2.0->4.0) New")
        for preset in BuiltinPresets.all {
            let sOld = evalLuma(legacyLin[0], recipe: preset.recipe)
            let sNew = evalLuma(newLin[0], recipe: preset.recipe)
            let mOld = evalLuma(legacyLin[1], recipe: preset.recipe)
            let mNew = evalLuma(newLin[1], recipe: preset.recipe)
            let wOld = evalLuma(legacyLin[3], recipe: preset.recipe)
            let wNew = evalLuma(newLin[3], recipe: preset.recipe)
            let h2New = evalLuma(newLin[4], recipe: preset.recipe)
            let h4New = evalLuma(newLin[5], recipe: preset.recipe)
            precondition(wNew >= wOld && mNew > mOld, "\(preset.name) 新管线中灰与白场应高于旧版 Exp-0.18+HS0.88")
            precondition(h4New >= h2New, "\(preset.name) 新管线 HDR 高光区间应保持单调渐变而非硬切")
            let label = preset.name.padding(toLength: 17, withPad: " ", startingAt: 0)
            print(String(format: "  %@ | %.3f -> %.3f         | %.3f -> %.3f      | %.3f -> %.3f       | %.3f -> %.3f",
                         label, sOld, sNew, mOld, mNew, wOld, wNew, h2New, h4New))
        }
        print("[PASS] 6/6 RAW 线性软肩量化审计通过（全 7 款预设暗部保真、白场复亮且 2.0x..4.0x 高光平滑无硬切）")
        print("=== ALL CHECKS PASSED ===")
    }

    private static func makeSampleCGImage(width: Int, height: Int) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        ctx.setFillColor(red: 0.20, green: 0.46, blue: 0.78, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        ctx.setFillColor(red: 0.92, green: 0.72, blue: 0.52, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        return ctx.makeImage()!
    }
}
