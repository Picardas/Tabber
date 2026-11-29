import CoreGraphics
import Foundation

/// Watching the shown panel's untitled windows for a moment, so a window that's only passing through is replaced
/// by the real one while the panel is still open.
///
/// Measured during full-screen transitions: for about 650–800 ms, entering or
/// leaving, AppKit shows a temporary window with a new number (on screen, the display's frame, an AXWindows
/// element with subrole AXUnknown, no title and no close button), while the app's real window is off screen, in
/// no space's list and not in AXWindows. A ⌘⇥ then lists the temporary window, untitled. When it goes, the real
/// window is back, titled.
///
/// So while the panel shows, the listed windows without a title are checked every `interval` (one window-list
/// call each) for `lifetime` at most; when one is gone from the window list, the session is read again
/// (`SwitcherController.refreshSession`) and its items and labels updated in place (`SwitcherState.Event.refresh`),
/// at most `maximumRefreshes` times. Nothing runs before the panel shows (the hold-back and the ⌘⇥ read are
/// unchanged), and nothing at all in a session whose listed windows all have titles.
nonisolated struct TransientWatch: Sendable, Equatable {
    /// How often the watched windows are checked while the panel shows, in seconds.
    static let interval: TimeInterval = 0.1
    /// How long after the panel shows they're watched at most: a transition is over well within it.
    static let lifetime: TimeInterval = 1.5
    /// Reads of the session at most, each after a watched window went.
    static let maximumRefreshes = 3
    /// After a read that left an app with no item (its real window not yet back), one more read this much later.
    static let recheckDelay: TimeInterval = 0.15

    /// The windows watched: listed, and without a title.
    private(set) var windows: Set<CGWindowID>
    private(set) var started: TimeInterval?
    /// When the watch ends: `started + lifetime`.
    private(set) var endsAt: TimeInterval?
    private(set) var lastPoll: TimeInterval?
    /// When the next poll is due: `lastPoll + interval`. Stored, so the due check and the timer's
    /// deadline (`nextPoll`) are the same value.
    private(set) var nextPollAt: TimeInterval?
    private(set) var refreshes = 0
    /// When a read is due regardless of the windows (`recheckDelay` after an app lost every item).
    private(set) var recheckAt: TimeInterval?

    init(windows: Set<CGWindowID> = []) {
        self.windows = windows
    }

    /// The listed windows (`items`) with no title in `titles`: what's watched in Windows mode. In Apps mode there
    /// are no window items, so nothing.
    static func untitled(_ items: [SwitcherItemID], titles: [CGWindowID: String]) -> Set<CGWindowID> {
        Set(items.compactMap(\.windowID).filter { (titles[$0] ?? "").isEmpty })
    }

    var isWatching: Bool { (!windows.isEmpty || recheckAt != nil) && refreshes < Self.maximumRefreshes }

    /// At a tick: whether to check the watched windows now. Only while the panel is `shown`, every `interval`,
    /// for `lifetime` from the first shown tick.
    mutating func shouldPoll(at now: TimeInterval, shown: Bool) -> Bool {
        guard shown, isWatching else { return false }
        if started == nil {
            started = now
            endsAt = now + Self.lifetime
        }
        guard let endsAt, now <= endsAt else {
            windows = []
            recheckAt = nil
            return false
        }
        if let nextPollAt, now < nextPollAt { return false }
        lastPoll = now
        nextPollAt = now + Self.interval
        return true
    }

    /// When the session's timer should next tick for the watch: at once for the first shown poll, then
    /// `nextPollAt`, or `nil` when nothing is watched, the panel isn't shown or the next poll would fall
    /// after the watch's end. `shouldPoll` polls at exactly this time, so a timer armed for it never
    /// fires twice for one poll. A due `recheckAt` is only seen at a poll, as before, so it isn't one.
    func nextPoll(at now: TimeInterval, shown: Bool) -> TimeInterval? {
        guard shown, isWatching else { return nil }
        guard let endsAt, let nextPollAt else { return now }
        return nextPollAt <= endsAt ? nextPollAt : nil
    }

    /// The watched windows still in the window list (`present`), checked at `now`: whether to read the session
    /// again (one is gone, or a recheck is due).
    mutating func shouldRefresh(present: Set<CGWindowID>, at now: TimeInterval) -> Bool {
        let gone = !windows.isSubset(of: present)
        let due = recheckAt.map { now >= $0 } ?? false
        guard gone || due else { return false }
        refreshes += 1
        recheckAt = nil
        return true
    }

    /// After a read: what to watch now (its untitled windows), and a recheck when an app lost every item
    /// (`appsWithoutItems`), its real window not back yet.
    mutating func refreshed(items: [SwitcherItemID], titles: [CGWindowID: String], appsWithoutItems: Bool,
                            at now: TimeInterval) {
        windows = Self.untitled(items, titles: titles)
        recheckAt = appsWithoutItems ? now + Self.recheckDelay : nil
    }
}
