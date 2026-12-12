#if os(iOS)
import UIKit

/// 全局统一触觉反馈引擎（预热生成器 + 高频拖动刻度节流，提供接近实体相机机械转盘的清脆手感）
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

    /// 预热无极变焦刻度与磁吸顿挫马达，消除起手首格震动延迟
    public static func prepareZoomDial() {
        lightImpact.prepare()
        rigidImpact.prepare()
        mediumImpact.prepare()
    }

    /// 精密刻度/网格跨格微震（带 24ms 最小间隔防糊振，模拟物理波轮刻度感）
    public static func tick() {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastTickTime >= 0.024 else { return }
        lastTickTime = now
        selectionGen.selectionChanged()
        selectionGen.prepare()
    }

    /// 无极变焦机械刻度感（轻脆刚性微敲，捏合与滑动标尺时手感清晰不发闷）
    public static func zoomTick() {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastZoomTickTime >= 0.022 else { return }
        lastZoomTickTime = now
        rigidImpact.impactOccurred(intensity: 0.42)
        rigidImpact.prepare()
    }

    /// 无极变焦跨越/磁吸到经典焦段（1× / 1.5× / 2× / 5× / 10×）的清脆机械卡位顿挫
    public static func zoomDetent() {
        let now = CFAbsoluteTimeGetCurrent()
        lastZoomTickTime = now
        lastTickTime = now
        rigidImpact.impactOccurred(intensity: 0.88)
        rigidImpact.prepare()
    }

    /// 吸附到零点 / 基准点 / 中心轴的清脆定位卡顿感
    public static func detent() {
        lastTickTime = CFAbsoluteTimeGetCurrent()
        mediumImpact.impactOccurred(intensity: 0.78)
        mediumImpact.prepare()
    }

    /// 常规按钮、开关、焦段、选项卡点击反馈
    public static func tap() {
        lightImpact.impactOccurred(intensity: 0.70)
        lightImpact.prepare()
    }

    /// 轻柔交互反馈（长按原片对比、双击缩放、隐藏/显示工具栏）
    public static func soft() {
        softImpact.impactOccurred(intensity: 0.72)
        softImpact.prepare()
    }

    /// 实体快门按下清脆阻尼感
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
