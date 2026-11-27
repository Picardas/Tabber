/// A cubic Bézier timing curve from (0, 0) to (1, 1), as Core Animation defines one
/// (`CAMediaTimingFunction`'s two inner control points): `value(at:)` is how far an
/// animation has got at a point in its time, both from 0 to 1.
nonisolated struct TimingCurve: Sendable, Equatable {
    var x1: Double
    var y1: Double
    var x2: Double
    var y2: Double

    /// Progress at `time` (0 to 1, clamped): the curve's y where its x is `time`.
    func value(at time: Double) -> Double {
        let x = min(max(time, 0), 1)
        return Self.sample(y1, y2, at: parameter(for: x))
    }

    /// The curve's parameter where its x is `x`: Newton's method, then bisection
    /// should it not settle (x(t) rises monotonically for control x in 0...1).
    private func parameter(for x: Double) -> Double {
        let tolerance = 1e-7
        var t = x
        for _ in 0..<8 {
            let error = Self.sample(x1, x2, at: t) - x
            if abs(error) < tolerance { return t }
            let slope = Self.slope(x1, x2, at: t)
            guard abs(slope) > 1e-6 else { break }
            t -= error / slope
        }
        var low = 0.0, high = 1.0
        t = x
        while high - low > tolerance {
            let value = Self.sample(x1, x2, at: t)
            if abs(value - x) < tolerance { return t }
            if value < x { low = t } else { high = t }
            t = (low + high) / 2
        }
        return t
    }

    /// One coordinate of the curve at parameter `t`, from its two inner control points.
    private static func sample(_ p1: Double, _ p2: Double, at t: Double) -> Double {
        let c = 3 * p1, b = 3 * (p2 - p1) - c, a = 1 - c - b
        return ((a * t + b) * t + c) * t
    }

    private static func slope(_ p1: Double, _ p2: Double, at t: Double) -> Double {
        let c = 3 * p1, b = 3 * (p2 - p1) - c, a = 1 - c - b
        return (3 * a * t + 2 * b) * t + c
    }
}
