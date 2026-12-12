import Foundation
import CoreGraphics
import simd

public enum SpotWhiteBalanceOutcome: Equatable, Sendable {
    case resolved(gains: SIMD3<Float>)
    case tooDark
    case clippedHighlights
}

public enum WhiteBalanceSpotSolver {
    public static let minLinearChannelMax: Float = 0.018
    public static let maxLinearChannelMin: Float = 0.965
    public static let maxLinearChannelPeak: Float = 0.985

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
