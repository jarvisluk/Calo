#if os(iOS)
import SwiftUI
import UIKit
import simd
import CaloCore

public extension Color {
    static let appleCameraYellow = Color(uiColor: .systemYellow)
    static let appleElevatedSurface = Color(uiColor: .secondarySystemGroupedBackground)
}

public extension View {
    nonisolated func viewfinderScrimSurface<S: InsettableShape>(
        in shape: S,
        opacity: Double = 0.68,
        borderOpacity: Double = 0.16
    ) -> some View {
        self
            .background(Color.black.opacity(opacity), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(borderOpacity), lineWidth: 0.5))
    }
}

public struct CameraPressButtonStyle: ButtonStyle {
    public var pressedScale: CGFloat = 0.94

    public init(pressedScale: CGFloat = 0.94) {
        self.pressedScale = pressedScale
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.82 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

public struct AppleCircularDialButton: View {
    let title: String
    let symbol: String
    let isSelected: Bool
    let isModified: Bool
    let normalizedDelta: Float
    let action: () -> Void

    @ScaledMetric(relativeTo: .body) private var dialDiameter: CGFloat = 44
    @ScaledMetric(relativeTo: .caption) private var minItemWidth: CGFloat = 54

    public init(
        title: String,
        symbol: String,
        isSelected: Bool,
        isModified: Bool,
        normalizedDelta: Float,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.symbol = symbol
        self.isSelected = isSelected
        self.isModified = isModified
        self.normalizedDelta = normalizedDelta
        self.action = action
    }

    public var body: some View {
        let clampedDial = min(52, max(44, dialDiameter))
        return Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(isSelected ? Color.white.opacity(0.18) : Color.white.opacity(0.09))

                    Circle()
                        .strokeBorder(
                            isSelected ? Color.white.opacity(0.36) : Color.white.opacity(0.16),
                            lineWidth: 1.25
                        )

                    if isModified {
                        let mag = CGFloat(min(1.0, max(0.04, abs(normalizedDelta))))
                        Circle()
                            .trim(from: 0, to: mag)
                            .stroke(
                                isSelected ? Color.appleCameraYellow : Color.white.opacity(0.92),
                                style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                            .scaleEffect(x: normalizedDelta < 0 ? -1 : 1, y: 1)
                            .padding(1)
                    }

                    Image(systemName: symbol)
                        .font(.body.weight(isSelected ? .semibold : .regular))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(
                            isSelected
                                ? Color.appleCameraYellow
                                : (isModified ? Color.white : Color.white.opacity(0.78))
                        )
                }
                .frame(width: clampedDial, height: clampedDial)

                Text(title)
                    .font(.caption.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(
                        isSelected
                            ? Color.appleCameraYellow
                            : (isModified ? Color.white.opacity(0.94) : Color.white.opacity(0.72))
                    )
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(minWidth: minItemWidth, minHeight: 62)
            .contentShape(Rectangle())
        }
        .buttonStyle(CameraPressButtonStyle(pressedScale: 0.94))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

public struct PrecisionRulerSlider: View {
    @Binding var value: Float
    let range: ClosedRange<Float>
    let baseline: Float
    let presetAnchor: Float?
    let accentGradient: [Color]
    let showsActiveHighlight: Bool
    var onDoubleTapReset: (() -> Void)? = nil

    @ScaledMetric(relativeTo: .body) private var sliderHeight: CGFloat = 44
    @ScaledMetric(relativeTo: .body) private var needleHeight: CGFloat = 24

    @State private var lastNotchIndex: Int?
    @State private var snappedToBaseline: Bool = false
    @State private var touchBegan: Bool = false
    @State private var touchDownTime: Date?
    @State private var isDraggingSlider: Bool = false
    @State private var isHandlingDoubleTap: Bool = false
    @State private var lastTapTime: Date?
    @State private var lastTapLocation: CGPoint?
    @State private var pendingSingleTapTask: Task<Void, Never>?

    private let tickCount = 31
    private let dragActivationThreshold: CGFloat = 4.5
    private let doubleTapMaxInterval: TimeInterval = 0.30
    private let doubleTapMaxDistance: CGFloat = 64.0

    public init(
        value: Binding<Float>,
        range: ClosedRange<Float>,
        baseline: Float,
        presetAnchor: Float? = nil,
        accentGradient: [Color] = [],
        showsActiveHighlight: Bool = true,
        onDoubleTapReset: (() -> Void)? = nil
    ) {
        self._value = value
        self.range = range
        self.baseline = baseline
        self.presetAnchor = presetAnchor
        self.accentGradient = accentGradient
        self.showsActiveHighlight = showsActiveHighlight
        self.onDoubleTapReset = onDoubleTapReset
    }

    private var usesCenteredBaseline: Bool {
        let span = range.upperBound - range.lowerBound
        guard span > 1e-5 else { return false }
        let eps = span * 1e-3
        return baseline > range.lowerBound + eps && baseline < range.upperBound - eps
    }

    private func normalizedPosition(for val: Float) -> CGFloat {
        let clamped = min(range.upperBound, max(range.lowerBound, val))
        if usesCenteredBaseline {
            if clamped <= baseline {
                let leftSpan = max(1e-5, baseline - range.lowerBound)
                return CGFloat((clamped - range.lowerBound) / leftSpan) * 0.5
            } else {
                let rightSpan = max(1e-5, range.upperBound - baseline)
                return 0.5 + CGFloat((clamped - baseline) / rightSpan) * 0.5
            }
        }
        let span = max(1e-5, range.upperBound - range.lowerBound)
        return CGFloat((clamped - range.lowerBound) / span)
    }

    private func value(forNormalizedRatio ratio: Float) -> Float {
        let r = min(1.0, max(0.0, ratio))
        if usesCenteredBaseline {
            if r <= 0.5 {
                return range.lowerBound + (r * 2.0) * (baseline - range.lowerBound)
            } else {
                return baseline + ((r - 0.5) * 2.0) * (range.upperBound - baseline)
            }
        }
        let span = max(1e-5, range.upperBound - range.lowerBound)
        return range.lowerBound + r * span
    }

    public var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let height = geo.size.height
            let span = max(1e-5, range.upperBound - range.lowerBound)
            let normVal = normalizedPosition(for: value)
            let normBase = normalizedPosition(for: baseline)
            let thumbX = normVal * width
            let baseX = normBase * width
            let validPresetAnchor: Float? = {
                guard let anchor = presetAnchor,
                      anchor >= range.lowerBound - span * 1e-3,
                      anchor <= range.upperBound + span * 1e-3,
                      abs(anchor - baseline) > span * 0.015 else {
                    return nil
                }
                return anchor
            }()
            let presetAnchorX: CGFloat? = validPresetAnchor.map { normalizedPosition(for: $0) * width }
            let isModified = abs(value - baseline) > span * 0.01
            let highlightActive = isModified && showsActiveHighlight
            let hasSpectrumBar = !accentGradient.isEmpty
            let rulerMidY = height * (hasSpectrumBar ? 0.48 : 0.56)
            let resolvedNeedleH = min(needleHeight, height * (hasSpectrumBar ? 0.50 : 0.72))

            ZStack(alignment: .leading) {
                Canvas { ctx, size in
                    let midY = size.height * (hasSpectrumBar ? 0.48 : 0.56)
                    let activeMin = min(baseX, thumbX)
                    let activeMax = max(baseX, thumbX)

                    for idx in 0..<tickCount {
                        let frac = CGFloat(idx) / CGFloat(tickCount - 1)
                        let x = frac * size.width
                        let isMajor = (idx % 5 == 0)
                        let tickH: CGFloat = hasSpectrumBar
                            ? (isMajor ? 12 : 7.0)
                            : (isMajor ? 13 : 7.5)
                        let inActiveSpan = highlightActive && x >= activeMin - 0.5 && x <= activeMax + 0.5

                        var p = Path()
                        p.move(to: CGPoint(x: x, y: midY - tickH * 0.5))
                        p.addLine(to: CGPoint(x: x, y: midY + tickH * 0.5))

                        let color: Color = inActiveSpan
                            ? Color.appleCameraYellow.opacity(isMajor ? 0.95 : 0.72)
                            : Color.white.opacity(isMajor ? 0.45 : 0.22)
                        ctx.stroke(p, with: .color(color), lineWidth: isMajor ? 1.2 : 1.0)
                    }

                    let dotColor: Color = {
                        if !showsActiveHighlight {
                            return Color.white.opacity(0.70)
                        }
                        return isModified ? Color.white.opacity(0.65) : Color.appleCameraYellow
                    }()
                    let dotRect = CGRect(x: baseX - 2, y: 2.0, width: 4, height: 4)
                    ctx.fill(Path(ellipseIn: dotRect), with: .color(dotColor))

                    if let anchorX = presetAnchorX {
                        let atAnchor = validPresetAnchor.map { abs(value - $0) <= span * 0.01 } ?? false
                        let anchorRect = CGRect(x: anchorX - 2.25, y: 1.75, width: 4.5, height: 4.5)
                        ctx.stroke(
                            Path(ellipseIn: anchorRect),
                            with: .color(atAnchor ? Color.appleCameraYellow : Color.white.opacity(0.65)),
                            lineWidth: 1.0
                        )
                    }

                    if hasSpectrumBar {
                        let barHeight: CGFloat = 3.0
                        let barRect = CGRect(
                            x: 0,
                            y: size.height - 5.0 - barHeight,
                            width: size.width,
                            height: barHeight
                        )
                        let barPath = Path(roundedRect: barRect, cornerRadius: barHeight * 0.5)
                        ctx.fill(
                            barPath,
                            with: .linearGradient(
                                Gradient(colors: accentGradient),
                                startPoint: CGPoint(x: barRect.minX, y: barRect.midY),
                                endPoint: CGPoint(x: barRect.maxX, y: barRect.midY)
                            )
                        )
                    }
                }

                Capsule()
                    .fill(highlightActive ? Color.appleCameraYellow : Color.white)
                    .frame(width: 2.5, height: resolvedNeedleH)
                    .shadow(color: .black.opacity(0.55), radius: 1.5, y: 1)
                    .position(x: min(width - 1.5, max(1.5, thumbX)), y: rulerMidY)
                    .transaction { if isDraggingSlider { $0.animation = nil } }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let now = Date()
                        if !touchBegan {
                            touchBegan = true
                            touchDownTime = now
                            pendingSingleTapTask?.cancel()
                            pendingSingleTapTask = nil

                            if let prevTime = lastTapTime,
                               let prevLoc = lastTapLocation,
                               now.timeIntervalSince(prevTime) <= doubleTapMaxInterval,
                               hypot(drag.location.x - prevLoc.x, drag.location.y - prevLoc.y) <= doubleTapMaxDistance {
                                isHandlingDoubleTap = true
                                lastTapTime = nil
                                lastTapLocation = nil
                                snappedToBaseline = true
                                Haptics.detent()
                                withAnimation(.snappy(duration: 0.18)) {
                                    if let onDoubleTapReset {
                                        onDoubleTapReset()
                                    } else {
                                        value = validPresetAnchor ?? baseline
                                    }
                                }
                                return
                            }
                        }

                        if isHandlingDoubleTap { return }

                        if !isDraggingSlider {
                            let moved = hypot(drag.translation.width, drag.translation.height)
                            if moved < dragActivationThreshold {
                                return
                            }
                            isDraggingSlider = true
                            lastTapTime = nil
                            lastTapLocation = nil
                        }

                        applyValue(atX: drag.location.x, width: width, span: span, animated: false)
                    }
                    .onEnded { drag in
                        let now = Date()
                        defer {
                            touchBegan = false
                            touchDownTime = nil
                            isDraggingSlider = false
                            isHandlingDoubleTap = false
                            lastNotchIndex = nil
                        }

                        if isHandlingDoubleTap || isDraggingSlider { return }

                        let pressDuration = now.timeIntervalSince(touchDownTime ?? now)
                        let targetX = drag.location.x

                        if pressDuration <= 0.30 {
                            lastTapTime = now
                            lastTapLocation = drag.location
                            pendingSingleTapTask?.cancel()
                            pendingSingleTapTask = Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(300))
                                guard !Task.isCancelled else { return }
                                lastTapTime = nil
                                lastTapLocation = nil
                                applyValue(atX: targetX, width: width, span: span, animated: true)
                            }
                        } else {
                            lastTapTime = nil
                            lastTapLocation = nil
                            applyValue(atX: targetX, width: width, span: span, animated: true)
                        }
                    }
            )
            .onDisappear {
                pendingSingleTapTask?.cancel()
                pendingSingleTapTask = nil
            }
        }
        .frame(height: sliderHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityAdjustableAction { direction in
            let span = max(1e-5, range.upperBound - range.lowerBound)
            let step = span / 20.0
            switch direction {
            case .increment:
                value = min(range.upperBound, value + step)
                Haptics.tick()
            case .decrement:
                value = max(range.lowerBound, value - step)
                Haptics.tick()
            @unknown default:
                break
            }
        }
    }

    private func applyValue(atX x: CGFloat, width: CGFloat, span: Float, animated: Bool) {
        let clampedX = min(width, max(0, x))
        let ratio = Float(clampedX / width)
        let baseRatio = Float(normalizedPosition(for: baseline))
        let anchorCandidate: Float? = {
            guard let anchor = presetAnchor,
                  anchor >= range.lowerBound - span * 1e-3,
                  anchor <= range.upperBound + span * 1e-3,
                  abs(anchor - baseline) > span * 0.015 else {
                return nil
            }
            return anchor
        }()
        let anchorRatio = anchorCandidate.map { Float(normalizedPosition(for: $0)) }

        let snapRatioThreshold: Float = snappedToBaseline ? 0.024 : 0.014
        let nearBase = abs(ratio - baseRatio) < snapRatioThreshold
        let nearAnchor = anchorRatio.map { abs(ratio - $0) < snapRatioThreshold } ?? false
        var nextVal = value(forNormalizedRatio: ratio)
        if nearBase {
            nextVal = baseline
            if !snappedToBaseline || animated {
                snappedToBaseline = true
                Haptics.detent()
            }
        } else if nearAnchor, let anchorCandidate {
            nextVal = anchorCandidate
            if !snappedToBaseline || animated {
                snappedToBaseline = true
                Haptics.detent()
            }
        } else {
            snappedToBaseline = false
            let notch = Int((ratio * Float(tickCount - 1)).rounded())
            if lastNotchIndex != notch || animated {
                lastNotchIndex = notch
                Haptics.tick()
            }
        }

        if animated {
            withAnimation(.snappy(duration: 0.16)) {
                value = nextVal
            }
        } else {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                value = nextVal
            }
        }
    }
}

public struct WhiteBalanceMatrixPad: View {
    @Binding var xValue: Float
    @Binding var yValue: Float
    let xRange: ClosedRange<Float>
    let yRange: ClosedRange<Float>
    let baselineX: Float
    let baselineY: Float
    let yTopIsMin: Bool
    var isAutoIndicator: Bool = false
    var onDoubleTapReset: (() -> Void)? = nil

    @ScaledMetric(relativeTo: .body) private var puckDiameter: CGFloat = 24

    @State private var lastCell: (Int, Int)?
    @State private var snappedCenter: Bool = false
    @State private var touchBegan: Bool = false
    @State private var touchDownTime: Date?
    @State private var isDraggingPad: Bool = false
    @State private var isHandlingDoubleTap: Bool = false
    @State private var lastTapTime: Date?
    @State private var lastTapLocation: CGPoint?
    @State private var pendingSingleTapTask: Task<Void, Never>?

    private let gridSteps = 8

    public init(
        xValue: Binding<Float>,
        yValue: Binding<Float>,
        xRange: ClosedRange<Float>,
        yRange: ClosedRange<Float>,
        baselineX: Float,
        baselineY: Float,
        yTopIsMin: Bool = true,
        isAutoIndicator: Bool = false,
        onDoubleTapReset: (() -> Void)? = nil
    ) {
        self._xValue = xValue
        self._yValue = yValue
        self.xRange = xRange
        self.yRange = yRange
        self.baselineX = baselineX
        self.baselineY = baselineY
        self.yTopIsMin = yTopIsMin
        self.isAutoIndicator = isAutoIndicator
        self.onDoubleTapReset = onDoubleTapReset
    }

    public var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let xSpan = max(1e-5, xRange.upperBound - xRange.lowerBound)
            let ySpan = max(1e-5, yRange.upperBound - yRange.lowerBound)

            let normX = CGFloat(min(1, max(0, (xValue - xRange.lowerBound) / xSpan)))
            let rawNormY = CGFloat(min(1, max(0, (yValue - yRange.lowerBound) / ySpan)))
            let normY = yTopIsMin ? rawNormY : (1.0 - rawNormY)

            let baseNormX = CGFloat(min(1, max(0, (baselineX - xRange.lowerBound) / xSpan)))
            let rawBaseNormY = CGFloat(min(1, max(0, (baselineY - yRange.lowerBound) / ySpan)))
            let baseNormY = yTopIsMin ? rawBaseNormY : (1.0 - rawBaseNormY)

            let px = normX * w
            let py = normY * h
            let bx = baseNormX * w
            let by = baseNormY * h
            let clampedPuck = min(32, max(20, puckDiameter))
            let edgePad = clampedPuck * 0.5 + 2

            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.black.opacity(0.42))

                LinearGradient(
                    colors: [
                        Color(red: 0.30, green: 0.56, blue: 0.96).opacity(0.18),
                        .clear,
                        Color(red: 0.98, green: 0.68, blue: 0.28).opacity(0.20)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                LinearGradient(
                    colors: [
                        Color(red: 0.30, green: 0.80, blue: 0.52).opacity(0.14),
                        .clear,
                        Color(red: 0.90, green: 0.38, blue: 0.72).opacity(0.16)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                Canvas { ctx, size in
                    let stepX = size.width / CGFloat(gridSteps)
                    let stepY = size.height / CGFloat(gridSteps)

                    for gx in 1..<gridSteps {
                        for gy in 1..<gridSteps {
                            let pt = CGPoint(x: CGFloat(gx) * stepX, y: CGFloat(gy) * stepY)
                            let isCenterDot = (gx == gridSteps / 2 && gy == gridSteps / 2)
                            let radius: CGFloat = isCenterDot ? 2.0 : 1.0
                            let rect = CGRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2)
                            ctx.fill(Path(ellipseIn: rect), with: .color(.white.opacity(isCenterDot ? 0.55 : 0.24)))
                        }
                    }

                    var axis = Path()
                    axis.move(to: CGPoint(x: bx, y: 12))
                    axis.addLine(to: CGPoint(x: bx, y: size.height - 12))
                    axis.move(to: CGPoint(x: 12, y: by))
                    axis.addLine(to: CGPoint(x: size.width - 12, y: by))
                    ctx.stroke(axis, with: .color(.white.opacity(0.18)), lineWidth: 0.6)
                }

                VStack {
                    Text("G")
                        .font(.caption.weight(.semibold))
                        .fontDesign(.rounded)
                        .foregroundStyle(.white.opacity(0.66))
                    Spacer()
                    Text("M")
                        .font(.caption.weight(.semibold))
                        .fontDesign(.rounded)
                        .foregroundStyle(.white.opacity(0.66))
                }
                .padding(.vertical, 6)
                .allowsHitTesting(false)

                HStack {
                    Text("B")
                        .font(.caption.weight(.semibold))
                        .fontDesign(.rounded)
                        .foregroundStyle(.white.opacity(0.66))
                    Spacer()
                    Text("A")
                        .font(.caption.weight(.semibold))
                        .fontDesign(.rounded)
                        .foregroundStyle(.white.opacity(0.66))
                }
                .padding(.horizontal, 9)
                .allowsHitTesting(false)

                ZStack {
                    Circle()
                        .fill(Color(white: 0.08, opacity: 0.88))
                        .frame(width: clampedPuck, height: clampedPuck)
                    Circle()
                        .strokeBorder(isAutoIndicator ? Color.white.opacity(0.88) : Color.appleCameraYellow, lineWidth: 2.0)
                        .frame(width: clampedPuck, height: clampedPuck)
                    Circle()
                        .fill(isAutoIndicator ? Color.white : Color.appleCameraYellow)
                        .frame(width: 5, height: 5)
                }
                .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
                .position(x: min(w - edgePad, max(edgePad, px)), y: min(h - edgePad, max(edgePad, py)))
                .allowsHitTesting(false)

                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let now = Date()
                        if !touchBegan {
                            touchBegan = true
                            touchDownTime = now
                            pendingSingleTapTask?.cancel()
                            pendingSingleTapTask = nil

                            if let prevTime = lastTapTime,
                               let prevLoc = lastTapLocation,
                               now.timeIntervalSince(prevTime) <= 0.30,
                               hypot(drag.location.x - prevLoc.x, drag.location.y - prevLoc.y) <= 56 {
                                isHandlingDoubleTap = true
                                lastTapTime = nil
                                lastTapLocation = nil
                                snappedCenter = true
                                Haptics.detent()
                                withAnimation(.snappy(duration: 0.18)) {
                                    if let onDoubleTapReset {
                                        onDoubleTapReset()
                                    } else {
                                        xValue = baselineX
                                        yValue = baselineY
                                    }
                                }
                                return
                            }
                        }

                        if isHandlingDoubleTap { return }

                        if !isDraggingPad {
                            if hypot(drag.translation.width, drag.translation.height) < 4.5 {
                                return
                            }
                            isDraggingPad = true
                            lastTapTime = nil
                            lastTapLocation = nil
                        }

                        applyPadLocation(drag.location, width: w, height: h, xSpan: xSpan, ySpan: ySpan, animated: false)
                    }
                    .onEnded { drag in
                        let now = Date()
                        defer {
                            touchBegan = false
                            touchDownTime = nil
                            isDraggingPad = false
                            isHandlingDoubleTap = false
                            lastCell = nil
                        }

                        if isHandlingDoubleTap || isDraggingPad { return }

                        let pressDuration = now.timeIntervalSince(touchDownTime ?? now)
                        let targetLoc = drag.location
                        if pressDuration <= 0.30 {
                            lastTapTime = now
                            lastTapLocation = targetLoc
                            pendingSingleTapTask?.cancel()
                            pendingSingleTapTask = Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(300))
                                guard !Task.isCancelled else { return }
                                lastTapTime = nil
                                lastTapLocation = nil
                                applyPadLocation(targetLoc, width: w, height: h, xSpan: xSpan, ySpan: ySpan, animated: true)
                            }
                        } else {
                            lastTapTime = nil
                            lastTapLocation = nil
                            applyPadLocation(targetLoc, width: w, height: h, xSpan: xSpan, ySpan: ySpan, animated: true)
                        }
                    }
            )
            .onDisappear {
                pendingSingleTapTask?.cancel()
                pendingSingleTapTask = nil
            }
        }
    }

    private func applyPadLocation(_ loc: CGPoint, width w: CGFloat, height h: CGFloat, xSpan: Float, ySpan: Float, animated: Bool) {
        let nx = Float(min(1, max(0, loc.x / w)))
        let nyScreen = Float(min(1, max(0, loc.y / h)))
        let ny = yTopIsMin ? nyScreen : (1.0 - nyScreen)

        var nextX = xRange.lowerBound + nx * xSpan
        var nextY = yRange.lowerBound + ny * ySpan

        let nearBaseX = abs(nextX - baselineX) < xSpan * 0.032
        let nearBaseY = abs(nextY - baselineY) < ySpan * 0.032
        if nearBaseX { nextX = baselineX }
        if nearBaseY { nextY = baselineY }

        if nearBaseX && nearBaseY {
            if !snappedCenter || animated {
                snappedCenter = true
                Haptics.detent()
            }
        } else {
            snappedCenter = false
            let cell = (Int((nx * Float(gridSteps)).rounded()), Int((nyScreen * Float(gridSteps)).rounded()))
            if lastCell?.0 != cell.0 || lastCell?.1 != cell.1 || animated {
                lastCell = cell
                Haptics.tick()
            }
        }

        if animated {
            withAnimation(.snappy(duration: 0.16)) {
                xValue = nextX
                yValue = nextY
            }
        } else {
            xValue = nextX
            yValue = nextY
        }
    }
}

public struct ColorGradingWheel: View {
    @Binding var rgbTint: SIMD3<Float>
    let title: String
    var diameter: CGFloat = 124

    @ScaledMetric(relativeTo: .body) private var knobDiameter: CGFloat = 20

    @State private var lastQuantizedSector: (Int, Int)?
    @State private var snappedCenter: Bool = false
    @State private var touchBegan: Bool = false
    @State private var touchDownTime: Date?
    @State private var isDraggingWheel: Bool = false
    @State private var isHandlingDoubleTap: Bool = false
    @State private var lastTapTime: Date?
    @State private var lastTapLocation: CGPoint?
    @State private var pendingSingleTapTask: Task<Void, Never>?

    public init(rgbTint: Binding<SIMD3<Float>>, title: String, diameter: CGFloat = 124) {
        self._rgbTint = rgbTint
        self.title = title
        self.diameter = diameter
    }

    public var body: some View {
        let pt = SplitToneWheelMapper.wheelPoint(fromRGBTint: rgbTint)
        let r = diameter * 0.5
        let clampedKnob = min(26, max(18, knobDiameter))
        let maxR = max(1, r - clampedKnob * 0.55)
        let knobX = r + CGFloat(pt.x) * maxR
        let knobY = r + CGFloat(pt.y) * maxR
        let isNeutral = hypotf(pt.x, pt.y) < 0.02

        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(Color.black.opacity(0.48))

                Circle()
                    .fill(
                        AngularGradient(
                            colors: [
                                Color(red: 0.92, green: 0.30, blue: 0.30),
                                Color(red: 0.94, green: 0.80, blue: 0.28),
                                Color(red: 0.28, green: 0.82, blue: 0.42),
                                Color(red: 0.24, green: 0.80, blue: 0.88),
                                Color(red: 0.32, green: 0.48, blue: 0.94),
                                Color(red: 0.86, green: 0.34, blue: 0.78),
                                Color(red: 0.92, green: 0.30, blue: 0.30)
                            ],
                            center: .center,
                            startAngle: .degrees(0),
                            endAngle: .degrees(360)
                        )
                    )
                    .opacity(0.56)

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color(white: 0.11), Color(white: 0.11).opacity(0.72), .clear],
                            center: .center,
                            startRadius: 2,
                            endRadius: r
                        )
                    )

                Canvas { ctx, size in
                    let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                    for frac in [0.40, 0.75] as [CGFloat] {
                        let rad = (size.width * 0.5 - 6) * frac
                        let rect = CGRect(x: center.x - rad, y: center.y - rad, width: rad * 2, height: rad * 2)
                        ctx.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.14)), lineWidth: 0.5)
                    }

                    var cross = Path()
                    cross.move(to: CGPoint(x: center.x, y: 10))
                    cross.addLine(to: CGPoint(x: center.x, y: size.height - 10))
                    cross.move(to: CGPoint(x: 10, y: center.y))
                    cross.addLine(to: CGPoint(x: size.width - 10, y: center.y))
                    ctx.stroke(cross, with: .color(.white.opacity(0.16)), lineWidth: 0.5)

                    if !isNeutral {
                        var tether = Path()
                        tether.move(to: center)
                        tether.addLine(to: CGPoint(x: knobX, y: knobY))
                        ctx.stroke(tether, with: .color(Color.appleCameraYellow.opacity(0.72)), lineWidth: 1.2)
                    }
                }

                Circle()
                    .strokeBorder(.white.opacity(0.18), lineWidth: 0.6)

                Circle()
                    .fill(Color.white.opacity(0.45))
                    .frame(width: 4, height: 4)

                ZStack {
                    Circle()
                        .fill(Color(white: 0.08, opacity: 0.88))
                        .frame(width: clampedKnob, height: clampedKnob)
                    Circle()
                        .strokeBorder(isNeutral ? Color.white.opacity(0.88) : Color.appleCameraYellow, lineWidth: 1.8)
                        .frame(width: clampedKnob, height: clampedKnob)
                    Circle()
                        .fill(isNeutral ? Color.white : Color.appleCameraYellow)
                        .frame(width: 4, height: 4)
                }
                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                .position(x: knobX, y: knobY)
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let now = Date()
                        if !touchBegan {
                            touchBegan = true
                            touchDownTime = now
                            pendingSingleTapTask?.cancel()
                            pendingSingleTapTask = nil

                            if let prevTime = lastTapTime,
                               let prevLoc = lastTapLocation,
                               now.timeIntervalSince(prevTime) <= 0.30,
                               hypot(drag.location.x - prevLoc.x, drag.location.y - prevLoc.y) <= 56 {
                                isHandlingDoubleTap = true
                                lastTapTime = nil
                                lastTapLocation = nil
                                snappedCenter = true
                                Haptics.detent()
                                withAnimation(.snappy(duration: 0.18)) {
                                    rgbTint = .zero
                                }
                                return
                            }
                        }

                        if isHandlingDoubleTap { return }

                        if !isDraggingWheel {
                            if hypot(drag.translation.width, drag.translation.height) < 4.5 {
                                return
                            }
                            isDraggingWheel = true
                            lastTapTime = nil
                            lastTapLocation = nil
                        }

                        applyWheelLocation(drag.location, radius: r, maxR: maxR, animated: false)
                    }
                    .onEnded { drag in
                        let now = Date()
                        defer {
                            touchBegan = false
                            touchDownTime = nil
                            isDraggingWheel = false
                            isHandlingDoubleTap = false
                            lastQuantizedSector = nil
                        }

                        if isHandlingDoubleTap || isDraggingWheel { return }

                        let pressDuration = now.timeIntervalSince(touchDownTime ?? now)
                        let targetLoc = drag.location
                        if pressDuration <= 0.30 {
                            lastTapTime = now
                            lastTapLocation = targetLoc
                            pendingSingleTapTask?.cancel()
                            pendingSingleTapTask = Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(300))
                                guard !Task.isCancelled else { return }
                                lastTapTime = nil
                                lastTapLocation = nil
                                applyWheelLocation(targetLoc, radius: r, maxR: maxR, animated: true)
                            }
                        } else {
                            lastTapTime = nil
                            lastTapLocation = nil
                            applyWheelLocation(targetLoc, radius: r, maxR: maxR, animated: true)
                        }
                    }
            )
            .onDisappear {
                pendingSingleTapTask?.cancel()
                pendingSingleTapTask = nil
            }

            VStack(spacing: 2) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Text(SplitToneWheelMapper.describe(tint: rgbTint))
                    .font(.caption.weight(.medium))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .foregroundStyle(isNeutral ? Color.white.opacity(0.68) : Color.appleCameraYellow)
            }
        }
    }

    private func applyWheelLocation(_ loc: CGPoint, radius r: CGFloat, maxR: CGFloat, animated: Bool) {
        var ux = Float((loc.x - r) / maxR)
        var uy = Float((loc.y - r) / maxR)
        let dist = hypotf(ux, uy)
        if dist > 1.0 {
            ux /= dist
            uy /= dist
        }

        if dist < 0.08 {
            ux = 0
            uy = 0
            if !snappedCenter || animated {
                snappedCenter = true
                Haptics.detent()
            }
        } else {
            snappedCenter = false
            let angleBucket = Int(((atan2f(uy, ux) + .pi) / (2 * .pi)) * 24)
            let radBucket = Int(min(1.0, dist) * 5)
            if lastQuantizedSector?.0 != angleBucket || lastQuantizedSector?.1 != radBucket || animated {
                lastQuantizedSector = (angleBucket, radBucket)
                Haptics.tick()
            }
        }

        let nextTint = SplitToneWheelMapper.rgbTint(fromWheelPoint: SIMD2<Float>(ux, uy))
        if animated {
            withAnimation(.snappy(duration: 0.16)) {
                rgbTint = nextTint
            }
        } else {
            rgbTint = nextTint
        }
    }
}

public struct ContinuousZoomRuler: View {
    let zoomFactor: CGFloat
    let minZoom: CGFloat
    let maxZoom: CGFloat
    let onZoomChange: (CGFloat, Bool) -> Void
    var onInteractionChanged: ((Bool) -> Void)? = nil

    @ScaledMetric(relativeTo: .body) private var rulerHeight: CGFloat = 52

    @State private var lastTickBucket: Int?
    @State private var snappedAnchor: CGFloat?
    @State private var lastDragNormalizedT: CGFloat?
    @State private var touchBegan: Bool = false
    @State private var touchDownTime: Date?
    @State private var isDragging: Bool = false
    @State private var isHandlingDoubleTap: Bool = false
    @State private var lastTapTime: Date?
    @State private var lastTapLocation: CGPoint?
    @State private var pendingSingleTapTask: Task<Void, Never>?

    private let tickCount = 41
    private let anchorEnterRadius: CGFloat = 0.026
    private let anchorExitRadius: CGFloat = 0.042
    private let anchors: [(zoom: CGFloat, label: String)] = [
        (1.0, "1×"),
        (1.5, "1.5×"),
        (2.0, "2×"),
        (5.0, "5×"),
        (10.0, "10×")
    ]

    public init(
        zoomFactor: CGFloat,
        minZoom: CGFloat,
        maxZoom: CGFloat,
        onZoomChange: @escaping (CGFloat, Bool) -> Void,
        onInteractionChanged: ((Bool) -> Void)? = nil
    ) {
        self.zoomFactor = zoomFactor
        self.minZoom = minZoom
        self.maxZoom = maxZoom
        self.onZoomChange = onZoomChange
        self.onInteractionChanged = onInteractionChanged
    }

    private func normalized(for zoom: CGFloat) -> CGFloat {
        let safeMin = max(0.5, minZoom)
        let safeMax = max(safeMin + 0.01, maxZoom)
        let clamped = min(safeMax, max(safeMin, zoom))
        return CGFloat(log(Double(clamped / safeMin)) / log(Double(safeMax / safeMin)))
    }

    private func zoom(forNormalized t: CGFloat) -> CGFloat {
        let safeMin = max(0.5, minZoom)
        let safeMax = max(safeMin + 0.01, maxZoom)
        let clampedT = min(1.0, max(0.0, t))
        return safeMin * CGFloat(pow(Double(safeMax / safeMin), Double(clampedT)))
    }

    public var body: some View {
        let focalMM = Int((zoomFactor * 26.0).rounded())
        let visibleAnchors = anchors.filter { $0.zoom >= minZoom - 0.01 && $0.zoom <= maxZoom + 0.01 }

        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(ZoomSuperSamplingPlan.formatZoomLabel(zoomFactor))
                    .font(.headline.weight(.bold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .foregroundStyle(Color.appleCameraYellow)
                    .lineLimit(1)
                    .fixedSize()

                Text("\(focalMM)mm")
                    .font(.footnote.weight(.semibold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(1)
                    .fixedSize()
            }

            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let height = geo.size.height
                let normCurrent = normalized(for: zoomFactor)
                let needleX = normCurrent * width

                ZStack(alignment: .leading) {
                    Canvas { ctx, size in
                        let midY = size.height * 0.34
                        for idx in 0..<tickCount {
                            let frac = CGFloat(idx) / CGFloat(tickCount - 1)
                            let x = frac * size.width
                            let isMajor = (idx % 5 == 0)
                            let tickH: CGFloat = isMajor ? 12 : 7
                            let active = x <= needleX + 0.5

                            var p = Path()
                            p.move(to: CGPoint(x: x, y: midY - tickH * 0.5))
                            p.addLine(to: CGPoint(x: x, y: midY + tickH * 0.5))

                            let color: Color = active
                                ? Color.appleCameraYellow.opacity(isMajor ? 0.92 : 0.65)
                                : Color.white.opacity(isMajor ? 0.45 : 0.22)
                            ctx.stroke(p, with: .color(color), lineWidth: isMajor ? 1.2 : 1.0)
                        }

                        let dotY = size.height * 0.62
                        for anchor in visibleAnchors {
                            let isAtAnchor = abs(zoomFactor - anchor.zoom) < max(0.035, anchor.zoom * 0.022)
                            let r: CGFloat = isAtAnchor ? 2.25 : 1.75
                            let rawAx = normalized(for: anchor.zoom) * size.width
                            let ax = min(size.width - r - 0.5, max(r + 0.5, rawAx))
                            let rect = CGRect(x: ax - r, y: dotY - r, width: r * 2, height: r * 2)
                            ctx.fill(
                                Path(ellipseIn: rect),
                                with: .color(isAtAnchor ? Color.appleCameraYellow : Color.white.opacity(0.55))
                            )
                        }
                    }

                    ForEach(visibleAnchors, id: \.zoom) { anchor in
                        let ax = normalized(for: anchor.zoom) * width
                        let isAtAnchor = abs(zoomFactor - anchor.zoom) < max(0.035, anchor.zoom * 0.022)
                        let clampedX = min(width - 14, max(12, ax))
                        Text(anchor.label)
                            .font(.system(size: 10, weight: isAtAnchor ? .bold : .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(isAtAnchor ? Color.appleCameraYellow : .white.opacity(0.52))
                            .fixedSize()
                            .position(x: clampedX, y: height * 0.88)
                            .allowsHitTesting(false)
                    }

                    Capsule()
                        .fill(Color.appleCameraYellow)
                        .frame(width: 2.5, height: 20)
                        .shadow(color: .black.opacity(0.55), radius: 1.5, y: 1)
                        .position(x: min(width - 1.5, max(1.5, needleX)), y: height * 0.34)
                        .transaction { if isDragging { $0.animation = nil } }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let now = Date()
                            if !touchBegan {
                                touchBegan = true
                                touchDownTime = now
                                pendingSingleTapTask?.cancel()
                                pendingSingleTapTask = nil
                                Haptics.prepareZoomDial()
                                onInteractionChanged?(true)
                                if let prevT = lastTapTime,
                                   let prevLoc = lastTapLocation,
                                   now.timeIntervalSince(prevT) <= 0.28,
                                   hypot(drag.location.x - prevLoc.x, drag.location.y - prevLoc.y) <= 64 {
                                    isHandlingDoubleTap = true
                                    lastTapTime = nil
                                    lastTapLocation = nil
                                    snappedAnchor = minZoom
                                    Haptics.zoomDetent()
                                    onZoomChange(minZoom, true)
                                    return
                                }
                            }
                            if isHandlingDoubleTap { return }

                            if !isDragging {
                                if hypot(drag.translation.width, drag.translation.height) >= 4.0 {
                                    isDragging = true
                                    lastTapTime = nil
                                    lastTapLocation = nil
                                    let startT = normalized(for: zoomFactor)
                                    lastDragNormalizedT = startT
                                    lastTickBucket = Int((startT * CGFloat(tickCount - 1)).rounded())
                                    snappedAnchor = visibleAnchors.first {
                                        abs(startT - normalized(for: $0.zoom)) < anchorEnterRadius
                                    }?.zoom
                                } else {
                                    return
                                }
                            }

                            let t = min(1.0, max(0.0, drag.location.x / width))
                            applyRulerPosition(t: t, visibleAnchors: visibleAnchors, animated: false)
                        }
                        .onEnded { drag in
                            let now = Date()
                            let wasDragging = isDragging
                            let wasDouble = isHandlingDoubleTap
                            let pressDuration = now.timeIntervalSince(touchDownTime ?? now)
                            let targetT = min(1.0, max(0.0, drag.location.x / width))

                            touchBegan = false
                            touchDownTime = nil
                            isDragging = false
                            isHandlingDoubleTap = false
                            lastTickBucket = nil
                            snappedAnchor = nil
                            lastDragNormalizedT = nil
                            onInteractionChanged?(false)

                            if wasDragging || wasDouble { return }

                            if pressDuration <= 0.28 {
                                lastTapTime = now
                                lastTapLocation = drag.location
                                pendingSingleTapTask?.cancel()
                                pendingSingleTapTask = Task { @MainActor in
                                    try? await Task.sleep(for: .milliseconds(260))
                                    guard !Task.isCancelled else { return }
                                    lastTapTime = nil
                                    lastTapLocation = nil
                                    applyRulerPosition(t: targetT, visibleAnchors: visibleAnchors, animated: true)
                                }
                            } else {
                                lastTapTime = nil
                                lastTapLocation = nil
                                applyRulerPosition(t: targetT, visibleAnchors: visibleAnchors, animated: true)
                            }
                        }
                )
                .onDisappear {
                    pendingSingleTapTask?.cancel()
                    pendingSingleTapTask = nil
                }
            }
            .frame(height: rulerHeight)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.tr("zoom_ruler.a11y_label"))
        .accessibilityValue(L10n.fmt("zoom_ruler.a11y_value_fmt", ZoomSuperSamplingPlan.formatZoomLabel(zoomFactor), focalMM))
        .accessibilityAdjustableAction { direction in
            let currentT = normalized(for: zoomFactor)
            let delta: CGFloat = 0.05
            switch direction {
            case .increment:
                let next = zoom(forNormalized: min(1.0, currentT + delta))
                onZoomChange(next, true)
                Haptics.zoomTick()
            case .decrement:
                let next = zoom(forNormalized: max(0.0, currentT - delta))
                onZoomChange(next, true)
                Haptics.zoomTick()
            @unknown default:
                break
            }
        }
    }

    private func applyRulerPosition(
        t: CGFloat,
        visibleAnchors: [(zoom: CGFloat, label: String)],
        animated: Bool
    ) {
        let prevT = lastDragNormalizedT
        lastDragNormalizedT = t

        var target = zoom(forNormalized: t)
        var hitAnchor: CGFloat? = nil

        if let currentSnapped = snappedAnchor {
            let currentAnchorT = normalized(for: currentSnapped)
            if abs(t - currentAnchorT) < anchorExitRadius {
                hitAnchor = currentSnapped
                target = currentSnapped
            }
        }

        if hitAnchor == nil {
            for anchor in visibleAnchors {
                let anchorT = normalized(for: anchor.zoom)
                if abs(t - anchorT) < anchorEnterRadius {
                    hitAnchor = anchor.zoom
                    target = anchor.zoom
                    break
                }
            }
        }

        if let hitAnchor {
            if snappedAnchor != hitAnchor || animated {
                snappedAnchor = hitAnchor
                lastTickBucket = Int((normalized(for: hitAnchor) * CGFloat(tickCount - 1)).rounded())
                Haptics.zoomDetent()
            }
        } else {
            let crossedAnchor: CGFloat? = {
                guard !animated, let prevT else { return nil }
                let low = min(prevT, t)
                let high = max(prevT, t)
                for anchor in visibleAnchors {
                    let at = normalized(for: anchor.zoom)
                    if at > low && at < high && snappedAnchor != anchor.zoom {
                        return anchor.zoom
                    }
                }
                return nil
            }()

            snappedAnchor = nil
            let bucket = Int((t * CGFloat(tickCount - 1)).rounded())
            if crossedAnchor != nil {
                lastTickBucket = bucket
                Haptics.zoomDetent()
            } else if animated {
                lastTickBucket = bucket
                Haptics.tap()
            } else if lastTickBucket != bucket {
                lastTickBucket = bucket
                Haptics.zoomTick()
            }
        }

        onZoomChange(target, animated)
    }
}
#endif
