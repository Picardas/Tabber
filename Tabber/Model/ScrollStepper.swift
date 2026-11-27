import Foundation

/// Turns panel scroll events into selection steps, matching native switcher behavior on macOS 27.2:
/// - Discrete wheel: one step per event regardless of size.
/// - Trackpad & phaseless continuous (`precise`): accumulates line deltas, capped at one step per ~1/30 s (`trackpadStepInterval`).
/// - Momentum is ignored; direction follows device coordinates (`isDirectionInvertedFromDevice` undone); stops at ends.
nonisolated struct ScrollStepper: Sendable {
    struct Tuning: Sendable, Equatable {
        /// Steps a wheel event takes, whatever its size (measured: 1).
        var wheelStepsPerEvent = 1
        /// A trackpad gesture steps each time this much line delta (`NSEvent.deltaX` or `deltaY`) has added up…
        /// (measured: any, the 0.1 line a synthesized 1 pt event carries included; a real trackpad's come in
        /// tenths, from 0.2 up)
        var trackpadLinesPerStep: Double = 0.05
        /// Minimum time between trackpad steps (~1/30 s, just over two 60 Hz frames).
        var trackpadStepInterval: TimeInterval = 0.034
        /// Whether continuous (`precise`) events with no phase step by distance with the trackpad's cap
        /// rather than once each (measured: yes).
        var continuousWithoutPhaseByDistance = true
        /// Whether momentum (scrolling that carries on after the fingers lift) takes steps (measured: no).
        var usesMomentum = false
        /// The step a positive device delta (before the natural-scrolling inversion) takes. A wheel turned
        /// down reads negative and moves left, so for a wheel positive is forward.
        var wheelForwardForPositiveDelta = true
        /// Two fingers up or left read positive and move left, so for a trackpad positive is back.
        var trackpadForwardForPositiveDelta = false
        /// Whether a gesture's first step wraps round at an end (no, native stops).
        var wrapsAtEnds = false
        /// Whether horizontal scrolling counts too, the larger of the two axes used (a swipe
        /// left moves left, right right).
        var usesHorizontal = true
    }

    /// A gesture's phase, or momentum's, as AppKit reports it (`NSEvent.Phase`).
    enum Phase: Sendable, Equatable {
        case none, mayBegin, began, changed, stationary, ended, cancelled
    }

    /// One scroll event's values.
    struct Input: Sendable, Equatable {
        /// `scrollingDeltaX` and `scrollingDeltaY`, as the system delivers them: after its
        /// natural-scrolling inversion when `invertedFromDevice`.
        var deltaX: Double = 0
        var deltaY: Double
        /// `deltaX` and `deltaY`: the line delta, inverted alike. For precise events it's 0 on most of a slow
        /// swipe's events, and what a trackpad steps on.
        var lineDeltaX: Double = 0
        var lineDeltaY: Double = 0
        /// `hasPreciseScrollingDeltas`: points (trackpad, Magic Mouse) rather than wheel lines.
        var precise: Bool = false
        var phase: Phase = .none
        var momentum: Phase = .none
        /// `isDirectionInvertedFromDevice`: natural scrolling flipped these deltas.
        var invertedFromDevice: Bool = false
        /// When it came (seconds, any monotonic clock).
        var time: TimeInterval
    }

    /// What to do with one event.
    struct Output: Sendable, Equatable {
        /// Steps to move: positive is the next item (to the right), negative the previous.
        var steps: Int
        /// Whether the first of them wraps round at an end (never, at native's tuning).
        var firstWraps: Bool

        static let none = Output(steps: 0, firstWraps: false)
    }

    var tuning: Tuning
    /// When this trackpad gesture last took a step; nil before its first.
    private var lastTrackpadStep: TimeInterval?
    /// This gesture's line delta not yet stepped, in the device's direction, signed.
    private(set) var pendingLines: Double = 0
    /// Whether this gesture has taken a step yet (for `wrapsAtEnds`).
    private var steppedThisGesture = false

    init(tuning: Tuning = Tuning()) {
        self.tuning = tuning
    }

    mutating func handle(_ input: Input) -> Output {
        if input.momentum != .none {
            guard tuning.usesMomentum else { return .none }
        } else if input.phase == .began || input.phase == .mayBegin {
            startGesture()
        }
        guard input.phase != .ended, input.phase != .cancelled else { return .none }
        let gesture = input.precise && (input.phase != .none || input.momentum != .none)
        let byDistance = gesture || (input.precise && tuning.continuousWithoutPhaseByDistance)
        let delivered = byDistance
            ? Self.dominant(x: input.lineDeltaX, y: input.lineDeltaY, usesHorizontal: tuning.usesHorizontal)
            : Self.dominant(x: input.deltaX, y: input.deltaY, usesHorizontal: tuning.usesHorizontal)
        guard delivered != 0 else { return .none }
        // The device's own direction: the natural-scrolling inversion undone.
        let device = input.invertedFromDevice ? -delivered : delivered

        let steps: Int
        if byDistance {
            // A gesture, or continuous events with no phase: on the line delta, at most once per interval. A turn
            // the other way starts afresh. Phaseless events keep a wheel's direction.
            if pendingLines != 0, (pendingLines > 0) != (device > 0) { pendingLines = 0 }
            pendingLines += device
            guard abs(pendingLines) >= tuning.trackpadLinesPerStep else { return .none }
            if let last = lastTrackpadStep, input.time - last < tuning.trackpadStepInterval { return .none }
            lastTrackpadStep = input.time
            let forward = gesture ? tuning.trackpadForwardForPositiveDelta : tuning.wheelForwardForPositiveDelta
            steps = (pendingLines > 0) == forward ? 1 : -1
            // One step at most an event; what's left over a fast swipe's cap isn't saved up.
            pendingLines = 0
        } else {
            // A wheel's line events: a step per event.
            let sign = (device > 0) == tuning.wheelForwardForPositiveDelta ? 1 : -1
            steps = sign * max(tuning.wheelStepsPerEvent, 1)
        }
        let wraps = tuning.wrapsAtEnds && !steppedThisGesture
        steppedThisGesture = true
        return Output(steps: steps, firstWraps: wraps)
    }

    /// A new session: nothing carries over.
    mutating func reset() {
        startGesture()
    }

    private mutating func startGesture() {
        lastTrackpadStep = nil
        pendingLines = 0
        steppedThisGesture = false
    }

    /// The axis scrolled more, or only Y.
    private static func dominant(x: Double, y: Double, usesHorizontal: Bool) -> Double {
        guard usesHorizontal, abs(x) > abs(y) else { return y }
        return x
    }
}
