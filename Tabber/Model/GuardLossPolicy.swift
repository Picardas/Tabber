import Foundation

/// What Tabber does about TabberGuard ending while it runs, and about ⌘⇥ until a new one is
/// ready (`SwitcherController`). Pure, so every case is unit-tested.
///
/// A lost helper may already have turned the system switcher back on (as if Tabber had died).
/// It's restarted (`GuardSupervisor.restartAfterLoss`), and ⌘⇥ is taken back only once the new
/// one is ready; meanwhile a ⌘⇥ is left to the system switcher if it's on, so the two never both
/// answer. When the losses are used up (`GuardSupervisor.lossLimit`), ⌘⇥ goes back to the system
/// switcher and stays there until Try Again.
nonisolated enum GuardLossPolicy {
    /// What to do when the running helper ends unexpectedly.
    enum Loss: Equatable, Sendable {
        /// ⌘⇥ isn't Tabber's: nothing depends on the helper.
        case ignore
        /// A session is open: restart once it ends, so the switch under way isn't disturbed.
        case restartAfterSession
        case restartNow
    }

    static func loss(ownsShortcut: Bool, sessionActive: Bool) -> Loss {
        guard ownsShortcut else { return .ignore }
        return sessionActive ? .restartAfterSession : .restartNow
    }

    /// What to do once a restart has answered.
    enum Restarted: Equatable, Sendable {
        /// ⌘⇥ stopped being Tabber's meanwhile.
        case ignore
        /// The helper can't be kept running: give ⌘⇥ back to the system switcher, as a crash
        /// would otherwise leave none.
        case giveBack
        /// The new helper is ready: turn the system switcher off again, which the lost one may
        /// have turned on.
        case reassert
    }

    static func restarted(ownsShortcut: Bool, ready: Bool) -> Restarted {
        guard ownsShortcut else { return .ignore }
        return ready ? .reassert : .giveBack
    }

    /// What the owner does once ⌘⇥ was given back (`SwitcherController.giveBack`).
    enum AfterGiveBack: Equatable, Sendable {
        /// A restart wasn't ready: as after a start without TabberGuard (`UnprotectedRetry`).
        case retry
        /// `GuardSupervisor.lossLimit` unexpected exits this run: ⌘⇥ stays with macOS, and Settings
        /// says so, with Try Again.
        case tellUser
    }

    static func afterGiveBack(lossesUsedUp: Bool) -> AfterGiveBack {
        lossesUsedUp ? .tellUser : .retry
    }

    /// What a ⌘⇥ press does about the system switcher before opening.
    enum Press: Equatable, Sendable {
        /// The helper is ready: turn the system switcher off again if something turned it on,
        /// then open (or, if that fails, give way).
        case reassert
        /// The helper is restarting and the lost one turned the system switcher on: it answers
        /// this ⌘⇥.
        case leaveToSystem
        /// The helper is restarting and the system switcher is off (or unknown): open.
        case open
    }

    static func press(guardReady: Bool, systemSwitcherIsOn: Bool?) -> Press {
        if guardReady { return .reassert }
        return systemSwitcherIsOn == true ? .leaveToSystem : .open
    }

    /// A step after turning the system switcher off again (at a press, or once a restarted helper is
    /// ready).
    enum ReassertStep: Equatable, Sendable {
        /// Let go of Tabber's ⌘⇥ hot key, so the two never both answer.
        case unregister
        /// End TabberGuard (restoring ⌘⇥ if Tabber's marker is still there): nothing is left to guard.
        case stopGuard
        /// `.takenElsewhere`, and Settings opens to say so, with Try Again (`SettingsAutoOpen`).
        case tellUser
    }

    /// What follows a reassert: nothing when it worked; when it failed, ⌘⇥ is someone else's now, so
    /// the hot key goes, the helper stops and the user is told, rather than it failing silently.
    static func reassert(succeeded: Bool) -> [ReassertStep] {
        succeeded ? [] : [.unregister, .stopGuard, .tellUser]
    }
}
