import CoreGraphics

/// The decisions behind finding a window's Accessibility element again to act on it (raise,
/// unminimize, W: `WindowDetails.find`), and behind trusting a read's window IDs, apart from the
/// Accessibility calls, which stay in `WindowDetails`. Pure, so the rules are unit-tested.
nonisolated enum WindowLookup {
    /// Whether to look for `window`'s element at all: only by a real window ID, and only with
    /// the ID call (`AXWindowIDGate`); without it no window is raised, unminimized or closed.
    static func shouldLook(for window: CGWindowID, idsAvailable: Bool) -> Bool {
        window != 0 && idsAvailable
    }

    /// Whether an element is a window of app `pid`: its pid (nil if the call failed) is the
    /// app's, and its role is `AXWindow`.
    static func isWindow(owner: pid_t?, role: String?, of pid: pid_t) -> Bool {
        owner == pid && role == windowRole
    }

    static let windowRole = "AXWindow"

    /// Whether an element is an enabled close button of app `pid`: its pid (nil if the call
    /// failed) is the app's, its subrole is `AXCloseButton`, and it is enabled.
    static func isCloseButton(owner: pid_t?, subrole: String?, enabled: Bool?, of pid: pid_t) -> Bool {
        owner == pid && subrole == closeButtonSubrole && enabled == true
    }

    static let closeButtonSubrole = "AXCloseButton"

    /// What `_AXUIElementGetWindow` said for a kept element, as the lookup sees it.
    enum IDAnswer: Equatable, Sendable {
        case id(CGWindowID)
        /// `kAXErrorInvalidUIElement`: the element is gone.
        case invalidElement
        /// Any other error.
        case failed
        /// The app didn't answer in time.
        case stalled
    }

    /// What to do with a kept element read again for an action.
    enum KeptVerdict: Equatable, Sendable {
        /// It's that window of that app: act on it, and keep it (touched).
        case verified
        /// It's gone, or reports another window, or isn't that app's window any more: drop it,
        /// and act on nothing.
        case drop
        /// The app couldn't be read now: act on nothing, and keep it as it was.
        case unreadable
    }

    /// A kept element read again for `window`: verified only if it reports that window and is a
    /// window of the app (`isWindow`, asked only then).
    static func verdict(for answer: IDAnswer, window: CGWindowID, isWindow: () -> Bool) -> KeptVerdict {
        switch answer {
        case let .id(id): id == window && isWindow() ? .verified : .drop
        case .invalidElement: .drop
        case .failed, .stalled: .unreadable
        }
    }

    /// `windows` with the IDs a check accepted (`AXWindowIDCheck.Outcome.ids`, in the same order)
    /// as their `windowID`; any other is cleared, so only accepted IDs pair or are acted on.
    static func trusting(_ ids: [CGWindowID?], in windows: [AccessibilityWindow]) -> [AccessibilityWindow] {
        zip(windows, ids).map { window, id in
            var checked = window
            checked.windowID = id
            return checked
        }
    }

    /// What became of a window whose AXWindows element the check contradicted, for the debug log:
    /// its kept element from before this ⌘⇥ stood in, or was there but not verified, or there was none.
    static func contradictionNote(_ reported: CGWindowID, used: Set<CGWindowID>,
                                  standIns: Set<CGWindowID>) -> String {
        used.contains(reported) ? "used kept element"
            : standIns.contains(reported) ? "kept element not verified"
            : "no kept element from before this ⌘⇥"
    }
}
