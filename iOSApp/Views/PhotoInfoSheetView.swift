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
                            Text(L10n.tr("info.loading"))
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
            .navigationTitle(L10n.tr("info.title"))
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
                    .accessibilityLabel(L10n.tr("info.close_a11y"))
                }
            }
        }
        .preferredColorScheme(.dark)
        .task(id: inspectionTaskID) {
            let loaded = await captureStore.inspectPhotoDetails(for: item)
            info = loaded
            resolvedPlaceName = nil
            if loaded.hasValidLocation, let lat = loaded.latitude, let lon = loaded.longitude {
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
                        Text(L10n.fmt("info.edited_at_fmt", editedAt.formatted(date: .omitted, time: .shortened)))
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
                Text(L10n.presetDisplayName(item.presetNameAtCapture))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                if let caption = info?.caption, !caption.isEmpty {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else {
                    Text(L10n.tr(item.recipeAtCapture == .neutral ? "info.original_subtitle" : "info.film_recipe_subtitle"))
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
                    Label(L10n.tr("common.edit"), systemImage: "slider.horizontal.3")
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
                Text(L10n.tr("info.no_exposure"))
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
            sectionHeader(L10n.tr("info.section.camera_file"), symbol: "camera.aperture")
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
            sectionHeader(L10n.tr("info.section.recipe"), symbol: "film")

            if items.isEmpty {
                Text(L10n.tr("info.standard_original"))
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
                    sectionHeader(L10n.tr("info.section.location"), symbol: "mappin.and.ellipse")
                    Spacer()
                    Button {
                        openInAppleMaps(coordinate: coordinate, name: resolvedPlaceName ?? item.presetNameAtCapture)
                    } label: {
                        Label(L10n.tr("info.open_in_maps"), systemImage: "arrow.up.right.square")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.yellow)
                    }
                    .buttonStyle(.plain)
                }

                Map(initialPosition: .region(region), interactionModes: []) {
                    Marker(resolvedPlaceName ?? L10n.tr("info.map_pin"), coordinate: coordinate)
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
                        compactMetaRow(L10n.tr("info.lat_lon"), coordText)
                    }
                    if let alt = info.formattedAltitude {
                        compactMetaRow(L10n.tr("info.altitude"), alt)
                    }
                    if let heading = info.formattedHeading {
                        compactMetaRow(L10n.tr("info.heading"), heading)
                    }
                    if let acc = info.formattedAccuracy {
                        compactMetaRow(L10n.tr("info.accuracy"), acc)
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
                    Text(L10n.tr("info.no_location"))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(L10n.tr("info.no_location_hint"))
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
            sectionHeader(L10n.tr("info.section.metadata"), symbol: "doc.text.magnifyingglass")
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
            rows.append((L10n.tr("info.wb"), wbDetail))
        } else if let wbMode = info.whiteBalanceMode {
            rows.append((L10n.tr("info.wb"), wbMode))
        }

        switch (info.formattedFocalLengthPhysical, info.formattedFocalLength35mm) {
        case let (phys?, eq?):
            rows.append((L10n.tr("info.focal_length"), L10n.fmt("info.focal_length_equiv_fmt", phys, eq)))
        case let (phys?, nil):
            rows.append((L10n.tr("info.focal_length"), phys))
        case let (nil, eq?):
            rows.append((L10n.tr("info.focal_length_35mm"), eq))
        default:
            break
        }

        if let captionZoom = info.zoomStrategyFromCaption {
            rows.append((L10n.tr("info.zoom_pipeline"), captionZoom))
        } else if let zoomDetail = info.userCommentField(named: "Zoom"), !zoomDetail.contains("??") {
            rows.append((L10n.tr("info.zoom_pipeline"), zoomDetail))
        } else if let dz = info.digitalZoomRatio, dz > 1.01 {
            rows.append((L10n.tr("info.crop_ratio"), String(format: "%.2f×", dz)))
        }

        if !item.oisStatusAtCapture.isEmpty {
            rows.append((L10n.tr("info.ois_status"), item.oisStatusAtCapture))
        }
        if let flash = info.flashDescription {
            rows.append((L10n.tr("info.flash"), flash))
        }
        if let metering = info.meteringModeDescription {
            rows.append((L10n.tr("info.metering"), metering))
        }

        let colorSummary = [info.colorProfileName, info.colorModel, info.bitDepth.map { "\($0) bit" }]
            .compactMap { $0 }
            .joined(separator: " · ")
        if !colorSummary.isEmpty {
            rows.append((L10n.tr("info.color_profile"), colorSummary))
        }

        if let engineDetail = info.userCommentField(named: "Engine") {
            rows.append((L10n.tr("info.pipeline"), engineDetail))
        }

        if let formatDetail = info.userCommentField(named: "Format") {
            rows.append((L10n.tr("info.format"), formatDetail))
        }

        rows.append((L10n.tr("info.file"), item.bakedFilename))

        if let bakedSize = info.formattedFileSize {
            if let masterSize = info.formattedMasterFileSize {
                rows.append((L10n.tr("info.file_size"), L10n.fmt("info.file_size_dual_fmt", bakedSize, masterSize)))
            } else {
                rows.append((L10n.tr("info.file_size"), bakedSize))
            }
        }

        if let software = info.software {
            rows.append((L10n.tr("info.software"), software))
        }

        return rows
    }

    private struct RecipeBadgeItem {
        let title: String
        let value: String
    }

    private func buildRecipeBadges(_ r: FilmRecipe) -> [RecipeBadgeItem] {
        var list: [RecipeBadgeItem] = []
        list.append(RecipeBadgeItem(title: L10n.tr("info.pipeline"), value: r.pipeline.shortBadge))
        if r.isMonochrome || r.pipeline.isInherentMonochrome {
            list.append(RecipeBadgeItem(title: L10n.tr("info.mode"), value: L10n.tr("info.mono")))
        }
        if abs(r.exposureEV) > 0.005 {
            list.append(RecipeBadgeItem(title: L10n.tr("ctrl.exposure"), value: String(format: "%+.2f EV", r.exposureEV)))
        }
        if abs(r.contrast) > 0.005 {
            list.append(RecipeBadgeItem(title: L10n.tr("ctrl.contrast"), value: String(format: "%+.0f", r.contrast * 100)))
        }
        if abs(r.highlightRollOff) > 0.005 {
            list.append(RecipeBadgeItem(title: L10n.tr("ctrl.highlights"), value: String(format: "%+.0f", -r.highlightRollOff * 100)))
        }
        if abs(r.shadowToe) > 0.005 {
            list.append(RecipeBadgeItem(title: L10n.tr("ctrl.shadows"), value: String(format: "%+.0f", -r.shadowToe * 100)))
        }
        if abs(r.whitePoint) > 0.004 {
            list.append(RecipeBadgeItem(title: L10n.tr("ctrl.white_point"), value: String(format: "%+.0f", (r.whitePoint / 0.25) * 100)))
        }
        if abs(r.blackFloorLift) > 0.003 {
            list.append(RecipeBadgeItem(title: L10n.tr("ctrl.black_point"), value: String(format: "%+.0f", (r.blackFloorLift / 0.12) * 100)))
        }
        if !r.isMonochrome {
            if abs(r.baseSaturation - 1.0) > 0.008 {
                list.append(RecipeBadgeItem(title: L10n.tr("ctrl.saturation"), value: String(format: "%.0f%%", r.baseSaturation * 100)))
            }
            if abs(r.midtoneSaturationBoost) > 0.008 {
                list.append(RecipeBadgeItem(title: L10n.tr("info.midtone_sat"), value: String(format: "%+.0f", r.midtoneSaturationBoost * 100)))
            }
            if r.dirCouplerPurity > 0.008 {
                list.append(RecipeBadgeItem(title: L10n.tr("info.purity"), value: String(format: "%.0f", r.dirCouplerPurity * 100)))
            }
            if r.colorChromeDensity > 0.008 {
                list.append(RecipeBadgeItem(title: L10n.tr("info.color_chrome"), value: String(format: "%.0f", r.colorChromeDensity * 100)))
            }
        }
        if abs(r.wbTemperatureShift) > 0.008 {
            list.append(RecipeBadgeItem(title: L10n.tr("info.wb_temp_shift"), value: String(format: "%+.0f", r.wbTemperatureShift * 100)))
        }
        if abs(r.wbTintShift) > 0.008 {
            list.append(RecipeBadgeItem(title: L10n.tr("info.wb_tint_shift"), value: String(format: "%+.0f", r.wbTintShift * 100)))
        }
        if abs(r.redHueShift) > 0.008 {
            list.append(RecipeBadgeItem(title: L10n.tr("info.red_hue"), value: String(format: "%+.0f", r.redHueShift * 100)))
        }
        if abs(r.greenHueShift) > 0.008 {
            list.append(RecipeBadgeItem(title: L10n.tr("info.green_hue"), value: String(format: "%+.0f", r.greenHueShift * 100)))
        }
        if abs(r.blueHueShift) > 0.008 {
            list.append(RecipeBadgeItem(title: L10n.tr("info.blue_hue"), value: String(format: "%+.0f", r.blueHueShift * 100)))
        }
        if simd_length(r.shadowTint) > 0.002 {
            list.append(RecipeBadgeItem(title: L10n.tr("info.shadow_tint"), value: SplitToneWheelMapper.describe(tint: r.shadowTint)))
        }
        if simd_length(r.highlightTint) > 0.002 {
            list.append(RecipeBadgeItem(title: L10n.tr("info.highlight_tint"), value: SplitToneWheelMapper.describe(tint: r.highlightTint)))
        }
        if abs(r.splitBalance - 0.50) > 0.015 {
            list.append(RecipeBadgeItem(title: L10n.tr("camera.split_balance"), value: String(format: "%.0f%%", r.splitBalance * 100)))
        }
        if r.vignetteAmount > 0.005 {
            list.append(RecipeBadgeItem(title: L10n.tr("info.vignette"), value: String(format: "%.0f", r.vignetteAmount * 100)))
        }
        if r.grainIntensity > 0.005 {
            list.append(RecipeBadgeItem(title: L10n.tr("info.grain"), value: String(format: "%.0f", r.grainIntensity * 100)))
        }
        if r.halationAmount > 0.005 {
            list.append(RecipeBadgeItem(title: L10n.tr("info.halation"), value: String(format: "%.0f", r.halationAmount * 100)))
        }
        return list
    }

    private func formattedFullDate(_ date: Date) -> String {
        date.formatted(.dateTime.year().month().day().weekday(.wide))
    }

    private func formattedTimeOfDay(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .standard)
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
