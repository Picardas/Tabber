import Foundation

/// What `SessionRunner` asks of the system and the panel (`SwitcherController` in the app; fakes
/// in the tests).
protocol SessionHost: AnyObject {
    /// Takes the session keys (Esc, Q, H, W, the arrows, ⌥⇥…) from the app in front.
    func registerSessionKeys()
    /// Gives them back.
    func unregisterSessionKeys()
    /// Arms the session's one-shot timer (`SessionTick`) to send `.tick` at `deadline` (seconds of
    /// the runner's clock; already past means at once), replacing any time armed before.
    func scheduleTick(at deadline: TimeInterval, leeway: Duration)
    func stopTick()
    /// After a `.tick`'s effects, at the tick's time: the work that rides on ticks (the transient watch).
    func tickApplied(at time: TimeInterval)
    /// The next moment that work wants a tick, if any (`TransientWatch.nextPoll`); asked only while the
    /// safety poll runs, as the 10 ms poll covers it otherwise.
    func tickDeadline(after time: TimeInterval) -> TimeInterval?
    /// Since when the shown panel has been key and hearing modifier changes (the runner's clock), or
    /// `nil` when it isn't key or the kill switch `switcher.disableModifierCommit` is set.
    var panelKeySince: TimeInterval? { get }
    /// Takes scroll events anywhere for the session (`ScrollTap`), once the panel shows.
    func enableScrollTap()
    func disableScrollTap()
    /// A session began (after its keys and tick): the rest of what lasts as long as it does.
    func sessionBegan()
    /// A session ended (after its keys and tick went): hides the panel and forgets the session.
    func sessionEnded()
    /// The screen is locked or another user is at the console (`SessionLock`), read now.
    var sessionIsBlocked: Bool { get }
    /// About to apply `effects` from `event`, for the log.
    func willApply(_ effects: [SwitcherState.Effect], after event: SwitcherState.Event)
    /// Ending a session because the screen locked under it, for the log.
    func endingForLock()
    /// Applies an effect other than `.begin` and `.end`: show, reload, select, activate, quit,
    /// close, hide.
    func apply(_ effect: SwitcherState.Effect)
}

/// Drives switcher sessions for `SwitcherController` over `SwitcherState`, managing session keys
/// and one-shot `SessionTick` timers in pure Foundation.
///
/// Session keys are taken before the opening read and released on every exit. The tick timer re-arms
/// in `defer` at the end of `send` on a 10 ms grid (dropping to a 50 ms safety poll once the shown
/// panel handles `⌘` release directly and no key is repeating); pre-show `⌘`-up requires two
/// consecutive ticks to guard against transient early flag glitches.
final class SessionRunner {
    /// What the read at ⌘⇥ found to open on.
    struct Opening: Equatable {
        var items: [SwitcherItemID]
        /// The item standing for the app in front, if it's listed first.
        var frontmost: SwitcherItemID?
    }

    private unowned let host: any SessionHost
    private let timing: @MainActor () -> SwitcherState.Timing
    /// The time events are stamped with: seconds of system uptime in the app.
    let now: @MainActor () -> TimeInterval
    /// The session's state machine; a new one for each ⌘⇥.
    private(set) var state: SwitcherState
    /// Whether the session keys are held now.
    private(set) var holdsSessionKeys = false
    /// Whether the tick runs now.
    private(set) var isTicking = false
    /// What the timer is armed for now, for the count of the session's ticks.
    private(set) var armedKind: SessionTick.Kind?
    /// The ⌘ poll's grid: polls fall at `pollFrom + k × pollInterval`, from when `.begin` was applied
    /// (after the ⌘⇥ read), so the first is due at once, as before.
    private var pollFrom: TimeInterval = 0
    /// When the last `.tick` was sent; the next poll is the grid's next point after it.
    private var lastTick: TimeInterval?
    /// When the show was applied: the hand-off grace counts from it or from the panel becoming key,
    /// whichever is later (a cold first show's `becomeKey` came 29 ms before `makeKey()` returned).
    private var shownAt: TimeInterval?
    /// Before the show, ⌘ was read as up once and the next tick must confirm it.
    private var releaseSeen = false
    /// Sends under way (nested ones included).
    private var sendDepth = 0
    /// Whether a `send` is under way: then a key change mustn't send a tick of its own (it would
    /// nest inside the show), as that send's re-arm sees it anyway.
    var isSending: Bool { sendDepth > 0 }
    /// Whether the scroll tap is enabled now: from the panel's first show to the session's end.
    private(set) var holdsScrollTap = false

    init(host: any SessionHost, timing: @escaping @MainActor () -> SwitcherState.Timing,
         now: @escaping @MainActor () -> TimeInterval) {
        self.host = host
        self.timing = timing
        self.now = now
        state = SwitcherState(timing: timing())
    }

    var isActive: Bool { state.isActive }

    /// ⌘⇥ with no session open: takes the session keys, then `read`s (the windows, spaces and
    /// Accessibility, which can take tens of milliseconds) and opens on what it found, the
    /// hold-back counting from `pressedAt`. Returns whether a session is open; if not, the keys
    /// have gone back.
    @discardableResult
    func open(backward: Bool, pressedAt: TimeInterval, read: () -> Opening) -> Bool {
        takeSessionKeys()
        let opening = read()
        state = SwitcherState(timing: timing())
        send(.open(items: opening.items, frontmost: opening.frontmost, backward: backward), at: pressedAt)
        guard state.isActive else {
            // Nothing to switch to: no session, so the keys taken above go back.
            releaseSessionKeys()
            return false
        }
        return true
    }

    /// Feeds `event` (stamped now unless `time` is given) and applies what it calls for. While the
    /// screen is locked nothing acts on another app: the session ends instead.
    func send(_ event: SwitcherState.Event, at time: TimeInterval? = nil) {
        // Every way out of here re-arms the tick, from the final state (nested sends included).
        sendDepth += 1
        defer {
            sendDepth -= 1
            rearm()
        }
        let stamp = time ?? now()
        if case let .tick(commandDown) = event {
            lastTick = stamp
            // Before the show, a single read of ⌘ up isn't taken: nothing happens on this tick (no
            // show, no step), and the next one commits if ⌘ still reads up.
            if !commandDown, case .pending = state.phase, !releaseSeen {
                releaseSeen = true
                return
            }
            releaseSeen = false
        }
        let effects = state.handle(event, at: stamp)
        // Locked after the session began (before the lock notice): end it, acting on nothing.
        if effects.contains(where: \.actsOnApp), host.sessionIsBlocked {
            host.endingForLock()
            for effect in effects where !effect.actsOnApp { apply(effect) }
            if state.isActive { send(.cancel) }
            return
        }
        host.willApply(effects, after: event)
        for effect in effects { apply(effect) }
        if case .tick = event, state.isActive { host.tickApplied(at: stamp) }
    }

    /// The panel lost key focus mid-session: a tick at once, so the re-arm goes back to the 10 ms
    /// poll, unless a send is under way, whose own re-arm sees it.
    func keyLost(commandDown: @autoclosure () -> Bool) {
        guard state.isActive, !isSending else { return }
        send(.tick(commandDown: commandDown()))
    }

    /// Whether the shown panel hears ⌘ released by itself, at `time`: shown, key, and past the hand-off
    /// grace counted from the later of the show and the panel becoming key.
    func hearsModifierChanges(at time: TimeInterval) -> Bool {
        guard state.phase == .shown, let keySince = host.panelKeySince else { return false }
        return time >= max(keySince, shownAt ?? keySince) + SessionTick.handoffGrace.inSeconds
    }

    /// The next ⌘ poll: the grid's first point after the last tick, or its start before any.
    var nextPoll: TimeInterval {
        let interval = SessionTick.pollInterval.inSeconds
        guard let lastTick else { return pollFrom }
        // A hair of tolerance, so a tick that landed on a point counts as that point's.
        let steps = ((lastTick - pollFrom) / interval + 1e-6).rounded(.down) + 1
        return pollFrom + max(steps, 1) * interval
    }

    /// Arms the timer, with `leeway`: the grid's next poll, as the repeating timer ticked before; or,
    /// once the shown panel hears ⌘ released and no key is held (so a repeat's pace is unchanged), the
    /// safety poll after the last tick, or the transient watch's poll if that comes first. Nothing once
    /// the session or its tick has gone.
    private func rearm() {
        guard isTicking, state.isActive else { return }
        let time = now()
        guard hearsModifierChanges(at: time), !state.isRepeating else {
            armedKind = .poll
            host.scheduleTick(at: nextPoll, leeway: SessionTick.leeway)
            return
        }
        let safety = (lastTick ?? time) + SessionTick.safetyInterval.inSeconds
        if let watch = host.tickDeadline(after: time), watch < safety {
            armedKind = .watch
            host.scheduleTick(at: watch, leeway: SessionTick.leeway)
        } else {
            armedKind = .safetyPoll
            host.scheduleTick(at: safety, leeway: SessionTick.leeway)
        }
    }

    private func apply(_ effect: SwitcherState.Effect) {
        switch effect {
        case .begin:
            takeSessionKeys()
            // Armed when this send ends (`rearm`): the first poll is due at once.
            isTicking = true
            pollFrom = now()
            lastTick = nil
            shownAt = nil
            releaseSeen = false
            host.sessionBegan()
        case .end:
            releaseSessionKeys()
            if isTicking {
                isTicking = false
                armedKind = nil
                host.stopTick()
            }
            if holdsScrollTap {
                holdsScrollTap = false
                host.disableScrollTap()
            }
            host.sessionEnded()
        case .show:
            host.apply(effect)
            // After the panel is up and has made itself key: the grace counts from here, as a cold first
            // show's `becomeKey` can come well before `makeKey()` returns.
            shownAt = now()
            // After the panel is up, so it costs the hold-back nothing.
            if !holdsScrollTap {
                holdsScrollTap = true
                host.enableScrollTap()
            }
        default:
            host.apply(effect)
        }
    }

    /// Registering is idempotent in the app (`HotKeys.registerSession`); it's asked again at
    /// `.begin`, as before.
    private func takeSessionKeys() {
        host.registerSessionKeys()
        holdsSessionKeys = true
    }

    private func releaseSessionKeys() {
        host.unregisterSessionKeys()
        holdsSessionKeys = false
    }
}
