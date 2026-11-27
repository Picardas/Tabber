import Foundation

/// The session's timer (`SessionRunner`, `SwitcherController`): one one-shot timer, re-armed after
/// every event. Until the panel shows, and whenever a key is held, it ticks on the
/// same grid the repeating timer kept before: every `pollInterval` from the session's start (the first
/// at once, after the ⌘⇥ read), with `leeway`. Each tick reads ⌘ (a release commits), shows the panel at
/// the first tick on or after the 120 ms hold-back (`SwitcherState.Timing.showDelay`, which never
/// changes) and steps a held key's repeat, exactly as a repeating timer would: when the panel
/// appears and the repeat pace stay consistent.
///
/// Once the panel shows and is key, past `handoffGrace`, with no key held, a ⌘ release is heard
/// from the panel's own modifier changes, and the 10 ms poll gives way to a safety poll `safetyInterval`
/// after the last tick (and the transient watch's own polls). Measured on macOS 27.2.1:
/// `isKeyWindow` is true when `makeKey()` returns, but the window server moves key focus over the next
/// ~15–19 ms; a release after `makeKey()` returned was always heard (113 of 113), up to 17 ms late in
/// that span, and one before it never was. The grace's 10 ms polls catch those.
nonisolated enum SessionTick {
    /// Every 10 ms, as before.
    static let pollInterval: Duration = .milliseconds(10)
    /// 5 ms: a tick can come up to 15 ms after the moment it checks for (the interval plus the leeway),
    /// still under one 60 Hz frame (16.7 ms), so no more than a frame late at 60 Hz.
    static let leeway: Duration = .milliseconds(5)
    /// One display frame at 60 Hz, the bound `pollInterval + leeway` stays under: the poll's and the
    /// modifier events' paths only; a release the panel never hears waits for the safety poll.
    static let frameAt60Hz: Duration = .microseconds(16_667)
    /// After the show, once the panel hears modifier changes: a ⌘ poll this long after the last tick.
    static let safetyInterval: Duration = .milliseconds(50)
    /// The 10 ms poll keeps running this long after the panel became key and showed (key focus moves
    /// over ~15–19 ms after `makeKey()` returns): two polls.
    static let handoffGrace: Duration = .milliseconds(20)
    /// The latest a release the panel never hears commits, once it's heard modifier changes.
    static let missedReleaseBound: Duration = safetyInterval + leeway

    /// What the timer was armed for.
    enum Kind: Sendable, Equatable {
        /// The 10 ms poll.
        case poll
        /// The safety poll, once the panel hears modifier changes.
        case safetyPoll
        /// The transient watch's poll, while the safety poll runs.
        case watch
    }

    /// What sent a `.tick`, for the commit's log line ("Switching apps: ⌘ released (modifiers), …").
    enum Source: String, Sendable, CaseIterable {
        case poll
        case safetyPoll = "safety poll"
        case watch
        /// The shown panel's `flagsChanged`.
        case modifiers
        /// The panel losing key focus mid-session.
        case keyChange = "key change"

        /// The source of a tick the timer sent for `kind`.
        init(_ kind: Kind) {
            self = switch kind {
            case .poll: .poll
            case .safetyPoll: .safetyPoll
            case .watch: .watch
            }
        }
    }

    /// The timer's fires in one session, by what each was armed for, for the info line QM reads.
    struct Count: Sendable, Equatable {
        private(set) var poll = 0
        private(set) var safetyPoll = 0
        private(set) var watch = 0

        var total: Int { poll + safetyPoll + watch }

        mutating func record(_ kind: Kind) {
            switch kind {
            case .poll: poll += 1
            case .safetyPoll: safetyPoll += 1
            case .watch: watch += 1
            }
        }

        /// "Session ticks: N (poll P, safety poll S, watch W)", counts only.
        var line: String { "Session ticks: \(total) (poll \(poll), safety poll \(safetyPoll), watch \(watch))" }
    }
}
