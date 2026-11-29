import Foundation

/// A started TabberGuard as `GuardSupervisor` holds it: the process and Tabber's end of its stdin.
/// Used from one thread at a time: the launch queue until it's handed over, then the main thread.
nonisolated protocol GuardHelper: AnyObject, Sendable {
    /// Whether its process is still running.
    var isRunning: Bool { get }
    /// Off the main thread, once, right after it's spawned: whether it said it's ready within
    /// `timeout`. Its stdout is closed either way.
    func waitUntilReady(timeout: Duration) -> Bool
    /// Sends a single protocol byte while the pipe is open.
    func send(_ byte: UInt8)
    /// Ends Tabber's side: with `sendingQuit` it's told it's a clean quit first (it exits without
    /// restoring); then the pipe closes, and an EOF without the quit makes it restore.
    func end(sendingQuit: Bool)
    /// Ends its process at once if it's still running. Only for a helper that never said ready:
    /// it guards nothing, so there's nothing to restore, and one stuck before reading its stdin
    /// (waiting for the lock, say) would never see the quit or the EOF.
    func kill()
}

/// Starts TabberGuard processes for `GuardSupervisor`. Called on the supervisor's launch queue.
nonisolated protocol GuardLauncher: Sendable {
    /// An earlier helper (Tabber crashed and was reopened at once) may still be restoring ⌘⇥;
    /// taking ⌘⇥ before it finishes would leave both switchers on. Returns once it's gone, or
    /// after a bounded wait.
    func waitForEarlierHelper()
    /// Spawns a helper; nil if it didn't start. `onEnd` is called, on any thread, with its exit
    /// status when it ends.
    func spawn(onEnd: @escaping @Sendable (Int32) -> Void) -> (any GuardHelper)?
}

/// The state machine behind `ShortcutGuard`: starts TabberGuard, which gives ⌘⇥ back to macOS
/// if Tabber dies without quitting, restarts it after a loss, and ends it. Its third unexpected
/// exit in a run isn't restarted: from then on nothing launches until `resetLosses()` (Try Again).
///
/// Plain Foundation, with the process launch, the launch queue and the hop to the main thread
/// injected, so the unit tests can drive every order of events. Starting can take seconds
/// (waiting for an earlier helper, a cold launch at login), so it runs on `launchQueue` and the
/// main thread never waits for it.
final class GuardSupervisor {
    /// Runs a block later: on the launch queue, or on the main thread.
    typealias Hop = @Sendable (@escaping @Sendable () -> Void) -> Void

    /// What the owner logs.
    enum Event: Equatable, Sendable {
        /// The losses are used up (`lossLimit`): ⌘⇥ stays with macOS until Try Again.
        case restartsUsedUp
        /// Stopped without Tabber's own restore having worked: the helper's EOF restores.
        case leavingRestoreToHelper
        /// The running helper ended while it was still wanted.
        case endedUnexpectedly(status: Int32)
    }

    /// Unexpected exits of a ready helper per run. The one that reaches it isn't restarted, and no
    /// helper is launched again (so ⌘⇥ stays with macOS) until `resetLosses()`.
    static let lossLimit = 3
    /// How long the helper has to say it's ready: a cold launch at login can be slow.
    nonisolated static let defaultReadyWait: Duration = .seconds(2)

    private let launcher: any GuardLauncher
    private let launchQueue: Hop
    private let toMain: Hop
    private let readyWait: Duration

    /// The running helper, once it said it's ready.
    private var helper: (any GuardHelper)?
    /// The launch `helper` came from. An end notice names its launch rather than its pid: pids
    /// are reused, so an abandoned helper's late notice could otherwise match its successor.
    private var helperLaunch = 0
    /// Bumped by each launch.
    private var launches = 0
    /// Set by `stop`: the helper ending now is expected, not a loss.
    private var quitting = false
    /// Unexpected exits of a ready helper so far this run. Helpers that never said ready, or that
    /// ended after `stop`, don't count.
    private(set) var losses = 0
    /// A start is under way on `launchQueue`.
    private var launching = false
    /// Who hears how the start under way ends. A later `start` replaces it, and
    /// `stop` clears it, so a superseded caller is never called.
    private var waiting: (@MainActor (Bool) -> Void)?
    /// Set by `stop` during a start: whether that helper is then told it's a clean quit.
    private var abandoned: Bool?
    /// Whether symbolic hot key 27 is currently suspended and must be restored on crash.
    private var windowCycleArmed = false
    /// Called on the main thread when the running helper ends unexpectedly.
    var onLost: (() -> Void)?
    /// What to log, called on the main thread.
    var onEvent: ((Event) -> Void)?

    init(launcher: any GuardLauncher, launchQueue: @escaping Hop, toMain: @escaping Hop,
         readyWait: Duration = GuardSupervisor.defaultReadyWait) {
        self.launcher = launcher
        self.launchQueue = launchQueue
        self.toMain = toMain
        self.readyWait = readyWait
    }

    /// A helper is running and said it's ready.
    var isReady: Bool { helper != nil }

    /// `lossLimit` helpers ended unexpectedly this run: nothing is launched until `resetLosses()`.
    var lossesUsedUp: Bool { losses >= Self.lossLimit }

    /// The user chose to try again (Settings' Try Again, or Resume): the losses start over.
    func resetLosses() {
        losses = 0
    }

    /// Starts the helper if it isn't running, and calls `completion` on the main
    /// thread, once, with whether it's running and ready; never if a later `start`
    /// or a `stop` comes first. Once the losses are used up it launches nothing and answers false.
    func start(completion: @escaping @MainActor (Bool) -> Void) {
        guard !lossesUsedUp else { return refuse(completion) }
        quitting = false
        abandoned = nil
        waiting = completion
        if isReady {
            // Later, as when starting, so callers see one order whatever the state.
            toMain { [weak self] in
                MainActor.assumeIsolated { if let self { self.deliver(self.isReady) } }
            }
            return
        }
        guard !launching else { return }
        launching = true
        launches += 1
        let launch = launches
        let toMain = toMain
        let ended: @Sendable (Int32) -> Void = { [weak self] status in
            toMain { MainActor.assumeIsolated { self?.helperEnded(launch: launch, status: status) } }
        }
        let launcher = launcher
        let readyWait = readyWait
        launchQueue { [weak self] in
            let helper = Self.launch(launcher, readyWait: readyWait, onEnd: ended)
            toMain { MainActor.assumeIsolated { self?.launched(helper, launch: launch) } }
        }
    }

    /// Restarts after `onLost`, unless that loss used the losses up (`lossLimit`): then `completion`
    /// gets false without a launch. Either way it's called later on the main thread, never
    /// before this returns, so callers see one order (as `start` does); and never if a later
    /// `start` or a `stop` comes first.
    func restartAfterLoss(completion: @escaping @MainActor (Bool) -> Void) {
        start(completion: completion)
    }

    /// The losses are used up: `completion` gets false later on the main thread, with no launch.
    private func refuse(_ completion: @escaping @MainActor (Bool) -> Void) {
        onEvent?(.restartsUsedUp)
        // Like a start, it replaces any earlier completion; it launches nothing, so it leaves
        // the rest (a stopped launch still under way, say) as it is.
        waiting = completion
        toMain { [weak self] in MainActor.assumeIsolated { self?.deliver(false) } }
    }

    private func launched(_ launched: (any GuardHelper)?, launch: Int) {
        launching = false
        if let restored = abandoned {
            // Stopped while starting: this helper goes too, as `stop` would have ended it.
            abandoned = nil
            if !restored, windowCycleArmed {
                launched?.send(ShortcutGuardProtocol.armWindowCycle)
            }
            launched?.end(sendingQuit: restored)
            // A start after that stop wants a helper of its own.
            if let completion = waiting { start(completion: completion) }
            return
        }
        // It may have died between saying ready and now; its notice was ignored.
        guard let launched, launched.isRunning else {
            launched?.end(sendingQuit: true)
            deliver(false)
            return
        }
        helper = launched
        helperLaunch = launch
        if windowCycleArmed {
            launched.send(ShortcutGuardProtocol.armWindowCycle)
        }
        deliver(true)
    }

    /// Arms or disarms crash recovery for symbolic hot key 27 on the running helper,
    /// and keeps the state so restarted helpers are armed automatically.
    func setWindowCycleArmed(_ armed: Bool) {
        guard windowCycleArmed != armed else { return }
        windowCycleArmed = armed
        helper?.send(armed ? ShortcutGuardProtocol.armWindowCycle : ShortcutGuardProtocol.disarmWindowCycle)
    }

    private func deliver(_ ready: Bool) {
        let completion = waiting
        waiting = nil
        completion?(ready)
    }

    /// Off the main thread: waits for an earlier helper, launches this one and waits
    /// for it to say ready. Returns it only if it did.
    private nonisolated static func launch(_ launcher: any GuardLauncher, readyWait: Duration,
                                           onEnd: @escaping @Sendable (Int32) -> Void) -> (any GuardHelper)? {
        launcher.waitForEarlierHelper()
        guard let helper = launcher.spawn(onEnd: onEnd) else { return nil }
        guard helper.waitUntilReady(timeout: readyWait) else {
            // Tabber may own ⌘⇥ (a restart after a loss): a helper that turns ready late
            // mustn't then restore behind its back. Tabber's own marker still covers a crash.
            // The quit goes first, in case the kill doesn't land; then it's ended, so one stuck
            // before reading its stdin doesn't linger.
            helper.end(sendingQuit: true)
            helper.kill()
            return nil
        }
        return helper
    }

    /// Ends the helper. With `restored` (Tabber gave ⌘⇥ back, or never took it) it's
    /// told to exit without restoring; otherwise the pipe just closes, and the EOF
    /// makes it restore, as if Tabber had died.
    func stop(restored: Bool) {
        if !restored, helper != nil { onEvent?(.leavingRestoreToHelper) }
        quitting = true
        waiting = nil
        if launching { abandoned = restored }
        guard let helper else { return }
        helper.end(sendingQuit: restored)
        self.helper = nil
    }

    private func helperEnded(launch: Int, status: Int32) {
        // Only the current helper counts: an older one's late notice mustn't disarm its successor,
        // even one that got its pid.
        guard let helper, helperLaunch == launch else { return }
        self.helper = nil
        helper.end(sendingQuit: false)
        guard !quitting else { return }
        losses += 1
        onEvent?(.endedUnexpectedly(status: status))
        onLost?()
    }
}
