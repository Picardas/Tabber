import AppKit

extension ScrollStepper.Input {
    /// A scroll event's values, as `ScrollStepper` takes them (the panel's view and the scroll tap).
    nonisolated init(_ event: NSEvent) {
        self.init(deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
                  lineDeltaX: event.deltaX, lineDeltaY: event.deltaY, precise: event.hasPreciseScrollingDeltas,
                  phase: Self.phase(event.phase), momentum: Self.phase(event.momentumPhase),
                  invertedFromDevice: event.isDirectionInvertedFromDevice, time: event.timestamp)
    }

    private nonisolated static func phase(_ phase: NSEvent.Phase) -> ScrollStepper.Phase {
        if phase.contains(.began) { return .began }
        if phase.contains(.changed) { return .changed }
        if phase.contains(.stationary) { return .stationary }
        if phase.contains(.ended) { return .ended }
        if phase.contains(.cancelled) { return .cancelled }
        if phase.contains(.mayBegin) { return .mayBegin }
        return .none
    }
}
