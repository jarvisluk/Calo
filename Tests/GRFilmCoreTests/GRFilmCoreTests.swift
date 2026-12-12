#if canImport(Testing)
import Testing
import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import simd
@testable import GRFilmCore

@Suite("GRFilmCore 广色域 OKLab 色彩科学与直出渲染管线测试")
struct GRFilmCoreTests {

    @Test("行和归一化 3x3 色彩矩阵严格保持中性灰不偏色")
    func rowNormalizedMatrixPreservesNeutralGray() {
        for preset in BuiltinPresets.all {
            let gray = SIMD3<Float>(0.5, 0.5, 0.5)
            let out = preset.recipe.colorMatrix.apply(to: gray)
            #expect(abs(out.x - 0.5) < 1e-5)
            #expect(abs(out.y - 0.5) < 1e-5)
            #expect(abs(out.z - 0.5) < 1e-5)
        }
    }

    @Test("OKLab 三原色色相偏移保持中性灰零偏色且跨二次色平滑无跳变")
    func oklabHueShiftPreservesNeutralAndIsSmooth() {
        var recipe = FilmRecipe.neutral
        recipe.redHueShift = 0.7
        recipe.greenHueShift = -0.6
        recipe.blueHueShift = 0.8

        let gray = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(0.5, 0.5, 0.5), recipe: recipe)
        #expect(abs(gray.x - gray.y) < 1e-4)
        #expect(abs(gray.y - gray.z) < 1e-4)

        // 扫描绿->黄渐变，检查最大相邻阶跃平滑无 C¹ 撕裂
        var greenRecipe = FilmRecipe.neutral
        greenRecipe.greenHueShift = 0.6
        var prev = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(0.45, 0.60, 0.15), recipe: greenRecipe)
        for step in 1...10 {
            let r = 0.45 + Float(step) * 0.03
            let cur = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(r, 0.60, 0.15), recipe: greenRecipe)
            let diff = simd_length(cur - prev)
            #expect(diff < 0.055, "色相过渡出现异常跳变: \(diff)")
            prev = cur
        }
    }

    @Test("高光肩部保护严格单调压缩且绝不反向拉亮高光")
    func highlightRollOffIsStrictlyCompressiveAndMonotonic() {
        var recipe = FilmRecipe.neutral
        recipe.highlightRollOff = 0.6

        var prev: Float = -1.0
        for i in 0...50 {
            let v = Float(i) / 50.0
            let out = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(repeating: v), recipe: recipe).x
            #expect(out >= prev - 1e-5, "高光曲线非单调")
            #expect(out <= v + 1e-4, "高光保护反向拉亮输入 v=\(v) -> out=\(out)")
            prev = out
        }
    }

    @Test("极端合法滑块组合下影调曲线仍严格单调且不将暗部平切死黑")
    func toneCurveMonotonicUnderExtremeSliders() {
        var prev: Float = -1.0
        for i in 0...100 {
            let x = Float(i) / 100.0
            let y = CubeLUTGenerator.applyMonotonicToneCurve(
                x,
                contrast: 0.85,
                shadowToe: 0.50,
                blackFloorLift: -0.04
            )
            #expect(y >= prev - 1e-6)
            if i == 5 {
                #expect(y > 0.005, "5% 暗部不应被压死归零: \(y)")
            }
            prev = y
        }
    }

    @Test("全部 7 款内置预设满足灰阶单调性、清亮白场、负片 D_min 与黑白一致性")
    func allBuiltinPresetsPassImagingInvariants() {
        for preset in BuiltinPresets.all {
            var prevL: Float = -1.0
            for i in 0...50 {
                let v = Float(i) / 50.0
                let out = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(repeating: v), recipe: preset.recipe)
                let luma = 0.229 * out.x + 0.692 * out.y + 0.079 * out.z
                #expect(luma >= prevL - 1e-5, "\(preset.name) 灰阶非单调")
                prevL = luma
            }
            // 白场清亮不压成灰泥
            let white = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(repeating: 1.0), recipe: preset.recipe)
            let whiteLuma = 0.229 * white.x + 0.692 * white.y + 0.079 * white.z
            #expect(whiteLuma > 0.96, "\(preset.name) 白场过灰: \(whiteLuma)")
        }

        let negBlack = CubeLUTGenerator.evaluateColor(srgb: .zero, recipe: BuiltinPresets.ricohNegative.recipe)
        #expect(negBlack.y > 0.012 && negBlack.y < 0.030)

        let bwSample = CubeLUTGenerator.evaluateColor(
            srgb: SIMD3<Float>(0.75, 0.35, 0.20),
            recipe: BuiltinPresets.ricohMoriyamaBW.recipe
        )
        #expect(abs(bwSample.x - bwSample.y) < 1e-5)
        #expect(abs(bwSample.y - bwSample.z) < 1e-5)
    }

    @Test("端到端直出管线保留 Display P3 广色域、完整 EXIF 且不写入多余 Alpha 平面")
    func endToEndDevelopPreservesP3ExifAndOpaqueAlpha() throws {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let ctx = CGContext(
            data: nil, width: 128, height: 96, bitsPerComponent: 8, bytesPerRow: 128 * 4,
            space: p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        ctx.setFillColor(red: 0.20, green: 0.48, blue: 0.82, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 128, height: 48))
        ctx.setFillColor(red: 0.85, green: 0.65, blue: 0.50, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 48, width: 128, height: 48))
        let cg = ctx.makeImage()!

        let meta: [String: Any] = [
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifLensModel as String: "iPhone Air Main 26mm f/1.6"
            ],
            kCGImagePropertyTIFFDictionary as String: [
                kCGImagePropertyTIFFMake as String: "Apple"
            ]
        ]
        let inputData = try #require(FilmRenderPipeline.encodeCGImage(cg, utType: .jpeg, quality: 0.95, metadata: meta))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GRFilmPipeTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(storageDirectory: tempDir, lutDimension: 17)
        let pipeline = FilmRenderPipeline()
        let bundle = try #require(pipeline.developCapturedPhoto(
            rawOrCompressedData: inputData,
            isRAW: false,
            preset: BuiltinPresets.ricohPositive,
            store: store
        ))

        let outSrc = try #require(CGImageSourceCreateWithData(bundle.bakedData as CFData, nil))
        let outProps = try #require(CGImageSourceCopyPropertiesAtIndex(outSrc, 0, nil) as? [String: Any])
        #expect(outProps[kCGImagePropertyHasAlpha as String] == nil)
        #expect((outProps[kCGImagePropertyProfileName as String] as? String)?.contains("P3") == true)
        let exif = outProps[kCGImagePropertyExifDictionary as String] as? [String: Any]
        #expect((exif?[kCGImagePropertyExifLensModel as String] as? String) == "iPhone Air Main 26mm f/1.6")
        #expect(bundle.pixelSize.width == 128 && bundle.pixelSize.height == 96)
    }

    @Test("基于单张照片调色保存为自定义预设、重启持久化与线程安全渲染快照同步")
    func saveCustomPresetFromSinglePhotoAndReload() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GRFilmTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(storageDirectory: tempDir, lutDimension: 17)
        var customRecipe = BuiltinPresets.ricohPositive.recipe
        customRecipe.exposureEV = -0.10
        customRecipe.wbTemperatureShift = 0.12
        customRecipe.vignetteAmount = 0.15

        let saved = try store.saveUserPresetFromPhotoGrade(
            name: "东京街头直出 01",
            recipe: customRecipe,
            activateImmediatelyForSOOC: true
        )
        #expect(store.activePresetID == saved.id)
        #expect(store.currentRenderSnapshot().preset.id == saved.id)

        let reloaded = PresetStore(storageDirectory: tempDir, lutDimension: 17)
        #expect(reloaded.activePresetID == saved.id)
        #expect(reloaded.activePreset.recipe == customRecipe)
        #expect(reloaded.currentRenderSnapshot().preset.id == saved.id)
    }

    @Test("默认无预设起步，现场微调绝不弹回任何胶片预设且不会命中旧 LUT 缓存")
    func liveRecipeUpdateStaysOnNeutralAndInvalidatesCache() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GRFilmLiveTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(storageDirectory: tempDir, lutDimension: 17)
        #expect(store.activePresetID == BuiltinPresets.neutralID)
        #expect(store.liveRecipe == .neutral)
        #expect(!store.hasLiveRecipeModifications)

        let baseCube = store.cubeData(for: store.effectiveActivePreset)

        // 在默认「无预设」下调整参数，activePresetID 必须保持 neutralID，绝不能跳回 GR Positive！
        store.updateLiveRecipe {
            $0.contrast = 0.25
            $0.whitePoint = 0.12
        }
        #expect(store.activePresetID == BuiltinPresets.neutralID)
        #expect(store.hasLiveRecipeModifications)
        #expect(store.effectiveActivePreset.recipe.contrast == 0.25)

        let tweakedCube = store.cubeData(for: store.effectiveActivePreset)
        #expect(tweakedCube != baseCube, "现场微调后 cubeData 不应返回未修改的旧缓存")

        store.resetLiveRecipeToActivePreset()
        #expect(store.activePresetID == BuiltinPresets.neutralID)
        #expect(!store.hasLiveRecipeModifications)
        #expect(store.liveRecipe == .neutral)
    }

    @Test("白点与黑点锚点在全合法范围内严格单调且相互独立")
    func whitePointAndBlackPointAreMonotonicAndIndependent() {
        for wp: Float in [-0.25, -0.10, 0.0, 0.10, 0.25] {
            for bp: Float in [-0.12, -0.05, 0.0, 0.05, 0.12] {
                var prev: Float = -1.0
                for i in 0...50 {
                    let x = Float(i) / 50.0
                    let y = CubeLUTGenerator.applyMonotonicToneCurve(
                        x, contrast: 0.25, shadowToe: 0.15, whitePoint: wp, blackFloorLift: bp
                    )
                    #expect(y >= prev - 1e-6, "非单调: wp=\(wp), bp=\(bp), x=\(x)")
                    prev = y
                }
            }
        }

        // 正白点提亮高光且不抬黑，负白点压低纸白上限且不抬黑
        let hiBase = CubeLUTGenerator.applyMonotonicToneCurve(0.80, contrast: 0, shadowToe: 0, whitePoint: 0.0, blackFloorLift: 0)
        let hiUp   = CubeLUTGenerator.applyMonotonicToneCurve(0.80, contrast: 0, shadowToe: 0, whitePoint: 0.25, blackFloorLift: 0)
        let wDown  = CubeLUTGenerator.applyMonotonicToneCurve(1.00, contrast: 0, shadowToe: 0, whitePoint: -0.25, blackFloorLift: 0)
        let blkWp  = CubeLUTGenerator.applyMonotonicToneCurve(0.00, contrast: 0, shadowToe: 0, whitePoint: 0.25, blackFloorLift: 0)
        #expect(hiUp > hiBase + 0.05)
        #expect(wDown < 0.92 && wDown > 0.85)
        #expect(blkWp == 0.0)

        // 负黑点压深暗部但不拉低纯白，正黑点抬升黑场
        let shBase = CubeLUTGenerator.applyMonotonicToneCurve(0.12, contrast: 0, shadowToe: 0, whitePoint: 0, blackFloorLift: 0)
        let shDeep = CubeLUTGenerator.applyMonotonicToneCurve(0.12, contrast: 0, shadowToe: 0, whitePoint: 0, blackFloorLift: -0.12)
        let shLift = CubeLUTGenerator.applyMonotonicToneCurve(0.00, contrast: 0, shadowToe: 0, whitePoint: 0, blackFloorLift: 0.08)
        let wBp    = CubeLUTGenerator.applyMonotonicToneCurve(1.00, contrast: 0, shadowToe: 0, whitePoint: 0, blackFloorLift: -0.12)
        #expect(shDeep < shBase - 0.03)
        #expect(abs(shLift - 0.08) < 1e-4)
        #expect(wBp == 1.0)
    }

    @Test("双向高光调节（负压暗找回 / 正提亮通透）与 2D 色调分离色轮映射精度")
    func bidirectionalHighlightsAndSplitToneWheel() {
        var hiCompress = FilmRecipe.neutral
        hiCompress.highlightRollOff = 0.65 // UI 高光拉左（压暗找回）
        var hiLift = FilmRecipe.neutral
        hiLift.highlightRollOff = -0.65    // UI 高光拉右（提亮通透）

        let inHi = SIMD3<Float>(repeating: 0.80)
        let outDown = CubeLUTGenerator.evaluateColor(srgb: inHi, recipe: hiCompress).x
        let outUp   = CubeLUTGenerator.evaluateColor(srgb: inHi, recipe: hiLift).x
        #expect(outDown < 0.78, "高光压暗未生效: \(outDown)")
        #expect(outUp > 0.84, "高光提亮未生效: \(outUp)")

        // 验证高光提亮严格单调且不触碰纯黑
        var prev: Float = -1.0
        for i in 0...50 {
            let v = Float(i) / 50.0
            let y = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(repeating: v), recipe: hiLift).x
            #expect(y >= prev - 1e-5)
            prev = y
        }
        #expect(CubeLUTGenerator.evaluateColor(srgb: .zero, recipe: hiLift).x < 1e-4)

        // 验证 2D 色调分离色轮双向映射与亮度中性
        for deg in stride(from: Float(0), to: 360, by: 45) {
            let rad = deg * .pi / 180.0
            let pt = SIMD2<Float>(0.65 * cosf(rad), 0.65 * sinf(rad))
            let tint = SplitToneWheelMapper.rgbTint(fromWheelPoint: pt)
            // 亮度加权和严格接近 0
            let luma = 0.22897456 * tint.x + 0.69173852 * tint.y + 0.07928691 * tint.z
            #expect(abs(luma) < 1e-4, "色轮偏移破坏亮度中性: \(luma)")
            let back = SplitToneWheelMapper.wheelPoint(fromRGBTint: tint)
            #expect(abs(hypotf(back.x, back.y) - 0.65) < 0.02)
        }
    }
}
#endif
