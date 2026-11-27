import Testing
@testable import Tabber

/// Core Animation's ease-in-ease-out (`CAMediaTimingFunctionName.easeInEaseOut`).
nonisolated private let easeInEaseOut = TimingCurve(x1: 0.42, y1: 0, x2: 0.58, y2: 1)
nonisolated private let linear = TimingCurve(x1: 0, y1: 0, x2: 1, y2: 1)
/// Core Animation's ease-in (`CAMediaTimingFunctionName.easeIn`).
nonisolated private let easeIn = TimingCurve(x1: 0.42, y1: 0, x2: 1, y2: 1)

@Suite struct TimingCurveTests {
    @Test(arguments: [easeInEaseOut, linear, easeIn])
    func everyCurveRunsFromZeroToOne(curve: TimingCurve) {
        #expect(abs(curve.value(at: 0)) < 1e-6)
        #expect(abs(curve.value(at: 1) - 1) < 1e-6)
    }

    @Test func aLinearCurveIsItsOwnInput() {
        for step in 0...20 {
            let time = Double(step) / 20
            #expect(abs(linear.value(at: time) - time) < 1e-6)
        }
    }

    @Test func easeInEaseOutStartsAndEndsSoftlyAndIsSymmetric() {
        #expect(abs(easeInEaseOut.value(at: 0.5) - 0.5) < 1e-6)
        #expect(easeInEaseOut.value(at: 0.1) < 0.1)
        #expect(easeInEaseOut.value(at: 0.9) > 0.9)
        for step in 1..<20 {
            let time = Double(step) / 20
            #expect(abs(easeInEaseOut.value(at: time) + easeInEaseOut.value(at: 1 - time) - 1) < 1e-5)
        }
    }

    @Test(arguments: [easeInEaseOut, linear, easeIn])
    func progressNeverGoesBackwards(curve: TimingCurve) {
        var last = curve.value(at: 0)
        for step in 1...100 {
            let value = curve.value(at: Double(step) / 100)
            #expect(value >= last - 1e-9)
            last = value
        }
    }

    @Test func timesOutsideTheCurveAreClamped() {
        #expect(easeInEaseOut.value(at: -1) == easeInEaseOut.value(at: 0))
        #expect(easeInEaseOut.value(at: 2) == easeInEaseOut.value(at: 1))
    }
}
