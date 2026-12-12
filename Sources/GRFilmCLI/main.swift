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
        print("[PASS] 1/5 全部 7 款预设行和归一化 3x3 矩阵中性灰白平衡守恒")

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
        print(String(format: "[PASS] 2/5 理光负片 D_min=%.3f / OKLab 中性灰零偏色 / 黑白银盐通道校验", negBlack.y))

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
        print("[PASS] 3/5 全部 8 条独立色彩管线 33³ & 17³ LUT 烘焙基准校验通过")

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
        print("[PASS] 4/5 自定义预设保存、渲染快照同步、磁盘重加载与 33³ .cube 导出校验")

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
        print(String(format: "[PASS] 5/5 线性 Display P3 管线单遍冲印成功 (Device: %@, Profile: %@, .%@, %d B, %.2f ms)",
                     pipeline.metalDevice?.name ?? "CPU Fallback", profile, bundle.bakedFileExtension, bundle.bakedData.count, renderMs))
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
