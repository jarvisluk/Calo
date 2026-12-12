#if os(iOS)
import SwiftUI
import Observation
import GRFilmCore

/// 独立可观察的实时直方图状态（仅由 `LiveHistogramHUDView` 订阅，避免 12Hz 刷新引发取景主视图树重建）
@MainActor
@Observable
public final class LiveHistogramModel {
    public var histogram: ImageHistogram = .empty
    public var isEnabled: Bool = true
    public var displayMode: HistogramDisplayMode = .rgbOverlay

    public init() {}
}

/// 专业 RGB 叠加 / 单通道亮度直方图渲染画布（带 25%/50%/75% 影调分区线、高光/暗部溢出警示点与 HDR 余量指示）
public struct HistogramGraphCanvas: View {
    public let histogram: ImageHistogram
    public let displayMode: HistogramDisplayMode

    public init(histogram: ImageHistogram, displayMode: HistogramDisplayMode) {
        self.histogram = histogram
        self.displayMode = displayMode
    }

    public var body: some View {
        ZStack(alignment: .top) {
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                guard w > 4, h > 4 else { return }

                // 25% / 50% / 75% 四分区细分隔线
                for frac in [0.25, 0.50, 0.75] as [CGFloat] {
                    let x = w * frac
                    var divider = Path()
                    divider.move(to: CGPoint(x: x, y: 2))
                    divider.addLine(to: CGPoint(x: x, y: h - 1))
                    ctx.stroke(divider, with: .color(.white.opacity(0.12)), lineWidth: 0.5)
                }

                switch displayMode {
                case .rgbOverlay:
                    ctx.drawLayer { layerCtx in
                        layerCtx.blendMode = .plusLighter
                        drawChannel(
                            histogram.red,
                            in: &layerCtx,
                            size: size,
                            fill: Color(red: 1.0, green: 0.28, blue: 0.28).opacity(0.60),
                            stroke: Color(red: 1.0, green: 0.36, blue: 0.36).opacity(0.92),
                            lineWidth: 0.9
                        )
                        drawChannel(
                            histogram.green,
                            in: &layerCtx,
                            size: size,
                            fill: Color(red: 0.24, green: 0.88, blue: 0.42).opacity(0.60),
                            stroke: Color(red: 0.32, green: 0.94, blue: 0.48).opacity(0.92),
                            lineWidth: 0.9
                        )
                        drawChannel(
                            histogram.blue,
                            in: &layerCtx,
                            size: size,
                            fill: Color(red: 0.28, green: 0.56, blue: 1.0).opacity(0.60),
                            stroke: Color(red: 0.36, green: 0.64, blue: 1.0).opacity(0.92),
                            lineWidth: 0.9
                        )
                    }
                    // 叠加一层轻量白色亮度轮廓，暗部/亮部交汇时更锐利清晰
                    drawStrokeOnly(
                        histogram.luminance,
                        in: &ctx,
                        size: size,
                        stroke: .white.opacity(0.62),
                        lineWidth: 0.75
                    )

                case .luminance:
                    let fillGradient = GraphicsContext.Shading.linearGradient(
                        Gradient(colors: [
                            .white.opacity(0.74),
                            .white.opacity(0.24)
                        ]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: 0, y: h)
                    )
                    let (area, line) = buildPaths(for: histogram.luminance, size: size)
                    ctx.fill(area, with: fillGradient)
                    ctx.stroke(line, with: .color(.white.opacity(0.94)), lineWidth: 1.1)
                }
            }

            // 暗部溢出 / 高光溢出 / HDR 余量微指示点
            HStack {
                if histogram.shadowClipFraction >= 0.02 {
                    Circle()
                        .fill(Color(red: 0.36, green: 0.74, blue: 1.0))
                        .frame(width: 4.5, height: 4.5)
                        .shadow(color: .black.opacity(0.6), radius: 1)
                }
                Spacer()
                if histogram.hasHDRHeadroom {
                    Circle()
                        .fill(Color.appleCameraYellow)
                        .frame(width: 4.5, height: 4.5)
                        .shadow(color: Color.appleCameraYellow.opacity(0.75), radius: 2)
                } else if histogram.highlightClipFraction >= 0.02 {
                    Circle()
                        .fill(Color(red: 1.0, green: 0.42, blue: 0.30))
                        .frame(width: 4.5, height: 4.5)
                        .shadow(color: .black.opacity(0.6), radius: 1)
                }
            }
            .padding(.horizontal, 4)
            .padding(.top, 3)
            .allowsHitTesting(false)
        }
    }

    private func drawChannel(
        _ values: [Float],
        in ctx: inout GraphicsContext,
        size: CGSize,
        fill: Color,
        stroke: Color,
        lineWidth: CGFloat
    ) {
        let (area, line) = buildPaths(for: values, size: size)
        ctx.fill(area, with: .color(fill))
        ctx.stroke(line, with: .color(stroke), lineWidth: lineWidth)
    }

    private func drawStrokeOnly(
        _ values: [Float],
        in ctx: inout GraphicsContext,
        size: CGSize,
        stroke: Color,
        lineWidth: CGFloat
    ) {
        let (_, line) = buildPaths(for: values, size: size)
        ctx.stroke(line, with: .color(stroke), lineWidth: lineWidth)
    }

    private func buildPaths(for values: [Float], size: CGSize) -> (area: Path, line: Path) {
        let n = values.count
        var area = Path()
        var line = Path()
        guard n >= 2, size.width > 0, size.height > 2 else { return (area, line) }

        let bottom = size.height
        let usableH = max(2, size.height - 3.0)
        let stepX = size.width / CGFloat(n - 1)

        var points = [CGPoint]()
        points.reserveCapacity(n)
        for i in 0..<n {
            let x = CGFloat(i) * stepX
            let v = CGFloat(min(1.0, max(0.0, values[i])))
            let y = bottom - v * usableH
            points.append(CGPoint(x: x, y: y))
        }

        line.move(to: points[0])
        for i in 1..<n {
            let prev = points[i - 1]
            let cur = points[i]
            let mid = CGPoint(x: (prev.x + cur.x) * 0.5, y: (prev.y + cur.y) * 0.5)
            line.addQuadCurve(to: mid, control: prev)
        }
        if let last = points.last {
            line.addLine(to: last)
        }

        area.addPath(line)
        area.addLine(to: CGPoint(x: size.width, y: bottom))
        area.addLine(to: CGPoint(x: 0, y: bottom))
        area.closeSubpath()

        return (area, line)
    }
}

/// 相机取景窗右上角实时直方图浮窗（仅订阅 `LiveHistogramModel`，独立于取景器主树刷新）
public struct LiveHistogramHUDView: View {
    public let model: LiveHistogramModel
    public let onToggleMode: () -> Void
    public let onSelectMode: (HistogramDisplayMode) -> Void
    public let onHide: () -> Void

    public init(
        model: LiveHistogramModel,
        onToggleMode: @escaping () -> Void,
        onSelectMode: @escaping (HistogramDisplayMode) -> Void,
        onHide: @escaping () -> Void
    ) {
        self.model = model
        self.onToggleMode = onToggleMode
        self.onSelectMode = onSelectMode
        self.onHide = onHide
    }

    public var body: some View {
        CompactHistogramHUDFrame(
            histogram: model.histogram,
            displayMode: model.displayMode,
            hdrHeadroom: model.histogram.hdrPeakHeadroom,
            onToggleMode: onToggleMode,
            onSelectMode: onSelectMode,
            onHide: onHide
        )
    }
}

/// 调色台右上角直方图浮窗（支持切换 RGB/亮度 与显示 HDR 高光余量标识）
public struct StaticHistogramHUDView: View {
    public let histogram: ImageHistogram
    @Binding public var mode: HistogramDisplayMode
    public var hdrHeadroom: Float = 1.0
    public var onHide: (() -> Void)? = nil

    public init(
        histogram: ImageHistogram,
        mode: Binding<HistogramDisplayMode>,
        hdrHeadroom: Float = 1.0,
        onHide: (() -> Void)? = nil
    ) {
        self.histogram = histogram
        self._mode = mode
        self.hdrHeadroom = hdrHeadroom
        self.onHide = onHide
    }

    public var body: some View {
        CompactHistogramHUDFrame(
            histogram: histogram,
            displayMode: mode,
            hdrHeadroom: max(hdrHeadroom, histogram.hdrPeakHeadroom),
            onToggleMode: {
                Haptics.tick()
                mode = (mode == .rgbOverlay) ? .luminance : .rgbOverlay
            },
            onSelectMode: { next in
                Haptics.tick()
                mode = next
            },
            onHide: onHide
        )
    }
}

private struct CompactHistogramHUDFrame: View {
    let histogram: ImageHistogram
    let displayMode: HistogramDisplayMode
    let hdrHeadroom: Float
    let onToggleMode: () -> Void
    let onSelectMode: (HistogramDisplayMode) -> Void
    let onHide: (() -> Void)?

    var body: some View {
        Button {
            onToggleMode()
        } label: {
            ZStack(alignment: .topLeading) {
                HistogramGraphCanvas(
                    histogram: histogram,
                    displayMode: displayMode
                )
                .padding(.horizontal, 4)
                .padding(.top, 12)
                .padding(.bottom, 3)

                HStack(spacing: 4) {
                    Text(displayMode.shortBadge)
                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.74))

                    if hdrHeadroom > 1.03 {
                        Text("HDR")
                            .font(.system(size: 8, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.appleCameraYellow)
                    }
                }
                .padding(.horizontal, 5)
                .padding(.top, 2.5)
            }
            .frame(width: 112, height: 46)
            .viewfinderScrimSurface(in: RoundedRectangle(cornerRadius: 10, style: .continuous), opacity: 0.62)
            .contentShape(Rectangle())
        }
        .buttonStyle(CameraPressButtonStyle(pressedScale: 0.95))
        .contextMenu {
            ForEach(HistogramDisplayMode.allCases, id: \.self) { m in
                Button {
                    onSelectMode(m)
                } label: {
                    HStack {
                        Text(m.displayTitle)
                        if displayMode == m {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
            if let onHide {
                Divider()
                Button(role: .destructive) {
                    onHide()
                } label: {
                    Label(L10n.tr("histogram.hide"), systemImage: "eye.slash")
                }
            }
        }
        .accessibilityLabel(L10n.fmt("histogram.a11y_fmt", displayMode.displayTitle))
    }
}

/// 照片详情页完整直方图分析卡片（暗部溢出 / 平均亮度 / 高光溢出 / HDR 余量）
public struct PhotoHistogramCard: View {
    public let histogram: ImageHistogram?
    @Binding public var mode: HistogramDisplayMode
    public var hdrHeadroom: Double? = nil

    public init(
        histogram: ImageHistogram?,
        mode: Binding<HistogramDisplayMode>,
        hdrHeadroom: Double? = nil
    ) {
        self.histogram = histogram
        self._mode = mode
        self.hdrHeadroom = hdrHeadroom
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(L10n.tr("histogram.title"), systemImage: "chart.bar.xaxis")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                HStack(spacing: 4) {
                    modePill(title: L10n.tr("histogram.rgb_short"), target: .rgbOverlay)
                    modePill(title: L10n.tr("histogram.luma_short"), target: .luminance)
                }
            }

            if let hist = histogram {
                HistogramGraphCanvas(histogram: hist, displayMode: mode)
                    .frame(height: 86)
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
                    .padding(.bottom, 2)
                    .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                    )

                let resolvedPeak = max(Double(hist.hdrPeakHeadroom), hdrHeadroom ?? 1.0)
                HStack(spacing: 0) {
                    metricCell(
                        title: L10n.tr("histogram.shadow_clip"),
                        value: String(format: "%.1f%%", hist.shadowClipFraction * 100.0),
                        tint: hist.shadowClipFraction >= 0.02 ? Color(red: 0.36, green: 0.74, blue: 1.0) : .primary
                    )
                    metricDivider
                    metricCell(
                        title: L10n.tr("histogram.mean_luma"),
                        value: String(format: "%.0f%%", hist.meanLuminance * 100.0),
                        tint: .primary
                    )
                    metricDivider
                    metricCell(
                        title: L10n.tr("histogram.highlight_clip"),
                        value: String(format: "%.1f%%", hist.highlightClipFraction * 100.0),
                        tint: hist.highlightClipFraction >= 0.02 ? Color(red: 1.0, green: 0.45, blue: 0.32) : .primary
                    )
                    if resolvedPeak > 1.03 {
                        metricDivider
                        metricCell(
                            title: L10n.tr("histogram.hdr_headroom"),
                            value: String(format: "+%.1f EV", log2(resolvedPeak)),
                            tint: Color.appleCameraYellow
                        )
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text(L10n.tr("histogram.loading"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 86)
                .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(0.07))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                )
        )
    }

    private func modePill(title: String, target: HistogramDisplayMode) -> some View {
        let selected = (mode == target)
        return Button {
            Haptics.tick()
            mode = target
        } label: {
            Text(title)
                .font(.caption2.weight(selected ? .bold : .medium))
                .foregroundStyle(selected ? .black : .white.opacity(0.78))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(selected ? Color.appleCameraYellow : Color.white.opacity(0.10), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var metricDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.10))
            .frame(width: 0.5, height: 24)
    }

    private func metricCell(title: String, value: String, tint: Color) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity)
    }
}
#endif
