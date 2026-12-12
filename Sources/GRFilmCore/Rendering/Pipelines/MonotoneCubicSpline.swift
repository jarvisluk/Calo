import Foundation
import simd

/// 保单调三次埃尔米特样条（Fritsch-Carlson PCHIP，C¹ 连续且严格保持节点单调性，零过冲、零振铃）
///
/// 用于精确插值胶片实测 H&D 密度表、相机固件硬件影调表与实测亮度-饱和度曲线：
/// - 等间距节点采用 O(1) 直接索引寻址，单次求值仅数次 FMA，33³ LUT 烘焙可达毫秒级
/// - 非等间距节点（如 ColorChecker 实测灰阶节点）采用二分查找，同样严格保单调
internal struct MonotoneCubicSpline: Sendable {
    let xs: [Float]
    let ys: [Float]
    let tangents: [Float]
    let isUniform: Bool
    let xMin: Float
    let xMax: Float
    let invStep: Float

    init(xs: [Float], ys: [Float], uniform: Bool = false) {
        precondition(xs.count == ys.count && xs.count >= 2, "PCHIP requires >= 2 matching knots")
        self.xs = xs
        self.ys = ys
        self.xMin = xs.first!
        self.xMax = xs.last!
        let n = xs.count

        if uniform {
            self.isUniform = true
            self.invStep = Float(n - 1) / max(1e-6, xMax - xMin)
        } else {
            self.isUniform = false
            self.invStep = 0.0
        }

        // Fritsch-Carlson 加权调和平均切线斜率（数学保证区间内无任何极值过冲）
        var h = [Float](repeating: 0.0, count: n - 1)
        var d = [Float](repeating: 0.0, count: n - 1)
        for i in 0..<(n - 1) {
            h[i] = max(1e-6, xs[i + 1] - xs[i])
            d[i] = (ys[i + 1] - ys[i]) / h[i]
        }

        var m = [Float](repeating: 0.0, count: n)
        if n == 2 {
            m[0] = d[0]
            m[1] = d[0]
        } else {
            for i in 1..<(n - 1) {
                if d[i - 1] * d[i] > 0.0 {
                    let w1 = 2.0 * h[i] + h[i - 1]
                    let w2 = h[i] + 2.0 * h[i - 1]
                    m[i] = (w1 + w2) / (w1 / d[i - 1] + w2 / d[i])
                } else {
                    m[i] = 0.0
                }
            }
            // 保形单侧端点斜率
            var m0 = ((2.0 * h[0] + h[1]) * d[0] - h[0] * d[1]) / (h[0] + h[1])
            if m0 * d[0] <= 0.0 {
                m0 = 0.0
            } else if d[0] * d[1] <= 0.0 && abs(m0) > 3.0 * abs(d[0]) {
                m0 = 3.0 * d[0]
            }
            m[0] = m0

            let last = n - 1
            var mLast = ((2.0 * h[last - 1] + h[last - 2]) * d[last - 1] - h[last - 1] * d[last - 2])
                / (h[last - 1] + h[last - 2])
            if mLast * d[last - 1] <= 0.0 {
                mLast = 0.0
            } else if d[last - 1] * d[last - 2] <= 0.0 && abs(mLast) > 3.0 * abs(d[last - 1]) {
                mLast = 3.0 * d[last - 1]
            }
            m[last] = mLast
        }
        self.tangents = m
    }

    /// 便捷构造等间距 [xMin, xMax] PCHIP 样条（O(1) 极速求值）
    init(xMin: Float, xMax: Float, ys: [Float]) {
        let n = ys.count
        let step = (xMax - xMin) / Float(max(1, n - 1))
        let xs = (0..<n).map { xMin + Float($0) * step }
        self.init(xs: xs, ys: ys, uniform: true)
    }

    @inline(__always)
    func evaluate(_ x: Float) -> Float {
        if x <= xMin { return ys[0] }
        if x >= xMax { return ys[ys.count - 1] }

        let lo: Int
        if isUniform {
            lo = min(xs.count - 2, max(0, Int((x - xMin) * invStep)))
        } else {
            var l = 0
            var r = xs.count - 1
            while r - l > 1 {
                let mid = (l + r) >> 1
                if xs[mid] <= x { l = mid } else { r = mid }
            }
            lo = l
        }

        let hi = lo + 1
        let h = xs[hi] - xs[lo]
        let t = (x - xs[lo]) / h
        let t2 = t * t
        let t3 = t2 * t
        let h00 = 2.0 * t3 - 3.0 * t2 + 1.0
        let h10 = t3 - 2.0 * t2 + t
        let h01 = -2.0 * t3 + 3.0 * t2
        let h11 = t3 - t2
        return h00 * ys[lo] + h10 * h * tangents[lo] + h01 * ys[hi] + h11 * h * tangents[hi]
    }
}

/// 三通道（C/M/Y 或 R/G/B）同步等间距保单调 PCHIP 样条（单次寻址、SIMD 友好）
internal struct MonotoneCubicSpline3Ch: Sendable {
    let r: MonotoneCubicSpline
    let g: MonotoneCubicSpline
    let b: MonotoneCubicSpline

    init(xMin: Float, xMax: Float, rYs: [Float], gYs: [Float], bYs: [Float]) {
        self.r = MonotoneCubicSpline(xMin: xMin, xMax: xMax, ys: rYs)
        self.g = MonotoneCubicSpline(xMin: xMin, xMax: xMax, ys: gYs)
        self.b = MonotoneCubicSpline(xMin: xMin, xMax: xMax, ys: bYs)
    }

    @inline(__always)
    func evaluate(_ v: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(r.evaluate(v.x), g.evaluate(v.y), b.evaluate(v.z))
    }

    /// 求反函数：在单调通道上求解 `spline(x) == target`（仅用于启动/编译期预校准放大机滤色片，不在 33³ 热点循环内执行）
    func solveInverse(target: SIMD3<Float>, increasing: Bool) -> SIMD3<Float> {
        func solve1D(_ sp: MonotoneCubicSpline, _ yTarget: Float) -> Float {
            var lo = sp.xMin
            var hi = sp.xMax
            for _ in 0..<40 {
                let mid = 0.5 * (lo + hi)
                let val = sp.evaluate(mid)
                if increasing {
                    if val < yTarget { lo = mid } else { hi = mid }
                } else {
                    if val > yTarget { lo = mid } else { hi = mid }
                }
            }
            return 0.5 * (lo + hi)
        }
        return SIMD3<Float>(
            solve1D(r, target.x),
            solve1D(g, target.y),
            solve1D(b, target.z)
        )
    }
}
