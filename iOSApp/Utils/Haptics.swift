#if os(iOS)
import UIKit

@MainActor
public enum Haptics {
    private static let selectionGen: UISelectionFeedbackGenerator = {
        let g = UISelectionFeedbackGenerator()
        g.prepare()
        return g
    }()

    private static let lightImpact: UIImpactFeedbackGenerator = {
        let g = UIImpactFeedbackGenerator(style: .light)
        g.prepare()
        return g
    }()

    private static let rigidImpact: UIImpactFeedbackGenerator = {
        let g = UIImpactFeedbackGenerator(style: .rigid)
        g.prepare()
        return g
    }()

    private static let mediumImpact: UIImpactFeedbackGenerator = {
        let g = UIImpactFeedbackGenerator(style: .medium)
        g.prepare()
        return g
    }()

    private static let softImpact: UIImpactFeedbackGenerator = {
        let g = UIImpactFeedbackGenerator(style: .soft)
        g.prepare()
        return g
    }()

    private static let notificationGen: UINotificationFeedbackGenerator = {
        let g = UINotificationFeedbackGenerator()
        g.prepare()
        return g
    }()

    private static var lastTickTime: CFAbsoluteTime = 0
    private static var lastZoomTickTime: CFAbsoluteTime = 0

    public static func prepareZoomDial() {
        lightImpact.prepare()
        rigidImpact.prepare()
        mediumImpact.prepare()
    }

    public static func tick() {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastTickTime >= 0.024 else { return }
        lastTickTime = now
        selectionGen.selectionChanged()
        selectionGen.prepare()
    }

    public static func zoomTick() {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastZoomTickTime >= 0.022 else { return }
        lastZoomTickTime = now
        rigidImpact.impactOccurred(intensity: 0.42)
        rigidImpact.prepare()
    }

    public static func zoomDetent() {
        let now = CFAbsoluteTimeGetCurrent()
        lastZoomTickTime = now
        lastTickTime = now
        rigidImpact.impactOccurred(intensity: 0.88)
        rigidImpact.prepare()
    }

    public static func detent() {
        lastTickTime = CFAbsoluteTimeGetCurrent()
        mediumImpact.impactOccurred(intensity: 0.78)
        mediumImpact.prepare()
    }

    public static func tap() {
        lightImpact.impactOccurred(intensity: 0.70)
        lightImpact.prepare()
    }

    public static func soft() {
        softImpact.impactOccurred(intensity: 0.72)
        softImpact.prepare()
    }

    public static func shutter() {
        rigidImpact.impactOccurred(intensity: 0.95)
        rigidImpact.prepare()
    }

    public static func success() {
        notificationGen.notificationOccurred(.success)
        notificationGen.prepare()
    }

    public static func warning() {
        notificationGen.notificationOccurred(.warning)
        notificationGen.prepare()
    }

    public static func error() {
        notificationGen.notificationOccurred(.error)
        notificationGen.prepare()
    }
}
#endif
