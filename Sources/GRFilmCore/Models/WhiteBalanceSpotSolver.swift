import Foundation
import CoreGraphics
import simd

/// 点测白平衡（取白点）纯数学解算结果
public enum SpotWhiteBalanceOutcome: Equatable, Sendable {
    /// 解算成功，返回归一化并钳制到硬件安全区间的新 RGB 白平衡增益
    case resolved(gains: SIMD3<Float>)
    /// 取样区域过暗（纯噪点），无法可靠估算白点
    case tooDark
    /// 取样区域过曝（通道截断），无法可靠估算白点
    case clippedHighlights
}

/// 相机点测白平衡（灰卡 / 白点吸管）纯值类型解算器：
/// - 精确映射 Aspect-Fill 取景点击坐标到 Core Image 原始帧采样区（已考虑方向与虚拟裁切）
/// - 根据当前硬件增益与滤镜前线性 RGB 均值反解中和偏色的新硬件增益，保证再次点测同一灰白区时严格收敛为不动点
public enum WhiteBalanceSpotSolver {
    /// 合法采样区线性亮度下限与高光截断上限
    public static let minLinearChannelMax: Float = 0.018
    public static let maxLinearChannelMin: Float = 0.965
    public static let maxLinearChannelPeak: Float = 0.985

    /// 将 SwiftUI 顶左归一化取景点击坐标 `(vx, vy) ∈ [0, 1]²` 映射为 Core Image 底左坐标系内的局部采样矩形
    public static func sampleRectInCIImage(
        normalizedViewPoint: CGPoint,
        viewfinderSize: CGSize,
        imageExtent: CGRect,
        patchFraction: CGFloat = 0.036
    ) -> CGRect {
        guard imageExtent.width > 1, imageExtent.height > 1 else {
            return imageExtent
        }
        let vx = min(1.0, max(0.0, normalizedViewPoint.x))
        let vy = min(1.0, max(0.0, normalizedViewPoint.y))

        let viewW = max(1.0, viewfinderSize.width)
        let viewH = max(1.0, viewfinderSize.height)
        let scale = max(viewW / imageExtent.width, viewH / imageExtent.height)
        let scaledW = imageExtent.width * scale
        let scaledH = imageExtent.height * scale
        let cropX = (scaledW - viewW) * 0.5
        let cropY = (scaledH - viewH) * 0.5

        let imgXTopDown = (vx * viewW + cropX) / scale
        let imgYTopDown = (vy * viewH + cropY) / scale

        // Core Image 原点在左下角，而 MetalPreviewRenderer 使用 destination.isFlipped = true
        let ciX = imageExtent.minX + imgXTopDown
        let ciY = imageExtent.maxY - imgYTopDown

        let side = max(8.0, min(imageExtent.width, imageExtent.height) * patchFraction)
        let half = side * 0.5
        let rawRect = CGRect(x: ciX - half, y: ciY - half, width: side, height: side)
        let clamped = rawRect.intersection(imageExtent)
        if clamped.width >= 1 && clamped.height >= 1 {
            return clamped
        }
        return CGRect(
            x: min(imageExtent.maxX - 2, max(imageExtent.minX, ciX - 1)),
            y: min(imageExtent.maxY - 2, max(imageExtent.minY, ciY - 1)),
            width: min(2, imageExtent.width),
            height: min(2, imageExtent.height)
        )
    }

    /// 由当前硬件白平衡增益与采样区滤镜前线性 RGB 均值计算中和偏色后的新硬件白平衡增益
    public static func solveNeutralizingGains(
        currentGains: SIMD3<Float>,
        sampledLinearRGB: SIMD3<Float>,
        maxGain: Float
    ) -> SpotWhiteBalanceOutcome {
        guard currentGains.x.isFinite, currentGains.y.isFinite, currentGains.z.isFinite,
              sampledLinearRGB.x.isFinite, sampledLinearRGB.y.isFinite, sampledLinearRGB.z.isFinite else {
            return .tooDark
        }

        let r = max(0, sampledLinearRGB.x)
        let g = max(0, sampledLinearRGB.y)
        let b = max(0, sampledLinearRGB.z)

        let peak = max(r, max(g, b))
        let floor = min(r, min(g, b))
        if peak < minLinearChannelMax {
            return .tooDark
        }
        if floor > maxLinearChannelMin || peak > maxLinearChannelPeak {
            return .clippedHighlights
        }

        let safeR = max(r, 1e-4)
        let safeG = max(g, 1e-4)
        let safeB = max(b, 1e-4)

        let baseR = max(1.0, currentGains.x)
        let baseG = max(1.0, currentGains.y)
        let baseB = max(1.0, currentGains.z)

        let rawR = baseR / safeR
        let rawG = baseG / safeG
        let rawB = baseB / safeB

        let minChannel = max(1e-6, min(rawR, min(rawG, rawB)))
        let upper = max(1.0, maxGain)
        let normR = min(upper, max(1.0, rawR / minChannel))
        let normG = min(upper, max(1.0, rawG / minChannel))
        let normB = min(upper, max(1.0, rawB / minChannel))

        return .resolved(gains: SIMD3<Float>(normR, normG, normB))
    }
}
