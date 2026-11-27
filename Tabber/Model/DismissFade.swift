/// The switcher panel's fade-out when a session ends. Native, measured at 60 fps over the
/// panel's region (macOS 27.2): on a commit the chosen app's window
/// comes forward first, and the panel stays fully opaque until then (about 50 ms), then fades
/// out over about 190 ms on a curve fitted to its frames (`SwitcherPanel.fadeCurve`), with
/// Reduce Motion on and off alike. Esc hides it in one frame. It appears and steps instantly.
///
/// One fade at a time, each with its own generation: a new ⌘⇥ cuts the fade short, and a
/// fade's completion only acts while its generation is the current one, so a fade that
/// was cut never hides or clears a later session's panel.
nonisolated struct DismissFade: Sendable, Equatable {
    /// How long the panel stays fully opaque after a commit, while the chosen app comes forward.
    static let delay: Duration = .milliseconds(50)
    /// How long the fade itself lasts, after `delay`.
    static let duration: Duration = .milliseconds(190)
    /// Whether Esc (and any other end that isn't a commit) fades too: native's Esc hides at once.
    static let fadesOnCancel = false

    /// How a session ended.
    enum Ending: Sendable, Equatable {
        /// A switch: ⌘ released, or an item clicked.
        case commit
        /// Esc, or the session ending without a switch.
        case cancel
    }

    /// Whether a session ending this way fades the panel out (else it goes at once).
    static func fades(_ ending: Ending, fadesOnCancel: Bool = Self.fadesOnCancel) -> Bool {
        switch ending {
        case .commit: true
        case .cancel: fadesOnCancel
        }
    }

    /// The whole fade, from the commit to the panel gone.
    static var total: Duration { delay + duration }

    /// The panel's opacity `elapsed` after the commit on `curve`: 1 until `delay`, then down
    /// to 0 over `duration`.
    static func alpha(after elapsed: Duration, delay: Duration = Self.delay, duration: Duration = Self.duration,
                      curve: TimingCurve) -> Double {
        guard duration > .zero else { return elapsed < delay ? 1 : 0 }
        guard elapsed > delay else { return 1 }
        return 1 - curve.value(at: min(1, (elapsed - delay) / duration))
    }

    /// Bumped by each start and each cut: a completion from another generation is stale.
    private(set) var generation = 0
    /// Whether a fade is under way: the panel is still up, but dismissed.
    private(set) var isRunning = false

    /// Starts a fade; its completion passes the generation returned.
    mutating func start() -> Int {
        generation += 1
        isRunning = true
        return generation
    }

    /// Ends the fade early (a new ⌘⇥, or the panel going): whether one was under way,
    /// in which case the caller hides the panel now.
    mutating func cut() -> Bool {
        guard isRunning else { return false }
        isRunning = false
        generation += 1
        return true
    }

    /// The fade of `generation` has run its course: whether it's still the current one,
    /// in which case the caller hides the panel. Once only.
    mutating func finish(_ generation: Int) -> Bool {
        guard isRunning, generation == self.generation else { return false }
        isRunning = false
        return true
    }
}
