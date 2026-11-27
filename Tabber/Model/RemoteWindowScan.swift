import CoreGraphics
import Foundation

/// Background scanner for windows not listed by `AXWindows` (other desktops, full screen) via
/// remote tokens (`AXRemoteToken`), with injected probes for testing.
///
/// Sweeps only for shown non-current windows lacking a kept element (`unexplained`), stepping in
/// interleaved `passSize` batches up to `passesPerTrigger` per read-ahead until all targets are found,
/// `endGap` past the highest answering ID, or `ceiling`. Discovered elements move to `KeptElements`
/// for bounded `quickSlice` re-reads at `⌘⇥`.
nonisolated enum RemoteWindowScan {
    /// Calls in one pass.
    static let passSize = 128
    /// Passes one read-ahead may make for an app, each queued behind the other apps' work.
    static let passesPerTrigger = 8
    /// No element ID at or past this is ever asked for.
    static let ceiling: UInt64 = 65_536
    /// IDs past the highest that answered without an answer: the end of the app's range.
    static let endGap: UInt64 = 1024
    /// A new sweep for windows made since the last starts this far below the highest ID that answered.
    static let backtrack: UInt64 = 128
    /// Each call's messaging timeout while sweeping; one that runs out (or any `.cannotComplete`)
    /// ends the sweep, and the app is skipped as a hung one is.
    static let callTimeout: Duration = .milliseconds(20)
    /// One pass's wall time at most, checked before every call.
    static let passBudget: Duration = .milliseconds(100)
    /// A pass reads the kill switch before its first call and every this many after.
    static let killSwitchInterval = 16
    /// At ⌘⇥: the slice of the read's deadline the kept elements' re-reads get
    /// (`KeptElements.quickLimit` of them per app at most).
    static let quickSlice: Duration = .milliseconds(20)

    /// What one element ID turned out to be.
    enum Answer: Sendable, Equatable {
        /// An element with the window role, of the pid asked about, and the window ID
        /// `_AXUIElementGetWindow` gave for it (nil when that failed).
        case window(CGWindowID?)
        /// An element, but not a window.
        case other
        /// No such element (not yet made, or gone).
        case none
        /// The app didn't answer in time (`.cannotComplete`).
        case stalled
    }

    /// What's known about one launch of an app.
    struct State: Sendable, Equatable {
        var launchDate: Date?
        /// The next element ID a sweep asks about.
        var next: UInt64 = 0
        /// The highest element ID that answered at all; nil before any did.
        var highestAnswered: UInt64?
        /// The windows the sweep under way, or the last finished one, is for.
        var target: Set<CGWindowID> = []
        /// Whether the sweep for `target` has finished.
        var swept = false
        /// Window elements this launch's sweeps have found, any of them.
        var windowsFound = 0

        init(launchDate: Date? = nil) {
            self.launchDate = launchDate
        }

        /// Whether a sweep has nothing more to look at.
        var isAtEnd: Bool {
            next >= RemoteWindowScan.ceiling || next >= (highestAnswered.map { $0 + 1 } ?? 0) + RemoteWindowScan.endGap
        }

        /// A pass's progress, merged (what it found goes to `KeptElements`).
        mutating func apply(_ pass: PassResult) {
            next = max(next, pass.next)
            if let highest = pass.highestAnswered { highestAnswered = max(highestAnswered ?? 0, highest) }
            windowsFound += pass.windowsFound
            if pass.end == .swept { swept = true }
        }
    }

    /// How a pass ended.
    enum PassEnd: Sendable, Equatable {
        /// `passSize` calls made; the sweep goes on.
        case more
        /// The sweep has finished: every window it's for found, or the end of the range.
        case swept
        /// The app didn't answer: the sweep stops, and the app is skipped.
        case stalled
        /// ⌘⇥ came, the pass ran out of time, or the remote windows were turned off.
        case stopped
    }

    struct PassResult: Sendable, Equatable {
        var end: PassEnd
        /// Calls made.
        var probed = 0
        /// Elements found to be windows, by element ID.
        var found: [UInt64: CGWindowID] = [:]
        /// Window elements found, a reported window ID or not.
        var windowsFound = 0
        var next: UInt64 = 0
        var highestAnswered: UInt64?
    }

    /// Checks `unexplained` (an app's windows in a shown list of a space that isn't current,
    /// which AXWindows lacks) against the windows with a `kept` element, and says whether a sweep is
    /// needed: when some have none, unless a finished sweep was already for them all. A window
    /// AXWindows listed has a kept element from then on, so it's never swept for (1.1's
    /// `noteListed` is gone with the learned IDs).
    static func plan(_ state: inout State, unexplained: Set<CGWindowID>, kept: Set<CGWindowID>) -> Bool {
        let missing = unexplained.subtracting(kept)
        guard !missing.isEmpty else { return false }
        if state.swept {
            // A finished sweep for these already: only windows it wasn't for start another.
            guard !missing.isSubset(of: state.target) else { return false }
            state.swept = false
            let resume = state.highestAnswered.map { $0 + 1 } ?? 0
            state.next = resume > backtrack ? resume - backtrack : 0
        }
        state.target.formUnion(missing)
        return true
    }

    /// One pass of a sweep from `state`, asking `probe` about each element ID in turn. `known` are
    /// the windows with a kept element: the sweep ends once its `target` are all known.
    /// `shouldGoOn` is checked before every call (⌘⇥'s abandon flag, the pass's budget, the
    /// kill switch).
    static func pass(from state: State, known: Set<CGWindowID> = [], probe: (UInt64) -> Answer,
                     shouldGoOn: () -> Bool) -> PassResult {
        var result = PassResult(end: .more, next: state.next, highestAnswered: state.highestAnswered)
        var current = state
        var known = known
        func finished() -> Bool { current.isAtEnd || current.target.isSubset(of: known) }
        while result.probed < passSize {
            if finished() {
                result.end = .swept
                return result
            }
            guard shouldGoOn() else {
                result.end = .stopped
                return result
            }
            let id = current.next
            let answer = probe(id)
            result.probed += 1
            switch answer {
            case .stalled:
                // Asked again by the next sweep, if any.
                result.end = .stalled
                return result
            case .none: break
            case .other:
                current.highestAnswered = max(current.highestAnswered ?? 0, id)
            case let .window(window):
                current.highestAnswered = max(current.highestAnswered ?? 0, id)
                result.windowsFound += 1
                if let window, window != 0 {
                    result.found[id] = window
                    known.insert(window)
                }
            }
            current.next = id + 1
            result.next = current.next
            result.highestAnswered = current.highestAnswered
        }
        if finished() { result.end = .swept }
        return result
    }
}

/// What the sweeps learned, per pid and launch (`RemoteWindowScan.State`). It holds no titles,
/// but goes with the reads all the same: `reset()` (leaving Windows mode, the permission
/// changing, memory pressure) empties it and starts a new epoch, so a pass begun before can't
/// refill it, and `remove` forgets a pid that quit.
nonisolated struct RemoteScanCache: Sendable {
    private(set) var states: [pid_t: RemoteWindowScan.State] = [:]
    private(set) var epoch = 0

    /// The pid's state, if it's of the launch `launchDate` names.
    func state(_ pid: pid_t, launchDate: Date?) -> RemoteWindowScan.State? {
        guard let state = states[pid], state.launchDate == launchDate else { return nil }
        return state
    }

    /// Runs `body` on the pid's state for that launch, made fresh when there's none or it's
    /// another launch's; nothing (nil) when `epoch` is stale.
    mutating func update<Result>(_ pid: pid_t, launchDate: Date?, epoch: Int,
                                 _ body: (inout RemoteWindowScan.State) -> Result) -> Result? {
        guard epoch == self.epoch else { return nil }
        var state = state(pid, launchDate: launchDate) ?? RemoteWindowScan.State(launchDate: launchDate)
        let result = body(&state)
        states[pid] = state
        return result
    }

    mutating func remove(_ pid: pid_t) {
        states[pid] = nil
    }

    mutating func reset() {
        states = [:]
        epoch += 1
    }
}
