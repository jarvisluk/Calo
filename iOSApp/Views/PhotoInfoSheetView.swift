#if os(iOS)
import SwiftUI
import UIKit
import MapKit
import CoreLocation
import simd
import GRFilmCore

/// 原生 iOS 系统照片风格的照片详情面板（展示 EXIF 曝光参数、机身镜头、色彩空间、胶片配方、GPS 地图与文件信息）
public struct PhotoInfoSheetView: View {
    @Environment(\.dismiss) private var dismiss

    public let item: CapturedPhotoItem
    public let captureStore: CapturedPhotoStore
    public var onRequestEdit: (() -> Void)?

    @State private var info: PhotoDetailedInfo?
    @State private var histogram: ImageHistogram?
    @State private var histogramMode: HistogramDisplayMode = .rgbOverlay
    @State private var resolvedPlaceName: String?
    @State private var isTechnicalExpanded: Bool = false

    public init(
        item: CapturedPhotoItem,
        captureStore: CapturedPhotoStore,
        onRequestEdit: (() -> Void)? = nil
    ) {
        self.item = item
        self.captureStore = captureStore
        self.onRequestEdit = onRequestEdit
    }

    private var inspectionTaskID: String {
        "\(item.id.uuidString)_r\(item.revision)"
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    headerDateBlock

                    presetSummaryCard

                    PhotoHistogramCard(
                        histogram: histogram,
                        mode: $histogramMode,
                        hdrHeadroom: info?.hdrHeadroom
                    )

                    if let info {
                        cameraExposureCard(info)

                        opticalAndFileDetailsCard(info)

                        recipeParametersCard

                        locationCard(info)

                        if !info.keywords.isEmpty || info.userComment != nil {
                            rawMetadataCard(info)
                        }
                    } else {
                        HStack(spacing: 10) {
                            ProgressView().tint(.white)
                            Text("正在读取照片 EXIF 信息…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .background(cardSurface)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 28)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("照片详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 20))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("关闭详情")
                }
            }
        }
        .preferredColorScheme(.dark)
        .task(id: inspectionTaskID) {
            async let loadedInfo = captureStore.inspectPhotoDetails(for: item)
            async let loadedHist = captureStore.computeHistogramAsync(for: item, binCount: 128)
            let resolvedInfo = await loadedInfo
            info = resolvedInfo
            histogram = await loadedHist
            resolvedPlaceName = nil
            if resolvedInfo.hasValidLocation, let lat = resolvedInfo.latitude, let lon = resolvedInfo.longitude {
                resolvedPlaceName = await reverseGeocodePlaceName(latitude: lat, longitude: lon)
            }
        }
    }

    // MARK: - 1. 顶部拍摄日期与重冲标记
    private var headerDateBlock: some View {
        let displayDate = info?.dateTimeOriginal ?? item.capturedAt
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(formattedFullDate(displayDate))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                HStack(spacing: 6) {
                    Text(formattedTimeOfDay(displayDate))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)

                    if let offset = info?.timeZoneOffset, !offset.isEmpty {
                        Text("GMT\(offset)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.white.opacity(0.08), in: Capsule())
                    }

                    if let editedAt = item.lastEditedAt {
                        Text("已重冲 · \(editedAt.formatted(date: .omitted, time: .shortened))")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color.appleCameraYellow)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.appleCameraYellow.opacity(0.14), in: Capsule())
                    }
                }
            }

            Spacer()
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    // MARK: - 2. 胶片预设卡片 + 快捷进入全屏调色
    private var presetSummaryCard: some View {
        HStack(spacing: 12) {
            InfoRecipeSwatchDots(recipe: item.recipeAtCapture)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.presetNameAtCapture)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                if let caption = info?.caption, !caption.isEmpty {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else {
                    Text(item.recipeAtCapture == .neutral ? "标准原色 · Display P3" : "胶片直出配方")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            if let onRequestEdit {
                Button {
                    Haptics.tap()
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                        onRequestEdit()
                    }
                } label: {
                    Label("调色", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color.appleCameraYellow, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(cardSurface)
    }

    // MARK: - 3. 原生系统相册风格机身与曝光参数双段卡片
    private func cameraExposureCard(_ info: PhotoDetailedInfo) -> some View {
        let telemetrySlots = buildExposureTelemetrySlots(info)

        return VStack(spacing: 0) {
            // 上半段：设备、镜头、格式徽章、尺寸与文件大小
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 8) {
                    Text(info.cameraDisplayName ?? "GR Film Cam")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    HStack(spacing: 5) {
                        badgePill(info.formatBadge, highlighted: info.formatBadge == "RAW" || info.formatBadge == "DNG")
                        if info.isHDR {
                            badgePill("HDR", highlighted: true)
                        }
                        if let profile = info.shortColorProfileName {
                            badgePill(profile, highlighted: profile == "Display P3")
                        }
                    }
                }

                if let lens = info.lensModel {
                    Text(lens)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                HStack(spacing: 6) {
                    if let mp = info.megapixelsText {
                        Text(mp)
                    }
                    if let dims = info.dimensionsText {
                        Text("·")
                        Text(dims)
                    }
                    if let size = info.formattedFileSize {
                        Text("·")
                        Text(size)
                    }
                    if let depth = info.bitDepth {
                        Text("·")
                        Text("\(depth) bit")
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .padding(14)

            Divider()
                .overlay(Color.white.opacity(0.10))

            // 下半段：ISO · 焦距 · 曝光补偿 · 光圈 · 快门
            if telemetrySlots.isEmpty {
                Text("此图像未包含传感器曝光参数")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            } else {
                HStack(spacing: 0) {
                    ForEach(Array(telemetrySlots.enumerated()), id: \.offset) { idx, slot in
                        if idx > 0 {
                            Rectangle()
                                .fill(Color.white.opacity(0.10))
                                .frame(width: 0.5, height: 22)
                        }
                        Text(slot)
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                    }
                }
                .padding(.horizontal, 6)
            }
        }
        .background(cardSurface)
    }

    // MARK: - 4. 拍摄光学与文件详情列表
    private func opticalAndFileDetailsCard(_ info: PhotoDetailedInfo) -> some View {
        let rows = buildOpticalRows(info)
        return VStack(alignment: .leading, spacing: 0) {
            sectionHeader("光学与文件参数", symbol: "camera.aperture")
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 8)

            ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                if idx > 0 {
                    Divider()
                        .overlay(Color.white.opacity(0.07))
                        .padding(.leading, 14)
                }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.label)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 10)
                    Text(row.value)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
            }
        }
        .background(cardSurface)
    }

    // MARK: - 5. 胶片配方参数摘要
    private var recipeParametersCard: some View {
        let items = buildRecipeBadges(item.recipeAtCapture)
        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader("色彩配方参数", symbol: "film")

            if items.isEmpty {
                Text("标准原色（未施加额外影调与色彩偏移）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 104), spacing: 8)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    ForEach(items, id: \.title) { entry in
                        HStack(spacing: 4) {
                            Text(entry.title)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 2)
                            Text(entry.value)
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.yellow)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(cardSurface)
    }

    // MARK: - 6. 拍摄地点与原生地图卡片
    @ViewBuilder
    private func locationCard(_ info: PhotoDetailedInfo) -> some View {
        if info.hasValidLocation, let lat = info.latitude, let lon = info.longitude {
            let coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            let region = MKCoordinateRegion(
                center: coordinate,
                span: MKCoordinateSpan(latitudeDelta: 0.008, longitudeDelta: 0.008)
            )

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    sectionHeader("拍摄地点", symbol: "mappin.and.ellipse")
                    Spacer()
                    Button {
                        openInAppleMaps(coordinate: coordinate, name: resolvedPlaceName ?? item.presetNameAtCapture)
                    } label: {
                        Label("地图中打开", systemImage: "arrow.up.right.square")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.yellow)
                    }
                    .buttonStyle(.plain)
                }

                Map(initialPosition: .region(region), interactionModes: []) {
                    Marker(resolvedPlaceName ?? "拍摄位置", coordinate: coordinate)
                        .tint(.yellow)
                }
                .mapStyle(.standard(elevation: .flat))
                .frame(height: 152)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .onTapGesture {
                    openInAppleMaps(coordinate: coordinate, name: resolvedPlaceName ?? item.presetNameAtCapture)
                }

                if let place = resolvedPlaceName, !place.isEmpty {
                    Text(place)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                }

                VStack(spacing: 6) {
                    if let coordText = info.formattedCoordinates {
                        compactMetaRow("经纬度", coordText)
                    }
                    if let alt = info.formattedAltitude {
                        compactMetaRow("海拔高度", alt)
                    }
                    if let heading = info.formattedHeading {
                        compactMetaRow("拍摄朝向", heading)
                    }
                    if let acc = info.formattedAccuracy {
                        compactMetaRow("定位精度", acc)
                    }
                }
            }
            .padding(14)
            .background(cardSurface)
        } else {
            HStack(spacing: 10) {
                Image(systemName: "location.slash")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text("未记录位置信息")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                    Text("可在相机主界面右上角菜单开启“写入拍摄位置（EXIF GPS）”")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(14)
            .background(cardSurface)
        }
    }

    // MARK: - 7. 关键词与 EXIF 原始注释（可展开）
    private func rawMetadataCard(_ info: PhotoDetailedInfo) -> some View {
        DisclosureGroup(isExpanded: $isTechnicalExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                if !info.keywords.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(info.keywords, id: \.self) { kw in
                                Text("#\(kw)")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.white.opacity(0.08), in: Capsule())
                            }
                        }
                    }
                }

                if let comment = info.userComment {
                    Text(comment)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 8)
        } label: {
            sectionHeader("EXIF 原始注释与标签", symbol: "doc.text.magnifyingglass")
        }
        .tint(.secondary)
        .padding(14)
        .background(cardSurface)
    }

    // MARK: - 辅助视图与数据装配

    private var cardSurface: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Color.white.opacity(0.07))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
            )
    }

    private func sectionHeader(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private func badgePill(_ text: String, highlighted: Bool) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundStyle(highlighted ? Color.yellow : Color.white.opacity(0.82))
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(
                highlighted ? Color.yellow.opacity(0.16) : Color.white.opacity(0.12),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
    }

    private func compactMetaRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.primary)
        }
    }

    private func buildExposureTelemetrySlots(_ info: PhotoDetailedInfo) -> [String] {
        var slots: [String] = []
        if let iso = info.formattedISO {
            slots.append(iso)
        }
        if let f35 = info.formattedFocalLength35mm {
            slots.append(f35)
        } else if let fl = info.formattedFocalLengthPhysical {
            slots.append(fl)
        }
        if let ev = info.formattedExposureBias {
            slots.append(ev)
        }
        if let f = info.formattedAperture {
            slots.append(f)
        }
        if let shutter = info.formattedShutterSpeed {
            slots.append(shutter)
        }
        return slots
    }

    private func buildOpticalRows(_ info: PhotoDetailedInfo) -> [(label: String, value: String)] {
        var rows: [(String, String)] = []

        if let wbDetail = info.userCommentField(named: "WB") {
            rows.append(("白平衡", wbDetail))
        } else if let wbMode = info.whiteBalanceMode {
            rows.append(("白平衡", wbMode))
        }

        switch (info.formattedFocalLengthPhysical, info.formattedFocalLength35mm) {
        case let (phys?, eq?):
            rows.append(("镜头焦距", "\(phys)（等效 \(eq)）"))
        case let (phys?, nil):
            rows.append(("镜头焦距", phys))
        case let (nil, eq?):
            rows.append(("等效焦距", eq))
        default:
            break
        }

        if let captionZoom = info.zoomStrategyFromCaption {
            rows.append(("变焦管线", captionZoom))
        } else if let zoomDetail = info.userCommentField(named: "Zoom"), !zoomDetail.contains("??") {
            rows.append(("变焦管线", zoomDetail))
        } else if let dz = info.digitalZoomRatio, dz > 1.01 {
            rows.append(("裁切倍率", String(format: "%.2f×", dz)))
        }

        if !item.oisStatusAtCapture.isEmpty {
            rows.append(("防抖状态", item.oisStatusAtCapture))
        }
        if let flash = info.flashDescription {
            rows.append(("闪光灯", flash))
        }
        if let metering = info.meteringModeDescription {
            rows.append(("测光模式", metering))
        }

        let colorSummary = [info.colorProfileName, info.colorModel, info.bitDepth.map { "\($0) bit" }]
            .compactMap { $0 }
            .joined(separator: " · ")
        if !colorSummary.isEmpty {
            rows.append(("色彩配置", colorSummary))
        }

        rows.append(("动态范围", info.formattedDynamicRangeSummary))

        if let formatDetail = info.userCommentField(named: "Format") {
            rows.append(("采集格式", formatDetail))
        }

        rows.append(("直出文件", item.bakedFilename))

        if let bakedSize = info.formattedFileSize {
            if let masterSize = info.formattedMasterFileSize {
                rows.append(("磁盘体积", "直出 \(bakedSize) · 副底片 \(masterSize)"))
            } else {
                rows.append(("磁盘体积", bakedSize))
            }
        }

        if let software = info.software {
            rows.append(("处理软件", software))
        }

        return rows
    }

    private struct RecipeBadgeItem {
        let title: String
        let value: String
    }

    private func buildRecipeBadges(_ r: FilmRecipe) -> [RecipeBadgeItem] {
        var list: [RecipeBadgeItem] = []
        if r.isMonochrome {
            list.append(RecipeBadgeItem(title: "模式", value: "黑白"))
        }
        if abs(r.exposureEV) > 0.005 {
            list.append(RecipeBadgeItem(title: "曝光", value: String(format: "%+.2f EV", r.exposureEV)))
        }
        if abs(r.contrast) > 0.005 {
            list.append(RecipeBadgeItem(title: "对比", value: String(format: "%+.0f", r.contrast * 100)))
        }
        if abs(r.highlightRollOff) > 0.005 {
            list.append(RecipeBadgeItem(title: "高光", value: String(format: "%+.0f", -r.highlightRollOff * 100)))
        }
        if abs(r.shadowToe) > 0.005 {
            list.append(RecipeBadgeItem(title: "暗部", value: String(format: "%+.0f", -r.shadowToe * 100)))
        }
        if abs(r.whitePoint) > 0.004 {
            list.append(RecipeBadgeItem(title: "白点", value: String(format: "%+.0f", (r.whitePoint / 0.25) * 100)))
        }
        if abs(r.blackFloorLift) > 0.003 {
            list.append(RecipeBadgeItem(title: "黑点", value: String(format: "%+.0f", (r.blackFloorLift / 0.12) * 100)))
        }
        if !r.isMonochrome {
            if abs(r.baseSaturation - 1.0) > 0.008 {
                list.append(RecipeBadgeItem(title: "饱和度", value: String(format: "%.0f%%", r.baseSaturation * 100)))
            }
            if abs(r.midtoneSaturationBoost) > 0.008 {
                list.append(RecipeBadgeItem(title: "中调饱和", value: String(format: "%+.0f", r.midtoneSaturationBoost * 100)))
            }
            if r.dirCouplerPurity > 0.008 {
                list.append(RecipeBadgeItem(title: "纯净度", value: String(format: "%.0f", r.dirCouplerPurity * 100)))
            }
            if r.colorChromeDensity > 0.008 {
                list.append(RecipeBadgeItem(title: "色彩密度", value: String(format: "%.0f", r.colorChromeDensity * 100)))
            }
        }
        if abs(r.wbTemperatureShift) > 0.008 {
            list.append(RecipeBadgeItem(title: "色温偏移", value: String(format: "%+.0f", r.wbTemperatureShift * 100)))
        }
        if abs(r.wbTintShift) > 0.008 {
            list.append(RecipeBadgeItem(title: "色调偏移", value: String(format: "%+.0f", r.wbTintShift * 100)))
        }
        if abs(r.redHueShift) > 0.008 {
            list.append(RecipeBadgeItem(title: "红相", value: String(format: "%+.0f", r.redHueShift * 100)))
        }
        if abs(r.greenHueShift) > 0.008 {
            list.append(RecipeBadgeItem(title: "绿相", value: String(format: "%+.0f", r.greenHueShift * 100)))
        }
        if abs(r.blueHueShift) > 0.008 {
            list.append(RecipeBadgeItem(title: "蓝相", value: String(format: "%+.0f", r.blueHueShift * 100)))
        }
        if simd_length(r.shadowTint) > 0.002 {
            list.append(RecipeBadgeItem(title: "暗部色调", value: SplitToneWheelMapper.describe(tint: r.shadowTint)))
        }
        if simd_length(r.highlightTint) > 0.002 {
            list.append(RecipeBadgeItem(title: "高光色调", value: SplitToneWheelMapper.describe(tint: r.highlightTint)))
        }
        if abs(r.splitBalance - 0.50) > 0.015 {
            list.append(RecipeBadgeItem(title: "分离平衡", value: String(format: "%.0f%%", r.splitBalance * 100)))
        }
        if r.vignetteAmount > 0.005 {
            list.append(RecipeBadgeItem(title: "暗角", value: String(format: "%.0f", r.vignetteAmount * 100)))
        }
        if r.grainIntensity > 0.005 {
            list.append(RecipeBadgeItem(title: "银盐颗粒", value: String(format: "%.0f", r.grainIntensity * 100)))
        }
        if r.halationAmount > 0.005 {
            list.append(RecipeBadgeItem(title: "高光红晕", value: String(format: "%.0f", r.halationAmount * 100)))
        }
        return list
    }

    private func formattedFullDate(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy年M月d日 EEEE"
        return df.string(from: date)
    }

    private func formattedTimeOfDay(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "HH:mm:ss"
        return df.string(from: date)
    }

    private func openInAppleMaps(coordinate: CLLocationCoordinate2D, name: String) {
        let placemark = MKPlacemark(coordinate: coordinate)
        let mapItem = MKMapItem(placemark: placemark)
        mapItem.name = name
        mapItem.openInMaps(launchOptions: [
            MKLaunchOptionsMapCenterKey: NSValue(mkCoordinate: coordinate)
        ])
    }

    private func reverseGeocodePlaceName(latitude: Double, longitude: Double) async -> String? {
        let location = CLLocation(latitude: latitude, longitude: longitude)
        let geocoder = CLGeocoder()
        guard let placemarks = try? await geocoder.reverseGeocodeLocation(location),
              let first = placemarks.first else {
            return nil
        }
        let parts = [
            first.administrativeArea,
            first.locality,
            first.subLocality,
            first.thoroughfare ?? first.name
        ]
        var deduped: [String] = []
        for part in parts {
            guard let text = part?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
            if !deduped.contains(text) {
                deduped.append(text)
            }
        }
        return deduped.isEmpty ? nil : deduped.joined(separator: " ")
    }
}

/// 展示当前照片色彩倾向的三色小圆点
private struct InfoRecipeSwatchDots: View {
    let recipe: FilmRecipe

    var body: some View {
        let shadow = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(0.18, 0.24, 0.34), recipe: recipe)
        let mid    = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(0.24, 0.50, 0.26), recipe: recipe)
        let warm   = CubeLUTGenerator.evaluateColor(srgb: SIMD3<Float>(0.84, 0.62, 0.44), recipe: recipe)

        HStack(spacing: -5) {
            Circle()
                .fill(Color(red: Double(shadow.x), green: Double(shadow.y), blue: Double(shadow.z)))
                .frame(width: 15, height: 15)
                .overlay(Circle().strokeBorder(.black.opacity(0.45), lineWidth: 0.7))
            Circle()
                .fill(Color(red: Double(mid.x), green: Double(mid.y), blue: Double(mid.z)))
                .frame(width: 15, height: 15)
                .overlay(Circle().strokeBorder(.black.opacity(0.45), lineWidth: 0.7))
            Circle()
                .fill(Color(red: Double(warm.x), green: Double(warm.y), blue: Double(warm.z)))
                .frame(width: 15, height: 15)
                .overlay(Circle().strokeBorder(.black.opacity(0.45), lineWidth: 0.7))
        }
        .frame(width: 36)
    }
}
#endif
