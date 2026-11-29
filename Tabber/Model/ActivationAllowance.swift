import Foundation

/// Which app activations a session lets through without closing the switcher, after H, Q or W.
/// Another app coming forward mid-session otherwise means focus moved without Tabber (a ⌘ released
/// outside a remote window, say), so the switcher closes. Each allowance names what it lets through, for
/// `duration`:
/// - H on the app in front: one activation of any app (macOS brings the next one forward); H on an
///   app behind: none, as nothing comes forward;
/// - Q: one of the quitting app itself (a save prompt), and one of any app if it was in front;
/// - W: one of the window's app (a save sheet).
/// Pure, so every case is unit-tested; `SwitcherController` applies it.
nonisolated struct ActivationAllowance: Sendable, Equatable {
    /// How long an activation H, Q or W caused is let through.
    static let duration: Duration = .seconds(2)

    /// What one allowance lets through.
    enum Grant: Sendable, Equatable {
        /// That app coming forward.
        case app(pid_t)
        /// Any app coming forward.
        case any
    }

    private struct Entry: Sendable, Equatable {
        let grant: Grant
        let until: ContinuousClock.Instant
    }

    private var entries: [Entry] = []

    /// The grants still open at `now`, oldest first.
    func grants(at now: ContinuousClock.Instant) -> [Grant] {
        entries.filter { now < $0.until }.map(\.grant)
    }

    /// H on `pid`, with `frontmost` in front.
    mutating func hid(_ pid: pid_t, frontmost: pid_t?, at now: ContinuousClock.Instant) {
        if pid == frontmost { add(.any, at: now) }
    }

    /// Q on `pid`, with `frontmost` in front.
    mutating func quit(_ pid: pid_t, frontmost: pid_t?, at now: ContinuousClock.Instant) {
        add(.app(pid), at: now)
        if pid == frontmost { add(.any, at: now) }
    }

    /// W on a window of `pid`.
    mutating func closing(_ pid: pid_t, at now: ContinuousClock.Instant) {
        add(.app(pid), at: now)
    }

    /// `pid` came forward at `now`: whether an allowance covers it (and is used up). One naming that app
    /// is used first, so an "any" stays for the app macOS brings forward next.
    mutating func consume(_ pid: pid_t, at now: ContinuousClock.Instant) -> Bool {
        entries.removeAll { now >= $0.until }
        guard let index = entries.firstIndex(where: { $0.grant == .app(pid) })
                ?? entries.firstIndex(where: { $0.grant == .any })
        else { return false }
        entries.remove(at: index)
        return true
    }

    private mutating func add(_ grant: Grant, at now: ContinuousClock.Instant) {
        entries.append(Entry(grant: grant, until: now + Self.duration))
    }
}
