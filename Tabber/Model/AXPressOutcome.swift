import ApplicationServices

/// What a press's result says, for W's close button.
nonisolated enum AXPressOutcome: Equatable, Sendable, CustomStringConvertible {
    case pressed
    /// The press went out, but the app didn't answer in time: it's running a modal
    /// alert (`runModal`) that the press opened, such as Terminal's or Safari's
    /// "quit anyway?" or "save changes?", and replies only once that's dismissed.
    case pressedNoReply
    case failed

    /// Whether the press counts as made, so nothing beeps.
    var wasSent: Bool { self != .failed }

    /// How `SessionActions` sees the press: both `.pressed` and `.pressedNoReply` went out, so
    /// neither beeps and both watch for the window to close.
    var sessionOutcome: SessionActions.Outcome {
        wasSent ? .pressed : .failed
    }

    /// For the log.
    var description: String {
        switch self {
        case .pressed: "pressed"
        case .pressedNoReply: "pressed, no reply"
        case .failed: "failed"
        }
    }

    /// The outcome of `AXUIElementPerformAction(kAXPressAction)`. Callers press only once
    /// every read before it has succeeded, so the app was answering a moment ago:
    /// `.cannotComplete` then means the press started a modal alert, which holds the
    /// reply past the messaging timeout, not that it failed (observed on Terminal's and Safari's
    /// modal alerts).
    /// Anything else but success is a failure.
    static func outcome(_ error: AXError) -> AXPressOutcome {
        switch error {
        case .success: .pressed
        case .cannotComplete: .pressedNoReply
        default: .failed
        }
    }
}
