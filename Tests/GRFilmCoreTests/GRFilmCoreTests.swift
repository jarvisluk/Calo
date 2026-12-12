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

    @Test("变焦超分采样策略在 48MP/12MP、1×/1.5×/2×、开关切换、暗光回退与 Bayer RAW 下全部准确")
    func zoomSuperSamplingPlanCoversAllHardwareAndFormatCases() throws {
        // 1. 1× 原生广角
        let p1x = ZoomSuperSamplingPlan.resolve(
            requestedZoomFactor: 1.0, superSamplingEnabled: true, outputMode: .supersampled12MP,
            formatMode: .heif, qualityMode: .balanced,
            supports48MP: true, supportsHardware2xNative: true, supportsMetalFX: true
        )
        #expect(p1x.hardwareZoomFactor == 1.0)
        #expect(p1x.softwareCropFactor == 1.0)
        #expect(p1x.captureTier == .standard12MP)
        #expect(p1x.postProcess == .none)

        // 2. 48MP 机型 + 1.5× + 超采开（默认超采 12MP）
        let p15xSuper = ZoomSuperSamplingPlan.resolve(
            requestedZoomFactor: 1.5, superSamplingEnabled: true, outputMode: .supersampled12MP,
            formatMode: .heif, qualityMode: .balanced,
            supports48MP: true, supportsHardware2xNative: true, supportsMetalFX: true, currentISO: 200
        )
        #expect(p15xSuper.hardwareZoomFactor == 1.0)
        #expect(p15xSuper.softwareCropFactor == 1.5)
        #expect(p15xSuper.captureTier == .full48MP)
        #expect(p15xSuper.postProcess == .cropAndSupersample(factor: 1.5, targetLongEdge: 4032.0, allowMetalFXFallback: true))

        // 3. 48MP 机型 + 1.5× + 保留高像素裁切（21.7MP）
        let p15xHighRes = ZoomSuperSamplingPlan.resolve(
            requestedZoomFactor: 1.5, superSamplingEnabled: true, outputMode: .highResCrop,
            formatMode: .proRAW, qualityMode: .quality,
            supports48MP: true, supportsHardware2xNative: true, supportsMetalFX: true, currentISO: 400
        )
        #expect(p15xHighRes.hardwareZoomFactor == 1.0)
        #expect(p15xHighRes.captureTier == .full48MP)
        #expect(p15xHighRes.postProcess == .cropOnly(factor: 1.5))

        // 4. 48MP 机型 + 1.5× + 暗光高 ISO 自动回退 12MP，且硬件倍率保持 1.0 不引起取景跳变
        let p15xLowLight = ZoomSuperSamplingPlan.resolve(
            requestedZoomFactor: 1.5, superSamplingEnabled: true, outputMode: .supersampled12MP,
            formatMode: .heif, qualityMode: .balanced,
            supports48MP: true, supportsHardware2xNative: true, supportsMetalFX: true, currentISO: 3200
        )
        #expect(p15xLowLight.hardwareZoomFactor == 1.0)
        #expect(p15xLowLight.softwareCropFactor == 1.5)
        #expect(p15xLowLight.captureTier == .standard12MP)
        #expect(p15xLowLight.postProcess == .cropAndUpscale(factor: 1.5, useMetalFX: true))

        // 5. 48MP 机型 + 2× 命中硬件原生 Secondary Native 12MP
        let p2xNative = ZoomSuperSamplingPlan.resolve(
            requestedZoomFactor: 2.0, superSamplingEnabled: true, outputMode: .supersampled12MP,
            formatMode: .heif, qualityMode: .balanced,
            supports48MP: true, supportsHardware2xNative: true, supportsMetalFX: true
        )
        #expect(p2xNative.hardwareZoomFactor == 2.0)
        #expect(p2xNative.softwareCropFactor == 1.0)
        #expect(p2xNative.captureTier == .standard12MP)
        #expect(p2xNative.postProcess == .none)

        // 6. 12MP 老机型 + 2× 走 MetalFX 空间超分
        let p2xLegacy = ZoomSuperSamplingPlan.resolve(
            requestedZoomFactor: 2.0, superSamplingEnabled: true, outputMode: .supersampled12MP,
            formatMode: .heif, qualityMode: .balanced,
            supports48MP: false, supportsHardware2xNative: false, supportsMetalFX: true
        )
        #expect(p2xLegacy.hardwareZoomFactor == 1.0)
        #expect(p2xLegacy.softwareCropFactor == 2.0)
        #expect(p2xLegacy.captureTier == .standard12MP)
        #expect(p2xLegacy.postProcess == .cropAndUpscale(factor: 2.0, useMetalFX: true))

        // 7. 开关关闭时直接退回标准硬件变焦
        let pDisabled = ZoomSuperSamplingPlan.resolve(
            requestedZoomFactor: 1.5, superSamplingEnabled: false, outputMode: .supersampled12MP,
            formatMode: .heif, qualityMode: .balanced,
            supports48MP: true, supportsHardware2xNative: true, supportsMetalFX: true
        )
        #expect(pDisabled.hardwareZoomFactor == 1.5)
        #expect(pDisabled.softwareCropFactor == 1.0)
        #expect(pDisabled.captureTier == .standard12MP)
        #expect(pDisabled.postProcess == .none)

        // 8. 纯 Bayer RAW 无论开关开/关均严守 hardwareZoomFactor == 1.0 防止 AVFoundation 崩溃
        for enabled in [true, false] {
            let pRaw = ZoomSuperSamplingPlan.resolve(
                requestedZoomFactor: 2.0, superSamplingEnabled: enabled, outputMode: .supersampled12MP,
                formatMode: .bayerRAW, qualityMode: .speed,
                supports48MP: true, supportsHardware2xNative: true, supportsMetalFX: true
            )
            #expect(pRaw.hardwareZoomFactor == 1.0)
            #expect(pRaw.softwareCropFactor == 2.0)
            #expect(pRaw.captureTier == .standard12MP)
        }

        // 9. 虚拟裁切对焦坐标反向映射校验
        let center = ZoomSuperSamplingPlan.mapViewfinderPointToDevicePoint(CGPoint(x: 0.5, y: 0.5), softwareCropFactor: 1.5)
        #expect(abs(center.x - 0.5) < 1e-6 && abs(center.y - 0.5) < 1e-6)
        let topLeft2x = ZoomSuperSamplingPlan.mapViewfinderPointToDevicePoint(CGPoint(x: 0.0, y: 0.0), softwareCropFactor: 2.0)
        #expect(abs(topLeft2x.x - 0.25) < 1e-6 && abs(topLeft2x.y - 0.75) < 1e-6)

        // 10. 旧版 CapturePipelineConfig JSON 向后兼容解码
        let legacyJSON = #"{"formatMode":"HEIF","qualityMode":"BALANCED","viewfinderStabilization":"OFF"}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(CapturePipelineConfig.self, from: legacyJSON)
        #expect(decoded.superSamplingZoomEnabled == true)
        #expect(decoded.superSamplingOutputMode == .supersampled12MP)
        #expect(decoded.embedLocationMetadata == true)
    }

    @Test("端到端写入完整 EXIF、GPS 位置/海拔/方位、TIFF 与 IPTC，且副底片重冲保留原始 GPS 与曝光参数")
    func endToEndMetadataWritesFullGPSExifTiffIPTCAndSurvivesRedevelop() throws {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let width = 600
        let height = 450
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        ctx.setFillColor(red: 0.45, green: 0.55, blue: 0.65, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cg = ctx.makeImage()!

        let sourceMeta: [String: Any] = [
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifLensModel as String: "iPhone 16 Pro back camera 6.765mm f/1.78",
                kCGImagePropertyExifFNumber as String: 1.78,
                kCGImagePropertyExifExposureTime as String: 0.008,
                kCGImagePropertyExifISOSpeedRatings as String: [64],
                kCGImagePropertyExifFocalLenIn35mmFilm as String: 24
            ],
            kCGImagePropertyTIFFDictionary as String: [
                kCGImagePropertyTIFFMake as String: "Apple",
                kCGImagePropertyTIFFModel as String: "iPhone 16 Pro"
            ]
        ]
        let inputData = try #require(FilmRenderPipeline.encodeCGImage(cg, utType: .jpeg, quality: 0.95, metadata: sourceMeta))

        // 验证南纬西经负海拔 GPS 符号映射
        let southWest = PhotoLocationMetadata(
            latitude: -33.8688,
            longitude: -151.2093,
            altitude: -5.5,
            horizontalAccuracy: 12.0,
            speedMetersPerSecond: 2.0,
            headingDegrees: 245.0,
            headingIsTrueNorth: false
        ).makeGPSDictionary()
        #expect((southWest[kCGImagePropertyGPSLatitudeRef as String] as? String) == "S")
        #expect((southWest[kCGImagePropertyGPSLongitudeRef as String] as? String) == "W")
        #expect((southWest[kCGImagePropertyGPSAltitudeRef as String] as? Int) == 1)
        #expect((southWest[kCGImagePropertyGPSImgDirectionRef as String] as? String) == "M")

        // 构造带完整定位与手动白平衡的拍摄元数据（东京 +09:00）
        let tokyoTZ = try #require(TimeZone(secondsFromGMT: 9 * 3600))
        let fixedDate = Date(timeIntervalSince1970: 1_765_543_210.456)
        let location = PhotoLocationMetadata(
            latitude: 35.6595,
            longitude: 139.7004,
            altitude: 42.5,
            horizontalAccuracy: 6.2,
            speedMetersPerSecond: 1.5,
            headingDegrees: 128.5,
            headingIsTrueNorth: true,
            timestamp: fixedDate
        )
        let captureMeta = PhotoCaptureMetadata(
            capturedAt: fixedDate,
            timeZone: tokyoTZ,
            location: location,
            softwareName: "GR Film Cam",
            softwareVersion: "0.1.0",
            deviceMake: "Apple",
            deviceModel: "iPhone",
            presetName: BuiltinPresets.ricohPositive.name,
            recipe: BuiltinPresets.ricohPositive.recipe,
            captureFormat: .heif,
            qualityMode: .balanced,
            requestedZoomFactor: 1.5,
            softwareCropFactor: 1.5,
            zoomStrategyDescription: "1.5× 48MP→12MP 真超采样",
            isAutoWhiteBalance: false,
            whiteBalanceTemperature: 5600,
            whiteBalanceTint: 4,
            exposureBias: -0.3,
            oisStatus: "硬件 OIS 已生效",
            colorSpaceName: "Display P3",
            extraKeywords: ["SuperSampling"]
        )

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GRFilmMetaTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(storageDirectory: tempDir, lutDimension: 17)
        let pipeline = FilmRenderPipeline()
        let bundle = try #require(pipeline.developCapturedPhoto(
            rawOrCompressedData: inputData,
            isRAW: false,
            preset: BuiltinPresets.ricohPositive,
            store: store,
            zoomPostProcess: .cropAndSupersample(factor: 1.5, targetLongEdge: 300, allowMetalFXFallback: true),
            captureMetadata: captureMeta
        ))

        let outSrc = try #require(CGImageSourceCreateWithData(bundle.bakedData as CFData, nil))
        let outProps = try #require(CGImageSourceCopyPropertiesAtIndex(outSrc, 0, nil) as? [String: Any])

        // 1. GPS 回读校验
        let gps = try #require(outProps[kCGImagePropertyGPSDictionary as String] as? [String: Any])
        #expect(abs(((gps[kCGImagePropertyGPSLatitude as String] as? NSNumber)?.doubleValue ?? 0) - 35.6595) < 1e-3)
        #expect((gps[kCGImagePropertyGPSLatitudeRef as String] as? String) == "N")
        #expect(abs(((gps[kCGImagePropertyGPSLongitude as String] as? NSNumber)?.doubleValue ?? 0) - 139.7004) < 1e-3)
        #expect((gps[kCGImagePropertyGPSLongitudeRef as String] as? String) == "E")
        #expect(abs(((gps[kCGImagePropertyGPSAltitude as String] as? NSNumber)?.doubleValue ?? 0) - 42.5) < 0.2)
        #expect((gps[kCGImagePropertyGPSAltitudeRef as String] as? NSNumber)?.intValue == 0)
        #expect(abs(((gps[kCGImagePropertyGPSImgDirection as String] as? NSNumber)?.doubleValue ?? 0) - 128.5) < 0.5)
        #expect((gps[kCGImagePropertyGPSImgDirectionRef as String] as? String) == "T")
        #expect((gps[kCGImagePropertyGPSDateStamp as String] as? String)?.isEmpty == false)
        #expect((gps[kCGImagePropertyGPSTimeStamp as String] as? String)?.isEmpty == false)

        // 2. EXIF 回读校验（传感器原生 + 更新尺寸/裁切焦距/时区/白平衡/UserComment）
        let exif = try #require(outProps[kCGImagePropertyExifDictionary as String] as? [String: Any])
        #expect((exif[kCGImagePropertyExifLensModel as String] as? String) == "iPhone 16 Pro back camera 6.765mm f/1.78")
        #expect(abs(((exif[kCGImagePropertyExifFNumber as String] as? NSNumber)?.doubleValue ?? 0) - 1.78) < 1e-2)
        #expect((exif[kCGImagePropertyExifPixelXDimension as String] as? NSNumber)?.intValue == 300)
        #expect((exif[kCGImagePropertyExifPixelYDimension as String] as? NSNumber)?.intValue == 225)
        #expect((exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? NSNumber)?.intValue == 36)
        #expect((exif[kCGImagePropertyExifWhiteBalance as String] as? NSNumber)?.intValue == 1)
        #expect((exif[kCGImagePropertyExifOffsetTimeOriginal as String] as? String) == "+09:00")
        let originalDateStr = try #require(exif[kCGImagePropertyExifDateTimeOriginal as String] as? String)
        let comment = try #require(exif[kCGImagePropertyExifUserComment as String] as? String)
        #expect(comment.contains("GR Film Cam 0.1.0"))
        #expect(comment.contains(BuiltinPresets.ricohPositive.name))
        #expect(comment.contains("5600K"))

        // 3. TIFF & IPTC 回读校验
        let tiff = try #require(outProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        #expect((tiff[kCGImagePropertyTIFFMake as String] as? String) == "Apple")
        #expect((tiff[kCGImagePropertyTIFFModel as String] as? String) == "iPhone 16 Pro")
        #expect((tiff[kCGImagePropertyTIFFSoftware as String] as? String) == "GR Film Cam 0.1.0")
        #expect((tiff[kCGImagePropertyTIFFImageDescription as String] as? String)?.contains("GR Positive") == true)

        let iptc = try #require(outProps[kCGImagePropertyIPTCDictionary as String] as? [String: Any])
        #expect((iptc[kCGImagePropertyIPTCCaptionAbstract as String] as? String)?.contains("GR Positive") == true)
        let keywords = (iptc[kCGImagePropertyIPTCKeywords as String] as? [String]) ?? []
        #expect(keywords.contains("GR Film Cam"))
        #expect(keywords.contains("SuperSampling"))

        // 4. 副底片保留 GPS/EXIF，且重冲后不丢失原始位置和原始拍摄时间
        let redevelopMeta = PhotoCaptureMetadata(
            capturedAt: Date(),
            location: nil,
            presetName: BuiltinPresets.ricohNegative.name,
            recipe: BuiltinPresets.ricohNegative.recipe,
            extraKeywords: ["ReDeveloped"]
        )
        let redevelopedData = try #require(pipeline.renderStraightOutOfCameraPhoto(
            rawOrCompressedData: bundle.masterJPEGData,
            isRAW: false,
            preset: BuiltinPresets.ricohNegative,
            store: store,
            captureMetadata: redevelopMeta
        ))
        let reSrc = try #require(CGImageSourceCreateWithData(redevelopedData as CFData, nil))
        let reProps = try #require(CGImageSourceCopyPropertiesAtIndex(reSrc, 0, nil) as? [String: Any])
        let reGPS = try #require(reProps[kCGImagePropertyGPSDictionary as String] as? [String: Any])
        let reExif = try #require(reProps[kCGImagePropertyExifDictionary as String] as? [String: Any])
        let reIPTC = try #require(reProps[kCGImagePropertyIPTCDictionary as String] as? [String: Any])
        #expect(abs(((reGPS[kCGImagePropertyGPSLatitude as String] as? NSNumber)?.doubleValue ?? 0) - 35.6595) < 1e-3)
        #expect((reExif[kCGImagePropertyExifDateTimeOriginal as String] as? String) == originalDateStr)
        #expect((reIPTC[kCGImagePropertyIPTCCaptionAbstract as String] as? String)?.contains(BuiltinPresets.ricohNegative.name) == true)
    }

    @Test("1.5× 线性光中心裁切、Lanczos 超采样降采与 EXIF 焦距更新准确且无暗边")
    func lanczosSupersamplingCropUpdatesDimensionsExifWithoutDarkBorders() throws {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let width = 600
        let height = 450
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        // 填充均匀高亮暖灰，校验 Lanczos 边缘 clamp 不产生暗边
        ctx.setFillColor(red: 0.85, green: 0.82, blue: 0.78, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cg = ctx.makeImage()!

        let meta: [String: Any] = [
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifFocalLenIn35mmFilm as String: 24
            ]
        ]
        let inputData = try #require(FilmRenderPipeline.encodeCGImage(cg, utType: .jpeg, quality: 0.96, metadata: meta))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GRFilmSuperTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(storageDirectory: tempDir, lutDimension: 17)
        let pipeline = FilmRenderPipeline()

        // 模拟 48MP→12MP 超采样降采（600×450 裁 1.5× 得 400×300，再 Lanczos 降至长边 300 → 300×225）
        let supersampled = try #require(pipeline.developCapturedPhoto(
            rawOrCompressedData: inputData,
            isRAW: false,
            preset: BuiltinPresets.neutral,
            store: store,
            zoomPostProcess: .cropAndSupersample(factor: 1.5, targetLongEdge: 300, allowMetalFXFallback: true)
        ))
        #expect(supersampled.sourcePixelSize == CGSize(width: 600, height: 450))
        #expect(supersampled.pixelSize == CGSize(width: 300, height: 225))

        // 校验 EXIF 35mm 等效焦距同步缩放为 24 * 1.5 = 36
        let outSrc = try #require(CGImageSourceCreateWithData(supersampled.bakedData as CFData, nil))
        let outProps = try #require(CGImageSourceCopyPropertiesAtIndex(outSrc, 0, nil) as? [String: Any])
        let exif = outProps[kCGImagePropertyExifDictionary as String] as? [String: Any]
        #expect((exif?[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? NSNumber)?.intValue == 36)

        // 校验左上角与边缘像素无暗框振铃
        let outCG = try #require(CGImageSourceCreateImageAtIndex(outSrc, 0, nil))
        let cornerRGBA = sampleRGBA(of: outCG, x: 0, y: 0)
        #expect(cornerRGBA.r > 190 && cornerRGBA.g > 180 && cornerRGBA.b > 170, "边缘出现暗框: \(cornerRGBA)")

        // 校验保留高像素裁切模式（600×450 裁 1.5× 精确输出 400×300）
        let highResCrop = try #require(pipeline.developCapturedPhoto(
            rawOrCompressedData: inputData,
            isRAW: false,
            preset: BuiltinPresets.neutral,
            store: store,
            zoomPostProcess: .cropOnly(factor: 1.5)
        ))
        #expect(highResCrop.pixelSize == CGSize(width: 400, height: 300))
    }

    @Test("1.5× 与 2× 空间超分（含 MetalFX 路径）保持精确尺寸、色彩与正确上下方向")
    func spatialUpscalePreservesDimensionsColorsAndOrientation() throws {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let width = 240
        let height = 180
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        // CGContext 原点在左下角：y ∈ [0, 90) 为画面下半部（暖红橙），y ∈ [90, 180) 为画面上半部（天蓝）
        ctx.setFillColor(red: 0.88, green: 0.42, blue: 0.25, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        ctx.setFillColor(red: 0.18, green: 0.50, blue: 0.88, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        let cg = ctx.makeImage()!
        let inputData = try #require(FilmRenderPipeline.encodeCGImage(cg, utType: .jpeg, quality: 0.96))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GRFilmFXTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(storageDirectory: tempDir, lutDimension: 17)
        let pipeline = FilmRenderPipeline()

        for factor: CGFloat in [1.5, 2.0] {
            let bundle = try #require(pipeline.developCapturedPhoto(
                rawOrCompressedData: inputData,
                isRAW: false,
                preset: BuiltinPresets.neutral,
                store: store,
                zoomPostProcess: .cropAndUpscale(factor: factor, useMetalFX: true)
            ))
            #expect(bundle.pixelSize == CGSize(width: width, height: height))

            let outSrc = try #require(CGImageSourceCreateWithData(bundle.bakedData as CFData, nil))
            let outCG = try #require(CGImageSourceCreateImageAtIndex(outSrc, 0, nil))
            // 图像像素坐标（顶部为 y=0）：顶部 y=25 应为蓝，底部 y=155 应为暖红橙
            let topPixel = sampleRGBA(of: outCG, x: width / 2, y: 25)
            let bottomPixel = sampleRGBA(of: outCG, x: width / 2, y: height - 25)
            #expect(topPixel.b > topPixel.r + 60, "顶部颜色异常或发生上下翻转 (factor=\(factor)): \(topPixel)")
            #expect(bottomPixel.r > bottomPixel.b + 60, "底部颜色异常或发生上下翻转 (factor=\(factor)): \(bottomPixel)")
        }
    }

    private func sampleRGBA(of cgImage: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let w = cgImage.width
        let h = cgImage.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let space = cgImage.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3)!
        let ctx = CGContext(
            data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        let cx = min(w - 1, max(0, x))
        let cy = min(h - 1, max(0, y))
        let idx = (cy * w + cx) * 4
        return (buf[idx], buf[idx + 1], buf[idx + 2], buf[idx + 3])
    }

    @Test("照片详情解析器完整回读 EXIF 曝光参数、GPS 坐标/海拔/朝向、IPTC 说明、文件体积与副底片大小")
    func photoFileInspectorParsesFullMetadataAndDiskSizes() throws {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let width = 600
        let height = 450
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        ctx.setFillColor(red: 0.35, green: 0.50, blue: 0.68, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cg = ctx.makeImage()!

        let sourceMeta: [String: Any] = [
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifLensModel as String: "iPhone 16 Pro back camera 6.765mm f/1.78",
                kCGImagePropertyExifFocalLength as String: 6.765,
                kCGImagePropertyExifFNumber as String: 1.78,
                kCGImagePropertyExifExposureTime as String: 0.008,
                kCGImagePropertyExifISOSpeedRatings as String: [64],
                kCGImagePropertyExifFocalLenIn35mmFilm as String: 24,
                kCGImagePropertyExifFlash as String: 16,
                kCGImagePropertyExifMeteringMode as String: 5
            ],
            kCGImagePropertyTIFFDictionary as String: [
                kCGImagePropertyTIFFMake as String: "Apple",
                kCGImagePropertyTIFFModel as String: "iPhone 16 Pro"
            ]
        ]
        let inputData = try #require(FilmRenderPipeline.encodeCGImage(cg, utType: .jpeg, quality: 0.95, metadata: sourceMeta))

        let tokyoTZ = try #require(TimeZone(secondsFromGMT: 9 * 3600))
        let fixedDate = Date(timeIntervalSince1970: 1_765_543_210)
        let location = PhotoLocationMetadata(
            latitude: 35.6595,
            longitude: 139.7004,
            altitude: 42.5,
            horizontalAccuracy: 6.2,
            headingDegrees: 128.5,
            headingIsTrueNorth: true,
            timestamp: fixedDate
        )
        let captureMeta = PhotoCaptureMetadata(
            capturedAt: fixedDate,
            timeZone: tokyoTZ,
            location: location,
            softwareName: "GR Film Cam",
            softwareVersion: "0.1.0",
            deviceMake: "Apple",
            deviceModel: "iPhone 16 Pro",
            presetName: BuiltinPresets.ricohPositive.name,
            recipe: BuiltinPresets.ricohPositive.recipe,
            captureFormat: .heif,
            qualityMode: .balanced,
            requestedZoomFactor: 1.5,
            softwareCropFactor: 1.5,
            zoomStrategyDescription: "1.5× 48MP→12MP 真超采样",
            isAutoWhiteBalance: false,
            whiteBalanceTemperature: 5600,
            whiteBalanceTint: 4,
            exposureBias: -0.3,
            oisStatus: "硬件 OIS 已生效",
            colorSpaceName: "Display P3",
            extraKeywords: ["SuperSampling"]
        )

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GRFilmInspectorTest_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(storageDirectory: tempDir, lutDimension: 17)
        let pipeline = FilmRenderPipeline()
        let bundle = try #require(pipeline.developCapturedPhoto(
            rawOrCompressedData: inputData,
            isRAW: false,
            preset: BuiltinPresets.ricohPositive,
            store: store,
            zoomPostProcess: .cropAndSupersample(factor: 1.5, targetLongEdge: 300, allowMetalFXFallback: true),
            captureMetadata: captureMeta
        ))

        let bakedURL = tempDir.appendingPathComponent("SOOC_test.\(bundle.bakedFileExtension)")
        let masterURL = tempDir.appendingPathComponent("MASTER_test.jpg")
        try bundle.bakedData.write(to: bakedURL)
        try bundle.masterJPEGData.write(to: masterURL)

        let info = PhotoFileInspector.inspect(url: bakedURL, masterURL: masterURL, fallbackDate: fixedDate)

        #expect(info.fileName == bakedURL.lastPathComponent)
        #expect(info.fileSizeBytes == Int64(bundle.bakedData.count))
        #expect(info.masterFileSizeBytes == Int64(bundle.masterJPEGData.count))
        #expect(info.pixelWidth == 300 && info.pixelHeight == 225)
        #expect(info.dimensionsText == "300 × 225")
        #expect(info.shortColorProfileName == "Display P3")
        #expect(info.cameraDisplayName == "Apple iPhone 16 Pro")
        #expect(info.lensModel == "iPhone 16 Pro back camera 6.765mm f/1.78")
        #expect(info.software == "GR Film Cam 0.1.0")
        #expect(info.formattedISO == "ISO 64")
        #expect(info.formattedAperture == "ƒ/1.78")
        #expect(info.formattedShutterSpeed == "1/125 s")
        #expect(info.formattedFocalLength35mm == "36 mm")
        #expect(info.formattedFocalLengthPhysical == "6.76 mm")
        #expect(info.formattedExposureBias == "-0.3 EV")
        #expect(["Manual", "手动", "手動", "マニュアル"].contains(info.whiteBalanceMode ?? ""))
        #expect(["Off", "未闪光", "未閃光", "非発光"].contains(info.flashDescription ?? ""))
        #expect(["Multi", "评价测光", "評價測光", "評価測光"].contains(info.meteringModeDescription ?? ""))
        #expect(info.timeZoneOffset == "+09:00")
        #expect(info.hasValidLocation == true)
        #expect(abs((info.latitude ?? 0) - 35.6595) < 1e-3)
        #expect(abs((info.longitude ?? 0) - 139.7004) < 1e-3)
        #expect(info.formattedCoordinates == "35.6595° N, 139.7004° E")
        #expect(info.formattedAltitude == "42.5 m")
        #expect(info.formattedAccuracy == "±6.2 m")
        let headingText = info.formattedHeading ?? ""
        #expect(headingText.contains("128°"))
        #expect(["SE", "东南", "東南", "南東"].contains(where: { headingText.contains($0) }))
        #expect(info.caption?.contains("GR Positive") == true)
        #expect(info.zoomStrategyFromCaption == "1.5× 48MP→12MP 真超采样")
        #expect(info.userCommentField(named: "WB")?.contains("5600K") == true)
        #expect(info.userCommentField(named: "Zoom")?.contains("1.5x") == true)
        #expect(info.userComment?.contains("??") == false)
        #expect(info.keywords.contains("SuperSampling"))

        // 校验南纬西经、负海拔与磁北解析
        let swLoc = PhotoLocationMetadata(
            latitude: -33.8688,
            longitude: -151.2093,
            altitude: -5.5,
            headingDegrees: 245.0,
            headingIsTrueNorth: false
        )
        let swMeta: [String: Any] = [
            kCGImagePropertyGPSDictionary as String: swLoc.makeGPSDictionary()
        ]
        let swData = try #require(FilmRenderPipeline.encodeCGImage(cg, utType: .jpeg, quality: 0.9, metadata: swMeta))
        let swInfo = PhotoFileInspector.inspect(data: swData, fileName: "sw.jpg")
        #expect((swInfo.latitude ?? 0) < -33.8)
        #expect((swInfo.longitude ?? 0) < -151.2)
        #expect((swInfo.altitudeMeters ?? 0) < -5.0)
        #expect(swInfo.headingIsTrueNorth == false)
        #expect(swInfo.formattedCoordinates == "33.8688° S, 151.2093° W")
    }

    @Test("照片详情格式化覆盖各类快门、光圈、曝光补偿、机身去重与缺省回退")
    func photoDetailedInfoFormattingEdgeCases() {
        var info = PhotoDetailedInfo(
            deviceMake: "Apple",
            deviceModel: "Apple iPhone 16 Pro",
            aperture: 2.0,
            shutterSpeedSeconds: 0.001,
            exposureBiasEV: 0.01
        )
        #expect(info.cameraDisplayName == "Apple iPhone 16 Pro")
        #expect(info.formattedAperture == "ƒ/2")
        #expect(info.formattedShutterSpeed == "1/1000 s")
        #expect(info.formattedExposureBias == "0 EV")

        info.aperture = 1.60
        info.shutterSpeedSeconds = 0.5
        info.exposureBiasEV = 1.33
        #expect(info.formattedAperture == "ƒ/1.6")
        #expect(info.formattedShutterSpeed == "0.5 s")
        #expect(info.formattedExposureBias == "+1.3 EV")

        info.shutterSpeedSeconds = 2.0
        #expect(info.formattedShutterSpeed == "2 s")

        // 非法数据回退不崩溃
        let fallbackDate = Date(timeIntervalSince1970: 1_700_000_000)
        let broken = PhotoFileInspector.inspect(data: Data([0x00, 0x01, 0x02]), fileName: "broken.heic", fallbackDate: fallbackDate)
        #expect(broken.formatBadge == "HEIC")
        #expect(broken.dateTimeOriginal == fallbackDate)
        #expect(!broken.hasValidLocation)
    }

    @Test("直方图引擎精准统计纯黑/纯白溢出、三原色通道隔离、稳健峰值归一化与 HDR 线性余量")
    func histogramCalculatorCoversSDRAndHDRMetrics() {
        let width = 40
        let height = 20
        let total = width * height
        let bins = 64

        func makeSolidRGBA8(r: UInt8, g: UInt8, b: UInt8) -> [UInt8] {
            var buf = [UInt8](repeating: 255, count: total * 4)
            for i in 0..<total {
                buf[i * 4 + 0] = r
                buf[i * 4 + 1] = g
                buf[i * 4 + 2] = b
            }
            return buf
        }

        // 1. 纯黑溢出
        let blackBuf = makeSolidRGBA8(r: 0, g: 0, b: 0)
        let blackHist = blackBuf.withUnsafeBufferPointer { ptr in
            HistogramCalculator.compute(
                fromRGBA8: ptr.baseAddress!, width: width, height: height, bytesPerRow: width * 4, binCount: bins
            )
        }
        #expect(blackHist.shadowClipFraction > 0.99)
        #expect(blackHist.highlightClipFraction == 0)
        #expect(blackHist.meanLuminance < 0.02)
        #expect(blackHist.red[0] == 1.0 && blackHist.luminance[0] == 1.0)

        // 2. 纯白溢出
        let whiteBuf = makeSolidRGBA8(r: 255, g: 255, b: 255)
        let whiteHist = whiteBuf.withUnsafeBufferPointer { ptr in
            HistogramCalculator.compute(
                fromRGBA8: ptr.baseAddress!, width: width, height: height, bytesPerRow: width * 4, binCount: bins
            )
        }
        #expect(whiteHist.highlightClipFraction > 0.99)
        #expect(whiteHist.shadowClipFraction == 0)
        #expect(whiteHist.meanLuminance > 0.98)
        #expect(whiteHist.red[bins - 1] == 1.0 && whiteHist.luminance[bins - 1] == 1.0)

        // 3. 纯红/纯绿/纯蓝通道严格隔离
        let redBuf = makeSolidRGBA8(r: 255, g: 0, b: 0)
        let redHist = redBuf.withUnsafeBufferPointer { ptr in
            HistogramCalculator.compute(
                fromRGBA8: ptr.baseAddress!, width: width, height: height, bytesPerRow: width * 4, binCount: bins
            )
        }
        #expect(redHist.red[bins - 1] == 1.0)
        #expect(redHist.green[0] == 1.0 && redHist.green[bins - 1] == 0.0)
        #expect(redHist.blue[0] == 1.0 && redHist.blue[bins - 1] == 0.0)

        let greenBuf = makeSolidRGBA8(r: 0, g: 255, b: 0)
        let greenHist = greenBuf.withUnsafeBufferPointer { ptr in
            HistogramCalculator.compute(
                fromRGBA8: ptr.baseAddress!, width: width, height: height, bytesPerRow: width * 4, binCount: bins
            )
        }
        #expect(greenHist.green[bins - 1] == 1.0)
        #expect(greenHist.red[0] == 1.0 && greenHist.blue[0] == 1.0)

        let blueBuf = makeSolidRGBA8(r: 0, g: 0, b: 255)
        let blueHist = blueBuf.withUnsafeBufferPointer { ptr in
            HistogramCalculator.compute(
                fromRGBA8: ptr.baseAddress!, width: width, height: height, bytesPerRow: width * 4, binCount: bins
            )
        }
        #expect(blueHist.blue[bins - 1] == 1.0)
        #expect(blueHist.red[0] == 1.0 && blueHist.green[0] == 1.0)

        // 4. 中灰与 90% 纯黑 + 10% 中灰稳健归一化（边界黑场尖峰绝不压扁中间调曲线）
        var mixedBuf = makeSolidRGBA8(r: 0, g: 0, b: 0)
        let midStart = Int(Double(total) * 0.90)
        for i in midStart..<total {
            mixedBuf[i * 4 + 0] = 128
            mixedBuf[i * 4 + 1] = 128
            mixedBuf[i * 4 + 2] = 128
        }
        let mixedHist = mixedBuf.withUnsafeBufferPointer { ptr in
            HistogramCalculator.compute(
                fromRGBA8: ptr.baseAddress!, width: width, height: height, bytesPerRow: width * 4, binCount: bins
            )
        }
        let expectedMidIdx = min(bins - 1, (128 * (bins - 1) + 127) / 255)
        #expect(mixedHist.luminance[expectedMidIdx] > 0.99, "90% 黑场下中间调峰值不应被压扁: \(mixedHist.luminance[expectedMidIdx])")
        #expect(abs(mixedHist.shadowClipFraction - 0.90) < 0.02)

        // 5. HDR 线性浮点直方图（一半 0.21 线性中灰 + 一半 2.4 线性高光）
        var floatBuf = [Float](repeating: 1.0, count: total * 4)
        for i in 0..<total {
            let v: Float = (i < total / 2) ? 0.21 : 2.4
            floatBuf[i * 4 + 0] = v
            floatBuf[i * 4 + 1] = v
            floatBuf[i * 4 + 2] = v
        }
        let hdrHist = floatBuf.withUnsafeBufferPointer { ptr in
            HistogramCalculator.compute(
                fromRGBAFloat: ptr.baseAddress!, width: width, height: height, floatsPerRow: width * 4, binCount: bins, isLinearDisplayP3: true
            )
        }
        #expect(hdrHist.hasHDRHeadroom)
        #expect(hdrHist.hdrPeakHeadroom > 2.3)
        #expect(hdrHist.hdrHighlightFraction > 0.45)
    }

    @Test("端到端自适应照片 HDR 管线保留胶片色彩、ISO 21496-1 增益图、EXIF/GPS、黑白纯度与旧配置兼容解码")
    func endToEndPhotoHDRAndLegacyConfigDecoding() throws {
        // 1. 旧版 CapturePipelineConfig JSON 默认启用 HDR 与直方图
        let legacyJSON = #"{"formatMode":"HEIF","qualityMode":"BALANCED","viewfinderStabilization":"OFF"}"#.data(using: .utf8)!
        let decodedConfig = try JSONDecoder().decode(CapturePipelineConfig.self, from: legacyJSON)
        #expect(decodedConfig.hdrMode == .standard)
        #expect(decodedConfig.showHistogram == true)
        #expect(decodedConfig.histogramMode == .rgbOverlay)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GRFilmHDRTest_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(storageDirectory: tempDir, lutDimension: 17)
        let pipeline = FilmRenderPipeline()
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let linP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!

        // 2. 构造纯 SDR 亮场图：HDR 关闭输出纯 SDR；HDR 标准模式输出自然合成高光余量
        let w = 160
        let h = 120
        let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        ctx.setFillColor(red: 0.25, green: 0.35, blue: 0.50, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h / 2))
        ctx.setFillColor(red: 0.96, green: 0.94, blue: 0.90, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: h / 2, width: w, height: h / 2))
        let sdrCG = ctx.makeImage()!
        let sdrMeta: [String: Any] = [
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifLensModel as String: "iPhone 16 Pro back camera 6.765mm f/1.78"
            ],
            kCGImagePropertyGPSDictionary as String: PhotoLocationMetadata(latitude: 35.6595, longitude: 139.7004).makeGPSDictionary()
        ]
        let sdrInputData = try #require(FilmRenderPipeline.encodeCGImage(sdrCG, utType: .jpeg, quality: 0.95, metadata: sdrMeta))

        let sdrOffBundle = try #require(pipeline.developCapturedPhoto(
            rawOrCompressedData: sdrInputData,
            isRAW: false,
            preset: BuiltinPresets.ricohPositive,
            store: store,
            hdrMode: .off
        ))
        #expect(!sdrOffBundle.isHDR)
        #expect(sdrOffBundle.hdrHeadroom == 1.0)
        let sdrOffInfo = PhotoFileInspector.inspect(data: sdrOffBundle.bakedData, fileName: "sdr.\(sdrOffBundle.bakedFileExtension)")
        #expect(!sdrOffInfo.isHDR)

        let sdrToHDRBundle = try #require(pipeline.developCapturedPhoto(
            rawOrCompressedData: sdrInputData,
            isRAW: false,
            preset: BuiltinPresets.ricohPositive,
            store: store,
            hdrMode: .standard
        ))
        if #available(macOS 15.0, *) {
            #expect(sdrToHDRBundle.isHDR)
            #expect(sdrToHDRBundle.hdrHeadroom > 1.1)
        }

        // 3. 构造带 2.6× 真实光学 HDR 高光的输入底片，校验 .standard / .vivid / 黑白 / 副底片重冲
        if #available(macOS 15.0, *) {
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            let midBase = CIImage(color: CIColor(red: 0.22, green: 0.20, blue: 0.18, alpha: 1.0, colorSpace: linP3)!).cropped(to: rect)
            let hiSDR = CIImage(color: CIColor(red: 0.92, green: 0.88, blue: 0.82, alpha: 1.0, colorSpace: linP3)!)
                .cropped(to: CGRect(x: 0, y: h / 2, width: w, height: h / 2))
            let sdrBaseCI = hiSDR.composited(over: midBase).settingProperties(sdrMeta)

            let hiHDR = CIImage(color: CIColor(red: 2.6, green: 2.4, blue: 2.1, alpha: 1.0, colorSpace: linP3)!)
                .cropped(to: CGRect(x: 0, y: h / 2, width: w, height: h / 2))
            let hdrSourceCI = hiHDR.composited(over: midBase)

            let qualityKey = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
            let hdrInputHEIC = try #require(pipeline.ciContext.heifRepresentation(
                of: sdrBaseCI,
                format: .RGBA8,
                colorSpace: p3,
                options: [qualityKey: 0.95, .hdrImage: hdrSourceCI]
            ))

            let hdrStdBundle = try #require(pipeline.developCapturedPhoto(
                rawOrCompressedData: hdrInputHEIC,
                isRAW: false,
                preset: BuiltinPresets.ricohPositive,
                store: store,
                hdrMode: .standard
            ))
            let hdrVividBundle = try #require(pipeline.developCapturedPhoto(
                rawOrCompressedData: hdrInputHEIC,
                isRAW: false,
                preset: BuiltinPresets.ricohPositive,
                store: store,
                hdrMode: .vivid
            ))

            #expect(hdrStdBundle.isHDR)
            #expect(hdrStdBundle.hdrHeadroom > 1.2)
            #expect(hdrVividBundle.isHDR)
            #expect(hdrVividBundle.hdrHeadroom >= hdrStdBundle.hdrHeadroom - 0.02)

            let stdSrc = try #require(CGImageSourceCreateWithData(hdrStdBundle.bakedData as CFData, nil))
            let stdProps = try #require(CGImageSourceCopyPropertiesAtIndex(stdSrc, 0, nil) as? [String: Any])
            #expect(stdProps[kCGImagePropertyHasAlpha as String] == nil)
            #expect((stdProps[kCGImagePropertyProfileName as String] as? String)?.contains("P3") == true)
            let stdISO = CGImageSourceCopyAuxiliaryDataInfoAtIndex(stdSrc, 0, kCGImageAuxiliaryDataTypeISOGainMap)
            #expect(stdISO != nil)

            let stdInfo = PhotoFileInspector.inspect(data: hdrStdBundle.bakedData, fileName: "hdr.\(hdrStdBundle.bakedFileExtension)")
            #expect(stdInfo.isHDR)
            #expect(stdInfo.hasHDRGainMap)
            #expect((stdInfo.hdrHeadroom ?? 1.0) > 1.2)
            #expect(stdInfo.formattedHDRHeadroom != nil)
            #expect(stdInfo.lensModel == "iPhone 16 Pro back camera 6.765mm f/1.78")
            #expect(abs((stdInfo.latitude ?? 0) - 35.6595) < 1e-3)
            #expect(stdInfo.keywords.contains("HDR"))
            #expect(stdInfo.caption?.contains("HDR") == true)

            // 展开 HDR 验证高光真实突破 1.2 线性光，并校验磁盘直方图识别 HDR 余量
            let expandedCI = try #require(CIImage(data: hdrStdBundle.bakedData, options: [.expandToHDR: true]))
            let expandedPeak = HDRPipelineHelper.measureLinearPeak(
                of: expandedCI, using: pipeline.ciContext, workingColorSpace: pipeline.workingColorSpace
            )
            #expect(expandedPeak > 1.2, "展开 HDR 成片高光峰值不足: \(expandedPeak)")

            let hdrURL = tempDir.appendingPathComponent("hdr_test.\(hdrStdBundle.bakedFileExtension)")
            try hdrStdBundle.bakedData.write(to: hdrURL)
            let fileHist = try #require(HistogramCalculator.compute(fromImageURL: hdrURL, binCount: 64))
            #expect(fileHist.hasHDRHeadroom)
            #expect(fileHist.hdrPeakHeadroom > 1.2)

            // 4. 黑白预设开启 HDR 时，SDR 与展开 HDR 均严格保持中性灰度零偏色
            let bwHDRBundle = try #require(pipeline.developCapturedPhoto(
                rawOrCompressedData: hdrInputHEIC,
                isRAW: false,
                preset: BuiltinPresets.ricohMoriyamaBW,
                store: store,
                hdrMode: .standard
            ))
            #expect(bwHDRBundle.isHDR)
            let bwExpanded = try #require(CIImage(data: bwHDRBundle.bakedData, options: [.expandToHDR: true]))
            var bwPixel = [Float](repeating: 0, count: 4)
            pipeline.ciContext.render(
                bwExpanded,
                toBitmap: &bwPixel,
                rowBytes: 16,
                bounds: CGRect(x: w / 2, y: h * 3 / 4, width: 1, height: 1),
                format: .RGBAf,
                colorSpace: pipeline.workingColorSpace
            )
            #expect(abs(bwPixel[0] - bwPixel[1]) < 0.03 && abs(bwPixel[1] - bwPixel[2]) < 0.03,
                    "黑白 HDR 高光出现偏色: \(bwPixel)")

            // 5. 从 HDR 副底片重冲保留 HDR Gain Map 与原始 GPS/镜头 EXIF
            let redevelopedHDR = try #require(pipeline.renderStraightOutOfCameraPhoto(
                rawOrCompressedData: hdrStdBundle.masterJPEGData,
                isRAW: false,
                preset: BuiltinPresets.ricohNegative,
                store: store,
                hdrMode: .vivid
            ))
            let reInfo = PhotoFileInspector.inspect(data: redevelopedHDR, fileName: "re_hdr.heic")
            #expect(reInfo.isHDR)
            #expect(reInfo.hasHDRGainMap)
            #expect(abs((reInfo.latitude ?? 0) - 35.6595) < 1e-3)
            #expect(reInfo.lensModel == "iPhone 16 Pro back camera 6.765mm f/1.78")
        }
    }

    @Test("点测白平衡解算器准确中和偏色、满足中性灰不动点并过滤过暗/过曝区域与坐标翻转")
    func spotWhiteBalanceSolverPhysicsAndGeometry() {
        // 1. 暖黄偏色白纸（R 高 B 低）→ 应降低 R 增益、抬升 B 增益进行冷补偿
        let baseGains = SIMD3<Float>(2.0, 1.0, 1.6)
        let warmOutcome = WhiteBalanceSpotSolver.solveNeutralizingGains(
            currentGains: baseGains,
            sampledLinearRGB: SIMD3<Float>(0.72, 0.48, 0.24),
            maxGain: 4.0
        )
        guard case .resolved(let warmGains) = warmOutcome else {
            Issue.record("预期正常解算暖偏白点，实际返回 \(warmOutcome)")
            return
        }
        #expect(warmGains.x < baseGains.x)
        #expect(warmGains.z > baseGains.z)
        #expect(abs(min(warmGains.x, min(warmGains.y, warmGains.z)) - 1.0) < 1e-4)
        #expect(max(warmGains.x, max(warmGains.y, warmGains.z)) <= 4.0 + 1e-4)

        // 2. 绿偏荧光灯（G 偏高）→ R 与 B 相对 G 同向抬升（洋红补偿）
        let greenOutcome = WhiteBalanceSpotSolver.solveNeutralizingGains(
            currentGains: baseGains,
            sampledLinearRGB: SIMD3<Float>(0.45, 0.60, 0.45),
            maxGain: 4.0
        )
        guard case .resolved(let greenGains) = greenOutcome else {
            Issue.record("预期正常解算偏绿白点")
            return
        }
        #expect(greenGains.x / greenGains.y > baseGains.x / baseGains.y)
        #expect(greenGains.z / greenGains.y > baseGains.z / baseGains.y)

        // 3. 中性灰/纯白不动点：再次点测已中和区域应保持增益零漂移
        let neutralOutcome = WhiteBalanceSpotSolver.solveNeutralizingGains(
            currentGains: baseGains,
            sampledLinearRGB: SIMD3<Float>(0.50, 0.50, 0.50),
            maxGain: 4.0
        )
        guard case .resolved(let neutralGains) = neutralOutcome else {
            Issue.record("预期中性灰为不动点")
            return
        }
        #expect(simd_distance(neutralGains, baseGains) < 1e-4)

        // 4. 极暗噪点与高光截断保护
        #expect(WhiteBalanceSpotSolver.solveNeutralizingGains(
            currentGains: baseGains,
            sampledLinearRGB: SIMD3<Float>(0.005, 0.008, 0.004),
            maxGain: 4.0
        ) == .tooDark)
        #expect(WhiteBalanceSpotSolver.solveNeutralizingGains(
            currentGains: baseGains,
            sampledLinearRGB: SIMD3<Float>(0.99, 0.98, 0.99),
            maxGain: 4.0
        ) == .clippedHighlights)

        // 5. Core Image 坐标系 Y 轴翻转映射：点击取景窗顶部(vy=0.1)应映射到图像高 Y 区域
        let extent = CGRect(x: 0, y: 0, width: 1200, height: 1600)
        let viewSize = CGSize(width: 420, height: 560)
        let topRect = WhiteBalanceSpotSolver.sampleRectInCIImage(
            normalizedViewPoint: CGPoint(x: 0.25, y: 0.10),
            viewfinderSize: viewSize,
            imageExtent: extent
        )
        #expect(abs(topRect.midX - 300) < 2)
        #expect(abs(topRect.midY - 1440) < 2)
        #expect(extent.contains(topRect))
    }

    @Test("全部 8 条独立色彩管线在完全相同的中性滑块下产生本质不同的输出，且均满足灰阶单调与亮白守恒")
    func allEightPipelinesProduceDistinctOutputsWithIdenticalNeutralSliders() {
        let probeSwatches: [SIMD3<Float>] = [
            SIMD3<Float>(0.18, 0.18, 0.18), // 深暗灰
            SIMD3<Float>(0.50, 0.50, 0.50), // 中灰
            SIMD3<Float>(0.82, 0.82, 0.82), // 高光灰
            SIMD3<Float>(0.78, 0.22, 0.20), // 高饱和红
            SIMD3<Float>(0.20, 0.42, 0.22), // 暗部树叶绿
            SIMD3<Float>(0.52, 0.78, 0.44), // 亮部树叶绿
            SIMD3<Float>(0.22, 0.48, 0.86), // 蓝天
            SIMD3<Float>(0.82, 0.62, 0.50)  // 暖肤色
        ]

        var signatures: [(FilmColorPipeline, [SIMD3<Float>])] = []

        for engine in FilmColorPipeline.allCases {
            var recipe = FilmRecipe.neutral
            recipe.pipeline = engine

            // 1. 校验 101 级灰阶严格单调递增与清亮白场
            var prevL: Float = -1.0
            for i in 0...100 {
                let v = Float(i) / 100.0
                let out = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(repeating: v), recipe: recipe)
                let luma = 0.229 * out.x + 0.692 * out.y + 0.079 * out.z
                #expect(luma >= prevL - 1e-5, "\(engine.asciiIdentifier) 灰阶在 v=\(v) 非单调")
                prevL = luma
            }
            let whiteOut = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(repeating: 1.0), recipe: recipe)
            let whiteLuma = 0.229 * whiteOut.x + 0.692 * whiteOut.y + 0.079 * whiteOut.z
            #expect(whiteLuma > 0.98, "\(engine.asciiIdentifier) 中性滑块下纯白发灰: \(whiteLuma)")

            let outs = probeSwatches.map { CubeLUTGenerator.evaluateColor(srgb: $0, recipe: recipe) }
            signatures.append((engine, outs))
        }

        // 2. 任意两条不同管线在完全相同的中性参数下都必须有显著可测的色彩/影调结构差异
        for i in 0..<signatures.count {
            for j in (i + 1)..<signatures.count {
                let (eA, outA) = signatures[i]
                let (eB, outB) = signatures[j]
                let maxDiff = zip(outA, outB).map { simd_distance($0, $1) }.max() ?? 0
                #expect(maxDiff > 0.015, "管线 \(eA.asciiIdentifier) 与 \(eB.asciiIdentifier) 在相同中性参数下差异过小: \(maxDiff)")
            }
        }
    }

    @Test("校验各品牌专属色彩物理机制：富士二维明度色相扭转、红压制与FX Blue、理光三次亮度曲线、柯达RA-4与K-14减色透射")
    func brandPipelineSpecificColorPhysicsSignatures() {
        var stdRecipe = FilmRecipe.neutral
        stdRecipe.pipeline = .standard

        // 1. 富士 Classic Neg.：暗部绿向冷翠青（更强 B/G 偏青）的扭转显著强于亮部树叶绿
        var cnRecipe = FilmRecipe.neutral
        cnRecipe.pipeline = .fujiClassicNeg
        let darkGreenIn = SIMD3<Float>(0.14, 0.34, 0.16)
        let brightGreenIn = SIMD3<Float>(0.56, 0.84, 0.50)
        let darkGreenStd = CubeLUTGenerator.evaluateColor(srgb: darkGreenIn, recipe: stdRecipe)
        let darkGreenCN = CubeLUTGenerator.evaluateColor(srgb: darkGreenIn, recipe: cnRecipe)
        let brightGreenStd = CubeLUTGenerator.evaluateColor(srgb: brightGreenIn, recipe: stdRecipe)
        let brightGreenCN = CubeLUTGenerator.evaluateColor(srgb: brightGreenIn, recipe: cnRecipe)
        let darkCyanShift = (darkGreenCN.z - darkGreenCN.x) - (darkGreenStd.z - darkGreenStd.x)
        let brightCyanShift = (brightGreenCN.z - brightGreenCN.x) - (brightGreenStd.z - brightGreenStd.x)
        #expect(darkCyanShift > brightCyanShift + 0.015, "Classic Neg. 暗部绿冷翠偏移(\(darkCyanShift))应显著强于亮部绿(\(brightCyanShift))")

        // 2. 富士 Classic Chrome：选择性压制高饱和红色纯度 + Color Chrome FX Blue 压深蓝天明度
        var ccRecipe = FilmRecipe.neutral
        ccRecipe.pipeline = .fujiClassicChrome
        let vividRed = SIMD3<Float>(0.84, 0.22, 0.20)
        let redStd = CubeLUTGenerator.evaluateColor(srgb: vividRed, recipe: stdRecipe)
        let redCC = CubeLUTGenerator.evaluateColor(srgb: vividRed, recipe: ccRecipe)
        let redSpreadStd = redStd.x - max(redStd.y, redStd.z)
        let redSpreadCC = redCC.x - max(redCC.y, redCC.z)
        #expect(redSpreadCC < redSpreadStd - 0.04, "Classic Chrome 应选择性收敛红轴饱和度")

        let vividBlue = SIMD3<Float>(0.14, 0.44, 0.88)
        let blueStd = CubeLUTGenerator.evaluateColor(srgb: vividBlue, recipe: stdRecipe)
        let blueCC = CubeLUTGenerator.evaluateColor(srgb: vividBlue, recipe: ccRecipe)
        let blueLumaStd = 0.229 * blueStd.x + 0.692 * blueStd.y + 0.079 * blueStd.z
        let blueLumaCC = 0.229 * blueCC.x + 0.692 * blueCC.y + 0.079 * blueCC.z
        #expect(blueLumaCC < blueLumaStd - 0.025, "Classic Chrome FX Blue 应压深高饱和蓝天明度")

        // 3. 理光正片 ISP：三次多项式曲线(pivot=0.44)压紧暗部同时提亮中亮通透度
        var grPosRecipe = FilmRecipe.neutral
        grPosRecipe.pipeline = .ricohPositive
        let grShadow = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(repeating: 0.22), recipe: grPosRecipe).y
        let grUpper = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(repeating: 0.72), recipe: grPosRecipe).y
        #expect(grShadow < 0.21, "GR Positive 暗部应低于线性基准: \(grShadow)")
        #expect(grUpper > 0.73, "GR Positive 中亮部应高于线性基准: \(grUpper)")

        // 4. 柯达 Portra 400 (E-4050 + Endura RA-4) vs Kodachrome 64 (E-88 K-14 反转片)：
        //    两者在 18% 中灰均严格锚定在 ~0.46 附近；而在暗部 (0.20) 与亮部 (0.80)，Portra 负片印相保留更多暗部与柔顺高光宽容度，
        //    Kodachrome 64 反转片在暗部下潜更深、且高饱和红/蓝经 K-14 减色染料吸收后呈现更深邃的光学密度（更低明度）
        var portraRecipe = FilmRecipe.neutral
        portraRecipe.pipeline = .kodakPortraRA4
        var k14Recipe = FilmRecipe.neutral
        k14Recipe.pipeline = .kodakKodachromeK14

        let portraMid = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(repeating: 0.46), recipe: portraRecipe).y
        let k14Mid = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(repeating: 0.46), recipe: k14Recipe).y
        #expect(abs(portraMid - 0.46) < 0.03, "Portra 400 中灰锚定偏离: \(portraMid)")
        #expect(abs(k14Mid - 0.46) < 0.03, "Kodachrome 64 中灰锚定偏离: \(k14Mid)")

        let portraShadow = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(repeating: 0.20), recipe: portraRecipe).y
        let k14Shadow = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(repeating: 0.20), recipe: k14Recipe).y
        #expect(portraShadow > k14Shadow + 0.015, "Portra 400 负片暗部宽容度(\(portraShadow))应高于 Kodachrome 64 反转片(\(k14Shadow))")

        let portraRed = CubeLUTGenerator.evaluateColor(srgb: vividRed, recipe: portraRecipe)
        let k14Red = CubeLUTGenerator.evaluateColor(srgb: vividRed, recipe: k14Recipe)
        let portraRedLuma = 0.229 * portraRed.x + 0.692 * portraRed.y + 0.079 * portraRed.z
        let k14RedLuma = 0.229 * k14Red.x + 0.692 * k14Red.y + 0.079 * k14Red.z
        #expect(k14RedLuma < portraRedLuma - 0.03, "Kodachrome 64 减色染料高饱和红应比 Portra 负片更深邃浓重: \(k14RedLuma) vs \(portraRedLuma)")

        // 5. 理光 GR III 高反差黑白 (DPReview ColorChecker 实测灰阶)：严格无色且暗部深邃下潜
        var bwRecipe = FilmRecipe.neutral
        bwRecipe.pipeline = .ricohHiBW
        let bwDark = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(repeating: 0.20), recipe: bwRecipe)
        #expect(abs(bwDark.x - bwDark.y) < 1e-5 && abs(bwDark.y - bwDark.z) < 1e-5)
        #expect(bwDark.y < 0.04, "GR III Hi-BW 暗部下潜应贴合实测 ColorChecker 基准 (~0.016): \(bwDark.y)")

        // 6. 校验 PCHIP 保单调样条精确过实测节点且在全部实测数据表上零过冲、严格单调
        #expect(abs(EmpiricalFilmData.fujiClassicChromeRelativeTone.evaluate(0.25) - 0.22688) < 1e-4)
        #expect(abs(EmpiricalFilmData.ricohGR3PositiveLuma.evaluate(0.50) - 0.48348) < 1e-4)
        #expect(abs(EmpiricalFilmData.ricohGR3NegativeLuma.evaluate(0.50) - 0.55650) < 1e-4)
        #expect(abs(EmpiricalFilmData.ricohGR3HiBWLuma.evaluate(122.0 / 255.0) - (70.0 / 255.0)) < 0.005)
    }

    @Test("空间光学管线按流派差异化：黑白光晕/颗粒绝不渗红、Portra 极高光呈现红橙片基光泽、GR 正片微反差增强锐利边界")
    func spatialOpticalPipelineDiffersByBrandAndMonochromeNeverLeaksRedHalation() throws {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let w = 160
        let h = 160
        let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        // 深灰背景 + 中央高亮白块（同时测试锐利边缘微反差与极高光片基光晕）
        ctx.setFillColor(red: 0.22, green: 0.22, blue: 0.22, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 56, y: 56, width: 48, height: 48))
        let testCG = try #require(ctx.makeImage())

        let pipeline = FilmRenderPipeline()

        // 1. GR Hi-BW 开启强光晕 + 颗粒：全图必须保持严格无色（绝不能出现红色光晕污染）
        var bwRecipe = BuiltinPresets.ricohMoriyamaBW.recipe
        bwRecipe.halationAmount = 0.60
        bwRecipe.grainIntensity = 0.45
        let bwOut = try #require(pipeline.renderGradedCGImage(from: testCG, recipe: bwRecipe, lutDimension: 17))
        for sy in stride(from: 44, through: 116, by: 4) {
            for sx in stride(from: 44, through: 116, by: 4) {
                let px = sampleRGBA(of: bwOut, x: sx, y: sy)
                let spread = max(abs(Int(px.r) - Int(px.g)), abs(Int(px.g) - Int(px.b)))
                #expect(spread <= 1, "黑白管线在 (\(sx),\(sy)) 渗入偏色: \(px)")
            }
        }

        // 2. Portra 400 开启片基光晕：纯白高亮块外缘应呈现暖红橙物理片基散射 (R > B)
        var portraRecipe = BuiltinPresets.kodakPortra400.recipe
        portraRecipe.halationAmount = 0.55
        let portraOut = try #require(pipeline.renderGradedCGImage(from: testCG, recipe: portraRecipe, lutDimension: 17))
        let haloPx = sampleRGBA(of: portraOut, x: 53, y: 80) // 紧贴纯白块左侧 3px 处
        #expect(Int(haloPx.r) > Int(haloPx.b) + 12, "Portra 400 极高光外缘未产生红橙片基光晕: \(haloPx)")

        // 3. GR Positive 固有 28mm 微反差：白块外缘暗侧更压实（或亮侧更提亮），产生清晰的边缘局部反差增益
        let grRecipe = BuiltinPresets.ricohPositive.recipe
        let ciIn = CIImage(cgImage: testCG)
        let grNoSpatial = pipeline.applyFilmRecipe(to: ciIn, recipe: grRecipe, lutDimension: 17, applySpatialEffects: false)
        let grWithSpatial = pipeline.applyFilmRecipe(to: ciIn, recipe: grRecipe, lutDimension: 17, applySpatialEffects: true)
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let cgNoSpatial = try #require(pipeline.ciContext.createCGImage(grNoSpatial, from: rect, format: .RGBA8, colorSpace: pipeline.outputColorSpace))
        let cgWithSpatial = try #require(pipeline.ciContext.createCGImage(grWithSpatial, from: rect, format: .RGBA8, colorSpace: pipeline.outputColorSpace))

        let darkEdgeNo = sampleRGBA(of: cgNoSpatial, x: 55, y: 80)
        let darkEdgeYes = sampleRGBA(of: cgWithSpatial, x: 55, y: 80)
        #expect(darkEdgeYes.g < darkEdgeNo.g, "GR Positive 空间微反差未增强锐利边缘暗侧咬合: \(darkEdgeYes) vs \(darkEdgeNo)")
    }

    @Test("配方管线字段 JSON 向后兼容解码、全管线序列化往返、.cube 头部标识与 EXIF Engine 字段写入")
    func recipePipelineSerializationBackwardCompatAndExifCubeExport() throws {
        // 1. 旧版无 pipeline 字段的彩色 / 黑白 JSON 向后兼容
        let legacyColorJSON = #"{"exposureEV":0.1,"contrast":0.2,"isMonochrome":false}"#.data(using: .utf8)!
        let decodedColor = try JSONDecoder().decode(FilmRecipe.self, from: legacyColorJSON)
        #expect(decodedColor.pipeline == .standard)

        let legacyMonoJSON = #"{"contrast":0.5,"isMonochrome":true}"#.data(using: .utf8)!
        let decodedMono = try JSONDecoder().decode(FilmRecipe.self, from: legacyMonoJSON)
        #expect(decodedMono.pipeline == .ricohHiBW)

        // 2. 全部 8 种管线往返编解码与 .cube 头部标识
        for engine in FilmColorPipeline.allCases {
            var recipe = FilmRecipe.neutral
            recipe.pipeline = engine
            let data = try JSONEncoder().encode(recipe)
            let roundTripped = try JSONDecoder().decode(FilmRecipe.self, from: data)
            #expect(roundTripped.pipeline == engine)

            let cubeText = CubeLUTGenerator.exportAdobeCubeString(title: engine.rawValue, recipe: recipe, dimension: 8)
            #expect(cubeText.contains("# Pipeline: \(engine.asciiIdentifier)"))
        }

        // 3. EXIF UserComment 包含 Engine 字段并可被 PhotoFileInspector 准确解析
        let meta = PhotoCaptureMetadata(
            presetName: BuiltinPresets.kodakPortra400.name,
            recipe: BuiltinPresets.kodakPortra400.recipe
        )
        #expect(meta.makeUserComment().contains("Engine: Kodak-C41-DIR-RA4-Print"))
    }

    @Test("点测白平衡解算器对单通道高光溢出（如暖灯下红通道截断）返回过曝保护")
    func spotWhiteBalanceRejectsSingleChannelClip() {
        let baseGains = SIMD3<Float>(2.0, 1.0, 1.6)
        let warmClipped = WhiteBalanceSpotSolver.solveNeutralizingGains(
            currentGains: baseGains,
            sampledLinearRGB: SIMD3<Float>(0.992, 0.62, 0.28),
            maxGain: 4.0
        )
        #expect(warmClipped == .clippedHighlights)
    }

    @Test("CapturePipelineConfig 向后兼容解码 exportFormat 并在 JPG 往返编解码中保持一致")
    func capturePipelineConfigExportFormatSerializationAndLegacyDecode() throws {
        let legacyJSON = #"{"formatMode":"HEIF","qualityMode":"BALANCED","viewfinderStabilization":"OFF"}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(CapturePipelineConfig.self, from: legacyJSON)
        #expect(decodedLegacy.exportFormat == .heic)

        var jpegConfig = CapturePipelineConfig()
        jpegConfig.exportFormat = .jpeg
        let encoded = try JSONEncoder().encode(jpegConfig)
        let roundTripped = try JSONDecoder().decode(CapturePipelineConfig.self, from: encoded)
        #expect(roundTripped.exportFormat == .jpeg)
        #expect(roundTripped.exportFormat.fileExtension == "jpg")
        #expect(roundTripped.exportFormat.shortBadge == "JPG")
    }

    @Test("端到端 JPG 直出（SDR 与 HDR Gain Map）与按需 HEIC→JPG 导出完整保留 Display P3、EXIF/GPS 与直通特性")
    func endToEndJPEGDevelopAndOnDemandExportPreserveP3ExifGPSAndGainMap() throws {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let linP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        let w = 160
        let h = 120
        let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        ctx.setFillColor(red: 0.24, green: 0.42, blue: 0.66, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h / 2))
        ctx.setFillColor(red: 0.94, green: 0.90, blue: 0.84, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: h / 2, width: w, height: h / 2))
        let cg = try #require(ctx.makeImage())

        let sourceMeta: [String: Any] = [
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifLensModel as String: "iPhone 16 Pro back camera 6.765mm f/1.78"
            ],
            kCGImagePropertyTIFFDictionary as String: [
                kCGImagePropertyTIFFMake as String: "Apple",
                kCGImagePropertyTIFFModel as String: "iPhone 16 Pro"
            ],
            kCGImagePropertyGPSDictionary as String: PhotoLocationMetadata(
                latitude: 35.6595,
                longitude: 139.7004
            ).makeGPSDictionary()
        ]
        let inputData = try #require(FilmRenderPipeline.encodeCGImage(cg, utType: .jpeg, quality: 0.95, metadata: sourceMeta))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GRFilmJPGTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PresetStore(storageDirectory: tempDir, lutDimension: 17)
        let pipeline = FilmRenderPipeline()

        // 1. SDR 直出 JPG
        let sdrJPEGBundle = try #require(pipeline.developCapturedPhoto(
            rawOrCompressedData: inputData,
            isRAW: false,
            preset: BuiltinPresets.ricohPositive,
            store: store,
            hdrMode: .off,
            exportFormat: .jpeg
        ))
        #expect(sdrJPEGBundle.bakedFileExtension == "jpg")
        #expect(!sdrJPEGBundle.isHDR)

        let sdrJPEGSrc = try #require(CGImageSourceCreateWithData(sdrJPEGBundle.bakedData as CFData, nil))
        let sdrJPEGType = try #require(CGImageSourceGetType(sdrJPEGSrc) as String?)
        #expect(UTType(sdrJPEGType)?.conforms(to: .jpeg) == true)
        let sdrJPEGProps = try #require(CGImageSourceCopyPropertiesAtIndex(sdrJPEGSrc, 0, nil) as? [String: Any])
        #expect(sdrJPEGProps[kCGImagePropertyHasAlpha as String] == nil)
        #expect((sdrJPEGProps[kCGImagePropertyProfileName as String] as? String)?.contains("P3") == true)
        let sdrJPEGInfo = PhotoFileInspector.inspect(data: sdrJPEGBundle.bakedData, fileName: "sooc.jpg")
        #expect(sdrJPEGInfo.lensModel == "iPhone 16 Pro back camera 6.765mm f/1.78")
        #expect(abs((sdrJPEGInfo.latitude ?? 0) - 35.6595) < 1e-3)

        // 2. 已有 JPG 传入 exportImageDataAsJPEG 时必须零重压缩原样直通
        let passthrough = try #require(pipeline.exportImageDataAsJPEG(from: sdrJPEGBundle.bakedData))
        #expect(passthrough == sdrJPEGBundle.bakedData)

        // 3. SDR HEIC 按需导出为 JPG（保留 Display P3、EXIF 与 GPS）
        let sdrHEICBundle = try #require(pipeline.developCapturedPhoto(
            rawOrCompressedData: inputData,
            isRAW: false,
            preset: BuiltinPresets.ricohPositive,
            store: store,
            hdrMode: .off,
            exportFormat: .heic
        ))
        #expect(sdrHEICBundle.bakedFileExtension == "heic")
        let exportedFromSDRHEIC = try #require(pipeline.exportImageDataAsJPEG(
            from: sdrHEICBundle.bakedData,
            preserveHDRGainMap: false
        ))
        let exportedSDRSrc = try #require(CGImageSourceCreateWithData(exportedFromSDRHEIC as CFData, nil))
        let exportedSDRType = try #require(CGImageSourceGetType(exportedSDRSrc) as String?)
        #expect(UTType(exportedSDRType)?.conforms(to: .jpeg) == true)
        let exportedSDRProps = try #require(CGImageSourceCopyPropertiesAtIndex(exportedSDRSrc, 0, nil) as? [String: Any])
        #expect((exportedSDRProps[kCGImagePropertyProfileName as String] as? String)?.contains("P3") == true)
        let exportedSDRInfo = PhotoFileInspector.inspect(data: exportedFromSDRHEIC, fileName: "exported_sdr.jpg")
        #expect(exportedSDRInfo.lensModel == "iPhone 16 Pro back camera 6.765mm f/1.78")
        #expect(abs((exportedSDRInfo.latitude ?? 0) - 35.6595) < 1e-3)

        // 4. HDR Gain Map 直出 JPG + HDR HEIC→JPG 转换（macOS 15+）
        if #available(macOS 15.0, *) {
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            let midBase = CIImage(color: CIColor(red: 0.22, green: 0.20, blue: 0.18, alpha: 1.0, colorSpace: linP3)!).cropped(to: rect)
            let hiSDR = CIImage(color: CIColor(red: 0.92, green: 0.88, blue: 0.82, alpha: 1.0, colorSpace: linP3)!)
                .cropped(to: CGRect(x: 0, y: h / 2, width: w, height: h / 2))
            let sdrBaseCI = hiSDR.composited(over: midBase).settingProperties(sourceMeta)

            let hiHDR = CIImage(color: CIColor(red: 2.5, green: 2.3, blue: 2.0, alpha: 1.0, colorSpace: linP3)!)
                .cropped(to: CGRect(x: 0, y: h / 2, width: w, height: h / 2))
            let hdrSourceCI = hiHDR.composited(over: midBase)

            let qualityKey = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
            let hdrInputHEIC = try #require(pipeline.ciContext.heifRepresentation(
                of: sdrBaseCI,
                format: .RGBA8,
                colorSpace: p3,
                options: [qualityKey: 0.95, .hdrImage: hdrSourceCI]
            ))

            let hdrJPEGBundle = try #require(pipeline.developCapturedPhoto(
                rawOrCompressedData: hdrInputHEIC,
                isRAW: false,
                preset: BuiltinPresets.ricohPositive,
                store: store,
                hdrMode: .standard,
                exportFormat: .jpeg
            ))
            #expect(hdrJPEGBundle.bakedFileExtension == "jpg")
            #expect(hdrJPEGBundle.isHDR)

            let hdrJPEGSrc = try #require(CGImageSourceCreateWithData(hdrJPEGBundle.bakedData as CFData, nil))
            let hdrJPEGType = try #require(CGImageSourceGetType(hdrJPEGSrc) as String?)
            #expect(UTType(hdrJPEGType)?.conforms(to: .jpeg) == true)
            let hdrJPEGInfo = PhotoFileInspector.inspect(data: hdrJPEGBundle.bakedData, fileName: "hdr_sooc.jpg")
            #expect(hdrJPEGInfo.isHDR)
            #expect(hdrJPEGInfo.hasHDRGainMap)
            #expect(hdrJPEGInfo.lensModel == "iPhone 16 Pro back camera 6.765mm f/1.78")
            #expect(abs((hdrJPEGInfo.latitude ?? 0) - 35.6595) < 1e-3)

            // HDR HEIC -> 按需导出 JPG 同样保留 ISO Gain Map、P3 与 EXIF/GPS
            let hdrHEICBundle = try #require(pipeline.developCapturedPhoto(
                rawOrCompressedData: hdrInputHEIC,
                isRAW: false,
                preset: BuiltinPresets.ricohPositive,
                store: store,
                hdrMode: .standard,
                exportFormat: .heic
            ))
            let exportedHDRJPG = try #require(pipeline.exportImageDataAsJPEG(
                from: hdrHEICBundle.bakedData,
                preserveHDRGainMap: true
            ))
            let exportedHDRSrc = try #require(CGImageSourceCreateWithData(exportedHDRJPG as CFData, nil))
            let exportedHDRType = try #require(CGImageSourceGetType(exportedHDRSrc) as String?)
            #expect(UTType(exportedHDRType)?.conforms(to: .jpeg) == true)
            let exportedHDRInfo = PhotoFileInspector.inspect(data: exportedHDRJPG, fileName: "exported_hdr.jpg")
            #expect(exportedHDRInfo.isHDR)
            #expect(exportedHDRInfo.hasHDRGainMap)
            #expect(exportedHDRInfo.lensModel == "iPhone 16 Pro back camera 6.765mm f/1.78")
            #expect(abs((exportedHDRInfo.latitude ?? 0) - 35.6595) < 1e-3)
        }
    }

    @Test("LinearRAWConditionerKernel：<0 超P3软回缩、0..0.80 比特直通、>0.80 C² 软肩高光压缩与 GPU/CPU 严格一致")
    func linearRAWConditionerSoftGamutSoftKneeAndGPUCPUParity() throws {
        let workingCS = try #require(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        let gpuCtx = CIContext(options: [.workingColorSpace: workingCS, .workingFormat: CIFormat.RGBAf])
        let cpuCtx = CIContext(options: [
            .workingColorSpace: workingCS,
            .workingFormat: CIFormat.RGBAf,
            .useSoftwareRenderer: true
        ])

        let identitySamples: [SIMD3<Float>] = [
            SIMD3<Float>(0.0, 0.0, 0.0),
            SIMD3<Float>(0.02, 0.02, 0.02),
            SIMD3<Float>(0.18, 0.18, 0.18),
            SIMD3<Float>(0.45, 0.25, 0.16),
            SIMD3<Float>(0.799, 0.58, 0.42)
        ]
        for s in identitySamples {
            let out = LinearRAWConditionerKernel.conditionLinearPixel(s, knee: 0.80, desaturation: 0.45, compressHighlights: true)
            #expect(simd_distance(out, s) < 1e-6, "低于拐点 0.80 的像素不应被改动: \(s) -> \(out)")
        }

        let outOfGamut = SIMD3<Float>(-0.35, 0.80, -0.10)
        let lumaIn = 0.22897456 * outOfGamut.x + 0.69173852 * outOfGamut.y + 0.07928691 * outOfGamut.z
        let recovered = LinearRAWConditionerKernel.conditionLinearPixel(outOfGamut, knee: 0.80, desaturation: 0.45, compressHighlights: false)
        let lumaOut = 0.22897456 * recovered.x + 0.69173852 * recovered.y + 0.07928691 * recovered.z
        #expect(recovered.x >= 0 && recovered.y >= 0 && recovered.z >= 0)
        #expect(abs(lumaOut - lumaIn) < 1e-4, "超 P3 软回缩破坏了亮度守恒: \(lumaIn) -> \(lumaOut)")
        #expect(recovered.y > recovered.x + 0.15 && recovered.y > recovered.z + 0.15)

        let nanOut = LinearRAWConditionerKernel.conditionLinearPixel(SIMD3<Float>(.nan, .infinity, -0.5), knee: 0.80, desaturation: 0.45, compressHighlights: true)
        #expect(nanOut.x.isFinite && nanOut.y.isFinite && nanOut.z.isFinite)

        let hdrStops: [Float] = [0.80, 0.90, 1.00, 1.25, 1.50, 2.00, 3.00, 4.00, 6.00, 8.00]
        var prevPeak: Float = 0.0
        for v in hdrStops {
            let out = LinearRAWConditionerKernel.conditionLinearPixel(SIMD3<Float>(repeating: v), knee: 0.80, desaturation: 0.45, compressHighlights: true)
            #expect(abs(out.x - out.y) < 1e-6 && abs(out.y - out.z) < 1e-6, "单色灰阶高光压缩发生偏色: \(out)")
            #expect(out.x > prevPeak, "高光软肩非严格单调递增: v=\(v) -> \(out.x) <= \(prevPeak)")
            #expect(out.x < 1.0, "软肩输出应平顺渐近于 1.0 而不超出 LUT 域: \(out.x)")
            prevPeak = out.x
        }
        let paperWhite = LinearRAWConditionerKernel.conditionLinearPixel(SIMD3<Float>(repeating: 1.0), knee: 0.80, desaturation: 0.45, compressHighlights: true)
        #expect(paperWhite.x > 0.91, "1.0 纸白线性输出应保持清亮 (>0.91 -> P3 >0.96): \(paperWhite.x)")

        let testPatches: [SIMD3<Float>] = [
            SIMD3<Float>(0.02, 0.02, 0.02),
            SIMD3<Float>(0.18, 0.18, 0.18),
            SIMD3<Float>(-0.25, 0.72, -0.08),
            SIMD3<Float>(0.75, 0.52, 0.38),
            SIMD3<Float>(1.00, 1.00, 1.00),
            SIMD3<Float>(2.40, 0.72, 0.18),
            SIMD3<Float>(0.45, 1.05, 2.20),
            SIMD3<Float>(4.00, 4.00, 4.00)
        ]
        var floats = [Float](repeating: 0, count: testPatches.count * 4)
        for (i, p) in testPatches.enumerated() {
            floats[i * 4 + 0] = p.x
            floats[i * 4 + 1] = p.y
            floats[i * 4 + 2] = p.z
            floats[i * 4 + 3] = 1.0
        }
        let rawData = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        let inputCI = CIImage(
            bitmapData: rawData,
            bytesPerRow: testPatches.count * 4 * MemoryLayout<Float>.size,
            size: CGSize(width: testPatches.count, height: 1),
            format: .RGBAf,
            colorSpace: workingCS
        )

        func readRow(_ img: CIImage, using context: CIContext) -> [SIMD3<Float>] {
            var buf = [Float](repeating: 0, count: testPatches.count * 4)
            context.render(
                img,
                toBitmap: &buf,
                rowBytes: testPatches.count * 4 * MemoryLayout<Float>.size,
                bounds: CGRect(x: 0, y: 0, width: testPatches.count, height: 1),
                format: .RGBAf,
                colorSpace: workingCS
            )
            return (0..<testPatches.count).map { SIMD3<Float>(buf[$0 * 4], buf[$0 * 4 + 1], buf[$0 * 4 + 2]) }
        }

        let sdrCI = LinearRAWConditionerKernel.applySDRCondition(to: inputCI, knee: 0.80, desaturation: 0.45)
        let hdrCI = LinearRAWConditionerKernel.applyGamutOnly(to: inputCI)
        let gpuSDR = readRow(sdrCI, using: gpuCtx)
        let cpuSDR = readRow(sdrCI, using: cpuCtx)
        let gpuHDR = readRow(hdrCI, using: gpuCtx)
        let cpuHDR = readRow(hdrCI, using: cpuCtx)

        for i in 0..<testPatches.count {
            let expectedSDR = LinearRAWConditionerKernel.conditionLinearPixel(testPatches[i], knee: 0.80, desaturation: 0.45, compressHighlights: true)
            let expectedHDR = LinearRAWConditionerKernel.conditionLinearPixel(testPatches[i], knee: 0.80, desaturation: 0.0, compressHighlights: false)
            #expect(simd_distance(gpuSDR[i], cpuSDR[i]) < 1e-3, "SDR GPU/CPU 偏差超标 @\(i): \(gpuSDR[i]) vs \(cpuSDR[i])")
            #expect(simd_distance(gpuSDR[i], expectedSDR) < 1e-3, "SDR GPU 与参考解析偏差 @\(i)")
            #expect(simd_distance(gpuHDR[i], cpuHDR[i]) < 1e-3, "HDR GamutOnly GPU/CPU 偏差超标 @\(i)")
            #expect(simd_distance(gpuHDR[i], expectedHDR) < 1e-3, "HDR GamutOnly 与参考解析偏差 @\(i)")
        }
        #expect(simd_distance(gpuSDR[1], gpuHDR[1]) < 1e-5)
        #expect(simd_distance(gpuSDR[3], gpuHDR[3]) < 1e-5)
        #expect(abs(gpuHDR[7].x - 4.0) < 1e-3)
        #expect(gpuSDR[7].x > 0.99 && gpuSDR[7].x < 1.0)
        #expect(gpuSDR[5].x < 1.0 && gpuSDR[5].y > 0.35 && gpuSDR[5].x > gpuSDR[5].y && gpuSDR[5].y > gpuSDR[5].z)
    }

    @Test("RAWDecodeProfile：零双重锐化、修复 boostShadowAmount 中性 1.0、ISO 自适应彩噪、单遍 SDR/HDR LTM 一致与向后兼容")
    func rawDecodeProfileISOAdaptiveZeroDoubleSharpeningAndModeCompat() throws {
        let isoLevels: [Float] = [50, 100, 400, 800, 1600, 3200, 6400]
        var prevBayerColorNR: Float = 0.0

        for iso in isoLevels {
            let p = RAWDecodeProfile.resolve(
                isProRAW: false,
                mode: .cleanFilmic,
                pipeline: .ricohPositive,
                iso: iso,
                hdrMode: .standard
            )
            #expect(p.sharpnessAmount == 0.0)
            #expect(p.contrastAmount == 0.0)
            #expect(p.detailAmount == 0.0)
            #expect(p.boostShadowAmount == 1.0, "CIRAWFilter 中 1.0 才是暗部中性，绝不能设回 0.0 压黑暗部")
            #expect(p.extendedDynamicRangeAmount >= 1.0)
            #expect(p.colorNoiseReductionAmount >= prevBayerColorNR - 1e-5)
            prevBayerColorNR = p.colorNoiseReductionAmount
        }
        let bayerISO100 = RAWDecodeProfile.resolve(isProRAW: false, mode: .cleanFilmic, pipeline: .ricohPositive, iso: 100, hdrMode: .off)
        let bayerISO3200 = RAWDecodeProfile.resolve(isProRAW: false, mode: .cleanFilmic, pipeline: .ricohPositive, iso: 3200, hdrMode: .off)
        #expect(bayerISO3200.colorNoiseReductionAmount > bayerISO100.colorNoiseReductionAmount + 0.30)

        let proSDR = RAWDecodeProfile.resolve(isProRAW: true, mode: .cleanFilmic, pipeline: .ricohPositive, iso: 200, hdrMode: .off)
        let proHDR = RAWDecodeProfile.resolve(isProRAW: true, mode: .cleanFilmic, pipeline: .ricohPositive, iso: 200, hdrMode: .vivid)
        #expect(proSDR.localToneMapAmount == proHDR.localToneMapAmount)
        #expect(proHDR.extendedDynamicRangeAmount > proSDR.extendedDynamicRangeAmount)

        let bayerGR = RAWDecodeProfile.resolve(isProRAW: false, mode: .cleanFilmic, pipeline: .ricohPositive, iso: 100, hdrMode: .off)
        let bayerPortra = RAWDecodeProfile.resolve(isProRAW: false, mode: .cleanFilmic, pipeline: .kodakPortraRA4, iso: 100, hdrMode: .off)
        #expect(bayerPortra.boostAmount < bayerGR.boostAmount)

        let proGR = RAWDecodeProfile.resolve(isProRAW: true, mode: .cleanFilmic, pipeline: .ricohPositive, iso: 100, hdrMode: .off)
        let proPortra = RAWDecodeProfile.resolve(isProRAW: true, mode: .cleanFilmic, pipeline: .kodakPortraRA4, iso: 100, hdrMode: .off)
        #expect(proPortra.localToneMapAmount < proGR.localToneMapAmount)

        let pureBayer = RAWDecodeProfile.resolve(isProRAW: false, mode: .pureLinear, pipeline: .kodakKodachromeK14, iso: 400, hdrMode: .standard)
        let purePro = RAWDecodeProfile.resolve(isProRAW: true, mode: .pureLinear, pipeline: .kodakKodachromeK14, iso: 400, hdrMode: .standard)
        #expect(pureBayer.boostAmount == 0.0 && pureBayer.luminanceNoiseReductionAmount == 0.0)
        #expect(purePro.localToneMapAmount == 0.0 && purePro.boostAmount == 0.0 && purePro.luminanceNoiseReductionAmount == 0.0)

        let legacyJSON = #"{"formatMode":"RAW","qualityMode":"BALANCED"}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(CapturePipelineConfig.self, from: legacyJSON)
        #expect(decodedLegacy.formatMode == .bayerRAW)
        #expect(decodedLegacy.rawDevelopMode == .cleanFilmic)

        let pureConfig = CapturePipelineConfig(formatMode: .proRAW, rawDevelopMode: .pureLinear)
        let roundTrip = try JSONDecoder().decode(CapturePipelineConfig.self, from: try JSONEncoder().encode(pureConfig))
        #expect(roundTrip.rawDevelopMode == .pureLinear)

        let rawMeta = PhotoCaptureMetadata(
            presetName: BuiltinPresets.kodakPortra400.name,
            recipe: BuiltinPresets.kodakPortra400.recipe,
            captureFormat: .bayerRAW,
            rawDevelopMode: .pureLinear
        )
        #expect(rawMeta.makeUserComment().contains("RAW: Pure-Linear"))

        let heifMeta = PhotoCaptureMetadata(
            presetName: BuiltinPresets.kodakPortra400.name,
            recipe: BuiltinPresets.kodakPortra400.recipe,
            captureFormat: .heif,
            rawDevelopMode: .pureLinear
        )
        #expect(!heifMeta.makeUserComment().contains("RAW:"))
    }

    @Test("HDR 光学白心去饱和 (path-to-white)：SDR 零改动、黑白严格无色、高余量饱和高光柔向白心且 GPU/CPU 一致")
    func hdrPathToWhiteDesaturationAndGPUCPUParity() throws {
        let workingCS = try #require(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        let gpuCtx = CIContext(options: [.workingColorSpace: workingCS, .workingFormat: CIFormat.RGBAf])
        let cpuCtx = CIContext(options: [
            .workingColorSpace: workingCS,
            .workingFormat: CIFormat.RGBAf,
            .useSoftwareRenderer: true
        ])

        func makeSolid(_ rgb: SIMD3<Float>) -> CIImage {
            let px: [Float] = [rgb.x, rgb.y, rgb.z, 1.0]
            let data = px.withUnsafeBufferPointer { Data(buffer: $0) }
            return CIImage(bitmapData: data, bytesPerRow: 16, size: CGSize(width: 1, height: 1), format: .RGBAf, colorSpace: workingCS)
        }

        func samplePixel(_ img: CIImage, ctx: CIContext) -> SIMD3<Float> {
            var px = [Float](repeating: 0, count: 4)
            ctx.render(img, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: workingCS)
            return SIMD3<Float>(px[0], px[1], px[2])
        }

        let vividSDR = SIMD3<Float>(0.95, 0.30, 0.10)
        let baseSDR = SIMD3<Float>(0.92, 0.50, 0.30)
        let baseHDR = SIMD3<Float>(3.40, 1.85, 1.10)

        let optStd = HDRReconstructProcessorKernel.applyOptical(
            gradedSDR: makeSolid(vividSDR),
            baseSDR: makeSolid(baseSDR),
            baseHDR: makeSolid(baseHDR),
            maxHeadroom: PhotoHDRMode.standard.maxHeadroom,
            gainStrength: PhotoHDRMode.standard.gainStrength
        )
        let optVivid = HDRReconstructProcessorKernel.applyOptical(
            gradedSDR: makeSolid(vividSDR),
            baseSDR: makeSolid(baseSDR),
            baseHDR: makeSolid(baseHDR),
            maxHeadroom: PhotoHDRMode.vivid.maxHeadroom,
            gainStrength: PhotoHDRMode.vivid.gainStrength
        )
        let gpuStd = samplePixel(optStd, ctx: gpuCtx)
        let cpuStd = samplePixel(optStd, ctx: cpuCtx)
        let gpuVivid = samplePixel(optVivid, ctx: gpuCtx)
        let cpuVivid = samplePixel(optVivid, ctx: cpuCtx)

        #expect(simd_distance(gpuStd, cpuStd) < 2e-3, "Optical HDR GPU/CPU 不一致: \(gpuStd) vs \(cpuStd)")
        #expect(simd_distance(gpuVivid, cpuVivid) < 2e-3, "Optical Vivid HDR GPU/CPU 不一致: \(gpuVivid) vs \(cpuVivid)")

        let inputRelChroma = (vividSDR.x - vividSDR.z) / vividSDR.x
        let stdRelChroma = (gpuStd.x - gpuStd.z) / max(1e-5, gpuStd.x)
        let vividRelChroma = (gpuVivid.x - gpuVivid.z) / max(1e-5, gpuVivid.x)
        #expect(gpuVivid.x > gpuStd.x && gpuStd.x > 1.4, "HDR 光学高光峰值应随档位提升")
        #expect(stdRelChroma < inputRelChroma - 0.05, "标准 HDR 高光应柔向白心去饱和: \(stdRelChroma) vs \(inputRelChroma)")
        #expect(vividRelChroma < stdRelChroma - 0.02, "更高 headroom 应产生更强的光学白心去饱和: \(vividRelChroma) vs \(stdRelChroma)")

        let brightSunset = SIMD3<Float>(0.98, 0.84, 0.38)
        let sunsetRelChroma = (brightSunset.x - brightSunset.z) / brightSunset.x
        let synVivid = HDRReconstructProcessorKernel.applySynthetic(gradedSDR: makeSolid(brightSunset), syntheticHeadroom: 2.25)
        let gpuSyn = samplePixel(synVivid, ctx: gpuCtx)
        let cpuSyn = samplePixel(synVivid, ctx: cpuCtx)
        #expect(simd_distance(gpuSyn, cpuSyn) < 2e-3)
        let synRelChroma = (gpuSyn.x - gpuSyn.z) / max(1e-5, gpuSyn.x)
        #expect(gpuSyn.x > 1.45 && synRelChroma < sunsetRelChroma - 0.04, "合成 HDR 高亮区应柔向白心去饱和: peak=\(gpuSyn.x), relChroma=\(synRelChroma) vs \(sunsetRelChroma)")

        let monoSyn = samplePixel(
            HDRReconstructProcessorKernel.applySynthetic(gradedSDR: makeSolid(SIMD3<Float>(0.90, 0.90, 0.90)), syntheticHeadroom: 2.25),
            ctx: gpuCtx
        )
        #expect(abs(monoSyn.x - monoSyn.y) < 1e-4 && abs(monoSyn.y - monoSyn.z) < 1e-4)

        let darkIn = SIMD3<Float>(0.25, 0.14, 0.08)
        let darkOut = samplePixel(
            HDRReconstructProcessorKernel.applySynthetic(gradedSDR: makeSolid(darkIn), syntheticHeadroom: 2.25),
            ctx: gpuCtx
        )
        #expect(simd_distance(darkOut, darkIn) < 1e-5, "SDR 暗部与中调绝不应被 HDR path-to-white 改动")
    }

    @Test("OKLab 肤色保护：自然肤色色相与 Color Chrome 明度受阻尼保护，中性灰与高饱和红/蓝不受影响")
    func oklabSkinToneProtectionPreservesPortraitsWithoutHurtingVividRedsOrNeutral() {
        let skinSwatch = SIMD3<Float>(0.78, 0.59, 0.49)
        let vividRed   = SIMD3<Float>(0.88, 0.16, 0.14)
        let vividBlue  = SIMD3<Float>(0.14, 0.44, 0.88)
        let neutralMid = SIMD3<Float>(0.50, 0.50, 0.50)

        let skinLab = CubeLUTGenerator.linearToOKLab(CubeLUTGenerator.srgbToLinear(skinSwatch), space: .displayP3)
        let redLab  = CubeLUTGenerator.linearToOKLab(CubeLUTGenerator.srgbToLinear(vividRed), space: .displayP3)
        let skinW = CubeLUTGenerator.skinToneProtectionWeight(hue: atan2f(skinLab.z, skinLab.y), chroma: hypotf(skinLab.y, skinLab.z), L: skinLab.x)
        let redW  = CubeLUTGenerator.skinToneProtectionWeight(hue: atan2f(redLab.z, redLab.y), chroma: hypotf(redLab.y, redLab.z), L: redLab.x)
        #expect(skinW > 0.70, "自然肤色保护权重偏低: \(skinW)")
        #expect(redW < 0.05, "高饱和红不应触发肤色保护: \(redW)")

        var hueRecipe = FilmRecipe.neutral
        hueRecipe.redHueShift = 0.85
        let skinShiftOut = CubeLUTGenerator.evaluateColor(srgb: skinSwatch, recipe: hueRecipe)
        let redShiftOut  = CubeLUTGenerator.evaluateColor(srgb: vividRed, recipe: hueRecipe)
        let grayShiftOut = CubeLUTGenerator.evaluateColor(srgb: neutralMid, recipe: hueRecipe)
        #expect(abs(grayShiftOut.x - grayShiftOut.y) < 1e-4 && abs(grayShiftOut.y - grayShiftOut.z) < 1e-4)

        let skinOutLab = CubeLUTGenerator.linearToOKLab(CubeLUTGenerator.srgbToLinear(skinShiftOut), space: .displayP3)
        let redOutLab  = CubeLUTGenerator.linearToOKLab(CubeLUTGenerator.srgbToLinear(redShiftOut), space: .displayP3)
        let skinDeltaH = abs(atan2f(skinOutLab.z, skinOutLab.y) - atan2f(skinLab.z, skinLab.y))
        let redDeltaH  = abs(atan2f(redOutLab.z, redOutLab.y) - atan2f(redLab.z, redLab.y))
        #expect(skinDeltaH < redDeltaH * 0.55, "肤色色相偏移 (\(skinDeltaH)) 应受到明显阻尼保护，小于高饱和红 (\(redDeltaH))")

        var ccRecipe = FilmRecipe.neutral
        ccRecipe.colorChromeDensity = 0.85
        let skinCC = CubeLUTGenerator.evaluateColor(srgb: skinSwatch, recipe: ccRecipe)
        let blueCC = CubeLUTGenerator.evaluateColor(srgb: vividBlue, recipe: ccRecipe)
        let skinBase = CubeLUTGenerator.evaluateColor(srgb: skinSwatch, recipe: .neutral)
        let blueBase = CubeLUTGenerator.evaluateColor(srgb: vividBlue, recipe: .neutral)
        let skinLumaDrop = (0.229 * (skinBase.x - skinCC.x) + 0.692 * (skinBase.y - skinCC.y) + 0.079 * (skinBase.z - skinCC.z))
        let blueLumaDrop = (0.229 * (blueBase.x - blueCC.x) + 0.692 * (blueBase.y - blueCC.y) + 0.079 * (blueBase.z - blueCC.z))
        #expect(skinLumaDrop < 0.015, "Color Chrome 不应压暗发沉自然肤色: drop=\(skinLumaDrop)")
        #expect(blueLumaDrop > 0.035, "Color Chrome 仍应对高饱和蓝天保持深邃压暗: drop=\(blueLumaDrop)")

        let cnSkin = CubeLUTGenerator.evaluateColor(srgb: skinSwatch, recipe: BuiltinPresets.fujiClassicNeg.recipe)
        let cnSkinLab = CubeLUTGenerator.linearToOKLab(CubeLUTGenerator.srgbToLinear(cnSkin), space: .displayP3)
        let cnSkinHueDeg = atan2f(cnSkinLab.z, cnSkinLab.y) * 180.0 / .pi
        #expect(cnSkinHueDeg > 36.0 && cnSkinHueDeg < 66.0, "Classic Neg. 人像肤色应停留在自然区间内: \(cnSkinHueDeg)°")
    }
}
#endif
