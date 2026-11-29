import CoreGraphics

/// Q and W in a session, as decisions the controller carries out (`SwitcherController.quit` and `close`):
/// which press to send, which to refuse with a beep and why, and when a closed window's item may leave.
/// Plain values, so the rules are unit-tested; the presses themselves (`QuitRequest`, `WindowDetails.close`)
/// run off the main thread with their own timeouts and come back later, so an app that never answers (a
/// stopped or hung one) holds nothing up: its press stays in flight, a second Q or W on it sends nothing
/// more, and the session goes on.
nonisolated struct SessionActions: Sendable, Equatable {
    /// Why Q or W wasn't sent, as logged once a session (fixed text, so public).
    enum Refusal: String, Sendable, Hashable {
        case quitNotRegular = "Q not sent: not a regular app"
        /// Finder: the Dock and its switcher never quit it (its Dock menu has Relaunch, not Quit).
        case quitNotAllowed = "Q not sent: macOS doesn't quit this app"
        case quitFailed = "Q not sent: the app couldn't be asked to quit"
        case closeNoAccess = "W not sent: no Accessibility access"
        case closeStale = "W not sent: Accessibility looks stale"
        case closeNoWindow = "W not sent: not a listed window"
        case closeNotFound = "W not sent: window not found"
        case closeNoButton = "W not sent: no close button"
        case closeFailed = "W not sent: the window couldn't be read or pressed"
    }

    /// What to do with a Q or a W.
    enum Decision: Sendable, Equatable {
        /// Send the request or press, in the background.
        case press
        /// Beep, for this reason.
        case refuse(Refusal)
        /// A press for it is already under way (Q or W held, repeated, or the app not answering): nothing.
        case alreadyPressing
        /// Q only: the app has quit already, and its item is about to leave (`appTerminated`). Nothing happens,
        /// as with a late `.stale` answer.
        case gone
    }

    /// How a request or press came back, as `QuitRequest` and `WindowDetails.close` report it.
    enum Outcome: Sendable, Equatable {
        /// Q: the quit request was sent; W: the close button was pressed.
        case pressed
        /// W: no element of the app's has the window's ID.
        case notFound
        /// W: the window has no enabled close button.
        case noButton
        /// The request failed, or W had no permission or no answer in time.
        case failed
        /// The app quit, or a newer session took over, before acting.
        case stale
    }

    /// After W's press, what one look at the window list says.
    enum CloseWatch: Sendable, Equatable {
        /// The window server no longer has the window: its item leaves (`SwitcherState.Event.windowClosed`).
        case closed
        /// Still there (it may be asking about saving): look again after `closeCheckInterval`.
        case checkAgain
        /// The session that asked is over: stop looking.
        case stop
    }

    /// How often a closed window's going is looked for.
    static let closeCheckInterval: Duration = .milliseconds(100)

    /// The apps macOS never quits from its switcher or the Dock, by bundle ID, lowercased, as the Dock and
    /// loginwindow pick them out: Finder alone (its Dock menu offers Relaunch, a force quit, instead). An exact
    /// match: Finder's helper apps (`com.apple.finder.Open-AirDrop`...) quit as usual. Finder's own
    /// `QuitMenuItem` isn't read; the Dock doesn't read it either.
    static let unquittableBundleIDs: Set<String> = ["com.apple.finder"]

    /// Whether Q may ask the app with `bundleID` to quit: not one macOS never quits (compared ignoring case,
    /// as Launch Services does). An app with no bundle ID may.
    static func mayQuit(bundleID: String?) -> Bool {
        guard let bundleID else { return true }
        return !unquittableBundleIDs.contains(bundleID.lowercased())
    }

    /// Apps whose quit request is under way.
    private(set) var quitsInFlight: Set<pid_t> = []
    /// Windows whose close press is under way.
    private(set) var closesInFlight: Set<CGWindowID> = []

    init() {}

    /// Q on `pid`'s item: nothing for an app that has quit already; refused for an app that isn't a
    /// switchable one, then for one macOS never quits (`mayQuit`, Finder), before anything is sent; sent
    /// once while a quit for it is under way.
    mutating func quit(_ pid: pid_t, hasQuit: Bool, isSwitchable: Bool, bundleID: String?) -> Decision {
        guard !hasQuit else { return .gone }
        guard isSwitchable else { return .refuse(.quitNotRegular) }
        guard Self.mayQuit(bundleID: bundleID) else { return .refuse(.quitNotAllowed) }
        return quitsInFlight.insert(pid).inserted ? .press : .alreadyPressing
    }

    /// Q's request for `pid` came back: why to beep, or nil.
    mutating func quitFinished(_ pid: pid_t, _ outcome: Outcome) -> Refusal? {
        quitsInFlight.remove(pid)
        switch outcome {
        case .pressed, .stale: return nil
        case .notFound, .noButton, .failed: return .quitFailed
        }
    }

    /// W on `item`: refused without Accessibility, or when it isn't one of the session's listed windows;
    /// pressed once while a press for that window is under way.
    mutating func close(_ item: SwitcherItemID, listed: Bool, trusted: Bool) -> Decision {
        guard trusted else { return .refuse(.closeNoAccess) }
        guard let id = item.windowID, listed else { return .refuse(.closeNoWindow) }
        return closesInFlight.insert(id).inserted ? .press : .alreadyPressing
    }

    /// W's press for window `id` came back: why to beep, if it should, and whether to watch for the
    /// window's going (only once it was pressed: it stays listed until the window server drops it).
    mutating func closeFinished(_ id: CGWindowID, _ outcome: Outcome, stale: Bool) -> (refusal: Refusal?, watch: Bool) {
        closesInFlight.remove(id)
        switch outcome {
        case .pressed: return (nil, true)
        case .stale: return (nil, false)
        case .notFound: return (.closeNotFound, false)
        case .noButton: return (.closeNoButton, false)
        case .failed: return (stale ? .closeStale : .closeFailed, false)
        }
    }

    /// One look for a pressed window's going: only while the session that pressed it lasts, and only
    /// once the window server no longer lists it (a window asking about saving stays).
    static func watch(windowExists: Bool, sameSession: Bool) -> CloseWatch {
        guard sameSession else { return .stop }
        return windowExists ? .checkAgain : .closed
    }
}
