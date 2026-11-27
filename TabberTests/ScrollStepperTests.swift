import Foundation
import Testing
@testable import Tabber

/// Wheel lines and trackpad points as `SwitcherItemsView` passes them. A wheel turned down reads -1
/// from the device; with natural scrolling on, the system delivers +1 with `invertedFromDevice`. Precise events
/// carry a line delta of a tenth of their points, as synthesized ones do, unless `lines` says otherwise (a real
/// trackpad's: 0 on most of a slow swipe's events).
private extension ScrollStepper.Input {
    static func wheel(device lines: Double, at time: TimeInterval, natural: Bool = false) -> Self {
        Self(deltaY: natural ? -lines : lines, invertedFromDevice: natural, time: time)
    }

    /// A smooth-scrolling mouse: continuous (precise) points with no phase.
    static func smooth(device points: Double, at time: TimeInterval, natural: Bool = false) -> Self {
        let flip = natural ? -1.0 : 1.0
        return Self(deltaY: points * flip, lineDeltaY: points / 10 * flip, precise: true, invertedFromDevice: natural,
                    time: time)
    }

    static func trackpad(device points: Double, _ phase: ScrollStepper.Phase = .changed, at time: TimeInterval,
                         x: Double = 0, lines: Double? = nil, momentum: ScrollStepper.Phase = .none,
                         natural: Bool = true) -> Self {
        let flip = natural ? -1.0 : 1.0
        return Self(deltaX: x * flip, deltaY: points * flip, lineDeltaX: x / 10 * flip,
                    lineDeltaY: (lines ?? points / 10) * flip, precise: true,
                    phase: momentum == .none ? phase : .none, momentum: momentum, invertedFromDevice: natural, time: time)
    }
}

/// Measured arrival times for synthesized events: later than the
/// nominal spacing they were sent at, which native's step counts were measured with.
private enum Arrival {
    static let sent4ms: TimeInterval = 0.0045
    static let sent8ms: TimeInterval = 0.0108
    static let sent16ms: TimeInterval = 0.0175
    static let sent64ms: TimeInterval = 0.066
}

@Suite struct ScrollStepperWheelTests {
    @Test func aWheelTurnedDownMovesLeftAndUpMovesRight() {
        // A wheel turned down moves the selection left, to the previous app.
        var stepper = ScrollStepper()
        #expect(stepper.handle(.wheel(device: -1, at: 0)) == .init(steps: -1, firstWraps: false))
        #expect(stepper.handle(.wheel(device: 1, at: 1)) == .init(steps: 1, firstWraps: false))
    }

    @Test func naturalScrollingDoesntChangeTheDirection() {
        // With natural scrolling on or off, the device's own delta decides.
        for natural in [false, true] {
            var stepper = ScrollStepper()
            #expect(stepper.handle(.wheel(device: -1, at: 0, natural: natural)).steps == -1, "natural \(natural)")
            #expect(stepper.handle(.wheel(device: 1, at: 1, natural: natural)).steps == 1, "natural \(natural)")
        }
    }

    @Test func oneStepPerEventWhateverItsSize() {
        // Measured: one notch one step; a 30-line event still one; five fast notches five.
        var stepper = ScrollStepper()
        #expect(stepper.handle(.wheel(device: -30, at: 0)).steps == -1)
        #expect(stepper.handle(.wheel(device: -0.1, at: 0.01)).steps == -1)
        let steps = (0..<5).map { stepper.handle(.wheel(device: 1, at: 1 + Double($0) * 0.02)).steps }
        #expect(steps == [1, 1, 1, 1, 1])
    }

    @Test func continuousEventsWithNoPhaseStepByDistanceAtMostOncePerThirtiethOfASecond() {
        // Native behavior: a smooth-scrolling mouse's continuous events with no phase take the
        // trackpad's cap, not a step each: 10 of 2 pt or 10 pt (sent 16 ms apart), 5 steps; 30 of 1 pt (sent 8 ms
        // apart, arriving 10.8 ms apart), 8.
        let runs: [(points: Double, count: Int, interval: TimeInterval, steps: Int)] = [
            (2, 10, Arrival.sent16ms, 5), (10, 10, Arrival.sent16ms, 5), (1, 30, Arrival.sent8ms, 8),
        ]
        for run in runs {
            var stepper = ScrollStepper()
            let steps = (0..<run.count).reduce(0) { total, index in
                total + stepper.handle(.smooth(device: -run.points, at: Double(index) * run.interval)).steps
            }
            #expect(steps == -run.steps, "\(run.count)×\(run.points) pt every \(run.interval) s")
        }
    }

    @Test func continuousEventsWithNoPhaseKeepAWheelsDirection() {
        // Only the speed changed: turned down (negative from the device) still moves left, natural or not.
        for natural in [false, true] {
            var stepper = ScrollStepper()
            #expect(stepper.handle(.smooth(device: -3, at: 0, natural: natural)).steps == -1, "natural \(natural)")
            #expect(stepper.handle(.smooth(device: 3, at: 1, natural: natural)).steps == 1, "natural \(natural)")
        }
    }

    @Test func continuousEventsWithNoPhaseCanBeTunedBackToAStepEach() {
        var stepper = ScrollStepper(tuning: .init(continuousWithoutPhaseByDistance: false))
        let steps = (0..<10).map { stepper.handle(.smooth(device: -2, at: Double($0) * Arrival.sent16ms)).steps }
        #expect(steps == Array(repeating: -1, count: 10))
    }

    @Test func aZeroEventTakesNoStep() {
        var stepper = ScrollStepper()
        #expect(stepper.handle(.wheel(device: 0, at: 0)) == .none)
    }

    @Test func itNeverWrapsAtNativesTuning() {
        var stepper = ScrollStepper()
        for time in [0.0, 0.1, 5.0] { #expect(!stepper.handle(.wheel(device: 1, at: time)).firstWraps) }
    }

    @Test func wrappingCanBeTunedBackOn() {
        var stepper = ScrollStepper(tuning: .init(wrapsAtEnds: true))
        #expect(stepper.handle(.wheel(device: 1, at: 0)).firstWraps)
        #expect(!stepper.handle(.wheel(device: 1, at: 0.1)).firstWraps)
        stepper.reset()
        #expect(stepper.handle(.wheel(device: 1, at: 0.2)).firstWraps)
    }
}

@Suite struct ScrollStepperTrackpadTests {
    /// One gesture of `count` events `interval` apart, each `points` from the device (positive: fingers up,
    /// or left with `horizontal`): the steps it takes.
    private func gesture(_ stepper: inout ScrollStepper, points: Double, count: Int, interval: TimeInterval,
                         from start: TimeInterval = 0, horizontal: Bool = false) -> Int {
        var steps = stepper.handle(.trackpad(device: 0, .began, at: start)).steps
        for index in 0..<count {
            let time = start + Double(index) * interval
            steps += stepper.handle(horizontal ? .trackpad(device: 0, at: time, x: points)
                                               : .trackpad(device: points, at: time)).steps
        }
        steps += stepper.handle(.trackpad(device: 0, .ended, at: start + Double(count) * interval)).steps
        return steps
    }

    @Test func fastSwipesMeetTheTimeCapAsNativeDid() {
        // Native, synthesized pixel events (sent 16, 8, 4 or 64 ms apart; see `Arrival`): 15 events, 8 steps
        // whatever the size; 30 sent 8 ms apart, 8; 50, 13; 25 sent 4 ms apart, 4; 10 sent 8 ms apart, 3; 8 of
        // 1 pt sent 64 ms apart, 8. (Two fingers down: right.)
        let runs: [(points: Double, count: Int, interval: TimeInterval, steps: Int)] = [
            (5, 15, Arrival.sent16ms, 8), (60, 15, Arrival.sent16ms, 8), (1, 15, Arrival.sent16ms, 8),
            (5, 30, Arrival.sent8ms, 8), (2, 50, Arrival.sent8ms, 13), (16, 25, Arrival.sent4ms, 4),
            (4, 10, Arrival.sent8ms, 3), (1, 8, Arrival.sent64ms, 8),
        ]
        for run in runs {
            var stepper = ScrollStepper()
            #expect(gesture(&stepper, points: -run.points, count: run.count, interval: run.interval) == run.steps,
                    "\(run.count)×\(run.points) pt every \(run.interval) s")
        }
    }

    /// A real swipe: events 1/60 s apart, each moving `points` (fingers up positive), with a line delta only on
    /// the events at `lineAt` (indexes).
    private func realSwipe(_ stepper: inout ScrollStepper, points: Double, count: Int, lineAt: Set<Int>,
                           line: Double) -> Int {
        var steps = stepper.handle(.trackpad(device: 0, .began, at: 0)).steps
        for index in 0..<count {
            let time = Double(index) / 60
            steps += stepper.handle(.trackpad(device: points, at: time, lines: lineAt.contains(index) ? line : 0)).steps
        }
        return steps
    }

    @Test func aRealSwipeStepsOnlyOnTheEventsThatCarryALine() {
        // 14 events of 2 pt, a line on 4 of them: 3 steps (the second line comes 1/30 s after the first, inside
        // the cap).
        var slow = ScrollStepper()
        #expect(realSwipe(&slow, points: -2, count: 14, lineAt: [1, 3, 4, 8], line: -0.3) == 3)
        // A line on every event: every third one steps, 5.
        var everyPoint = ScrollStepper()
        #expect(realSwipe(&everyPoint, points: -2, count: 14, lineAt: Set(0..<14), line: -0.3) == 5)
    }

    @Test func aFasterSwipeHasMoreLinesSoMovesMore() {
        // A line on 13 events in a row, 1/60 s apart: the cap takes every third, 5 steps. As long but slower,
        // with 2 lines: 2 steps.
        var fast = ScrollStepper()
        #expect(realSwipe(&fast, points: -6, count: 27, lineAt: Set(1...13), line: -0.4) == 5)
        var slow = ScrollStepper()
        #expect(realSwipe(&slow, points: -1, count: 27, lineAt: [6, 21], line: -0.6) == 2)
    }

    @Test func pointsWithNoLineTakeNoStep() {
        var stepper = ScrollStepper()
        #expect(realSwipe(&stepper, points: -3, count: 30, lineAt: [], line: 0) == 0)
    }

    @Test func twoFingersUpOrLeftMoveLeftAndDownOrRightMoveRight() {
        // The owner, by hand, with natural scrolling on; and the device's own direction whatever the setting.
        for natural in [false, true] {
            var stepper = ScrollStepper()
            _ = stepper.handle(.trackpad(device: 0, .began, at: 0, natural: natural))
            #expect(stepper.handle(.trackpad(device: 3, at: 0.01, natural: natural)).steps == -1, "up, natural \(natural)")
            #expect(stepper.handle(.trackpad(device: -3, at: 0.05, natural: natural)).steps == 1, "down, natural \(natural)")
            #expect(stepper.handle(.trackpad(device: 0, at: 0.09, x: 3, natural: natural)).steps == -1, "left, natural \(natural)")
            #expect(stepper.handle(.trackpad(device: 0, at: 0.13, x: -3, natural: natural)).steps == 1, "right, natural \(natural)")
        }
    }

    @Test func aWheelTurnedDownAndTwoFingersUpBothMoveLeft() {
        var wheel = ScrollStepper()
        #expect(wheel.handle(.wheel(device: -1, at: 0, natural: true)).steps == -1)
        var trackpad = ScrollStepper()
        _ = trackpad.handle(.trackpad(device: 0, .began, at: 0))
        #expect(trackpad.handle(.trackpad(device: 2, at: 0.01)).steps == -1)
    }

    @Test func horizontalSwipesCountWhenTheyreTheLargerAxis() {
        var stepper = ScrollStepper()
        #expect(gesture(&stepper, points: 2, count: 10, interval: 0.016, horizontal: true) < 0)
        var vertical = ScrollStepper(tuning: .init(usesHorizontal: false))
        #expect(gesture(&vertical, points: 2, count: 10, interval: 0.016, horizontal: true) == 0)
    }

    @Test func theFirstEventOfAGestureStepsAtOnce() {
        var stepper = ScrollStepper()
        _ = stepper.handle(.trackpad(device: 0, .began, at: 0))
        #expect(stepper.handle(.trackpad(device: -1, at: 0.001)).steps == 1)
        #expect(stepper.handle(.trackpad(device: -1, at: 0.010)).steps == 0)
        // A new gesture steps at once again, however soon.
        _ = stepper.handle(.trackpad(device: 0, .ended, at: 0.012))
        _ = stepper.handle(.trackpad(device: 0, .mayBegin, at: 0.014))
        #expect(stepper.handle(.trackpad(device: -1, at: 0.015)).steps == 1)
    }

    @Test func turningBackStartsTheDistanceAfresh() {
        var stepper = ScrollStepper()
        _ = stepper.handle(.trackpad(device: 0, .began, at: 0))
        #expect(stepper.handle(.trackpad(device: -1, at: 0.1, lines: -0.04)).steps == 0)
        // 0.04 of a line down, then 0.03 up: not a step either way.
        #expect(stepper.handle(.trackpad(device: 1, at: 0.2, lines: 0.03)).steps == 0)
        #expect(stepper.handle(.trackpad(device: 1, at: 0.3, lines: 0.03)).steps == -1)
    }

    @Test func backAndForthComesBackToTheStart() {
        // Measured: 100 pt down then 100 pt up nets 0.
        var stepper = ScrollStepper()
        let down = gesture(&stepper, points: -2, count: 50, interval: 0.008)
        let up = gesture(&stepper, points: 2, count: 50, interval: 0.008, from: 1)
        #expect(down == -up)
        #expect(down != 0)
    }

    @Test func momentumIsIgnoredByDefaultAndCanBeUsed() {
        var stepper = ScrollStepper()
        _ = gesture(&stepper, points: -4, count: 10, interval: 0.008)
        #expect(stepper.handle(.trackpad(device: -8, at: 0.2, momentum: .began)) == .none)
        #expect(stepper.handle(.trackpad(device: -8, at: 0.3, momentum: .changed)) == .none)

        var coasting = ScrollStepper(tuning: .init(usesMomentum: true))
        _ = gesture(&coasting, points: -4, count: 1, interval: 0.008)
        #expect(coasting.handle(.trackpad(device: -8, at: 0.2, momentum: .changed)).steps == 1)
        #expect(coasting.handle(.trackpad(device: -8, at: 0.21, momentum: .changed)).steps == 0)
    }

    @Test func endedAndCancelledEventsTakeNoStep() {
        var stepper = ScrollStepper()
        _ = stepper.handle(.trackpad(device: 0, .began, at: 0))
        #expect(stepper.handle(.trackpad(device: 9, .ended, at: 0.1)) == .none)
        #expect(stepper.handle(.trackpad(device: 9, .cancelled, at: 0.2)) == .none)
    }

    @Test func resetStartsAfresh() {
        var stepper = ScrollStepper()
        _ = stepper.handle(.trackpad(device: 0, .began, at: 0))
        _ = stepper.handle(.trackpad(device: -0.3, at: 0.001))
        stepper.reset()
        #expect(stepper.pendingLines == 0)
        #expect(stepper.handle(.trackpad(device: -1, at: 0.002)).steps == 1)
    }
}

@Suite struct SwitcherStateScrollTests {
    private func shown(_ items: [SwitcherItemID], selecting index: Int) -> SwitcherState {
        var state = SwitcherState(timing: .test)
        _ = state.handle(.open(items: items, frontmost: items.first, backward: false), at: 0)
        _ = state.handle(.tabUp, at: 0.05)
        _ = state.handle(.tick(commandDown: true), at: 0.2)
        _ = state.handle(.scroll(steps: index - state.selection, firstWraps: false), at: 0.3)
        #expect(state.selection == index)
        return state
    }

    @Test func scrollingMovesTheSelectionBothWays() {
        var state = shown([1, 2, 3, 4], selecting: 1)
        #expect(state.handle(.scroll(steps: 2, firstWraps: true), at: 0.4) == [.select(3)])
        #expect(state.handle(.scroll(steps: -1, firstWraps: false), at: 0.5) == [.select(2)])
    }

    @Test func aGesturesFirstStepWrapsLikeAFreshArrowPress() {
        var state = shown([1, 2, 3], selecting: 2)
        #expect(state.handle(.scroll(steps: 1, firstWraps: true), at: 0.4) == [.select(0)])
        var back = shown([1, 2, 3], selecting: 0)
        #expect(back.handle(.scroll(steps: -1, firstWraps: true), at: 0.4) == [.select(2)])
    }

    @Test func laterStepsStopAtTheEndsLikeARepeat() {
        var state = shown([1, 2, 3], selecting: 2)
        #expect(state.handle(.scroll(steps: 1, firstWraps: false), at: 0.4) == [])
        #expect(state.selection == 2)
        var back = shown([1, 2, 3], selecting: 0)
        #expect(back.handle(.scroll(steps: -1, firstWraps: false), at: 0.4) == [])
    }

    @Test func aWrappingStepThenStopsOnTheFarSide() {
        // At the end, a 3-step flick wraps once, then runs on from the start and stops nowhere past it.
        var state = shown([1, 2, 3, 4], selecting: 3)
        #expect(state.handle(.scroll(steps: 3, firstWraps: true), at: 0.4) == [.select(2)])
        var short = shown([1, 2], selecting: 1)
        #expect(short.handle(.scroll(steps: 4, firstWraps: true), at: 0.4) == [])
        #expect(short.selection == 1)
    }

    @Test func scrollingBeforeThePanelShowsDoesNothing() {
        var state = SwitcherState(timing: .test)
        _ = state.handle(.open(items: [1, 2, 3], frontmost: 1, backward: false), at: 0)
        #expect(state.handle(.scroll(steps: 1, firstWraps: true), at: 0.05) == [])
        #expect(state.selection == 1)
    }
}
