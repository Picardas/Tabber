import Testing
@testable import Tabber

@Suite struct GuardLossPolicyTests {
    @Test func aLossWithoutTheShortcutIsIgnored() {
        #expect(GuardLossPolicy.loss(ownsShortcut: false, sessionActive: false) == .ignore)
        #expect(GuardLossPolicy.loss(ownsShortcut: false, sessionActive: true) == .ignore)
    }

    @Test func aLossRestartsNowOrAfterTheSession() {
        #expect(GuardLossPolicy.loss(ownsShortcut: true, sessionActive: false) == .restartNow)
        #expect(GuardLossPolicy.loss(ownsShortcut: true, sessionActive: true) == .restartAfterSession)
    }

    @Test func aReadyRestartReassertsAndAFailedOneGivesBack() {
        #expect(GuardLossPolicy.restarted(ownsShortcut: true, ready: true) == .reassert)
        #expect(GuardLossPolicy.restarted(ownsShortcut: true, ready: false) == .giveBack)
    }

    @Test func aRestartAnsweringAfterTheShortcutWentIsIgnored() {
        #expect(GuardLossPolicy.restarted(ownsShortcut: false, ready: true) == .ignore)
        #expect(GuardLossPolicy.restarted(ownsShortcut: false, ready: false) == .ignore)
    }

    @Test func withTheHelperReadyAPressReassertsWhateverTheSystemSwitcherSays() {
        for on in [true, false, nil] as [Bool?] {
            #expect(GuardLossPolicy.press(guardReady: true, systemSwitcherIsOn: on) == .reassert)
        }
    }

    @Test func whileTheHelperRestartsAPressIsLeftToAnActiveSystemSwitcher() {
        #expect(GuardLossPolicy.press(guardReady: false, systemSwitcherIsOn: true) == .leaveToSystem)
        // Off, or unreadable: Tabber opens, as only one switcher can answer.
        #expect(GuardLossPolicy.press(guardReady: false, systemSwitcherIsOn: false) == .open)
        #expect(GuardLossPolicy.press(guardReady: false, systemSwitcherIsOn: nil) == .open)
    }

    @Test func aReassertThatWorkedNeedsNothingMore() {
        #expect(GuardLossPolicy.reassert(succeeded: true).isEmpty)
    }

    /// TB5: at a press (`press` → `.reassert`) or after a restart (`restarted` → `.reassert`), the same
    /// steps: the hot key goes, TabberGuard stops, and the user is told.
    @Test func aFailedReassertAtAPressStopsTheGuardAndTellsTheUser() {
        #expect(GuardLossPolicy.press(guardReady: true, systemSwitcherIsOn: true) == .reassert)
        #expect(GuardLossPolicy.reassert(succeeded: false) == [.unregister, .stopGuard, .tellUser])
    }

    @Test func aFailedReassertAfterAGuardRestartDoesTheSame() {
        #expect(GuardLossPolicy.restarted(ownsShortcut: true, ready: true) == .reassert)
        #expect(GuardLossPolicy.reassert(succeeded: false) == [.unregister, .stopGuard, .tellUser])
    }

    @Test func aTakenShortcutOpensSettings() {
        #expect(SettingsAutoOpen.shouldOpen(firstLaunch: false, status: .takenElsewhere, notifiedUntestedMajor: nil))
    }

    @Test func aRestartThatIsntReadyGivesBackAndIsRetried() {
        #expect(GuardLossPolicy.restarted(ownsShortcut: true, ready: false) == .giveBack)
        #expect(GuardLossPolicy.afterGiveBack(lossesUsedUp: false) == .retry)
    }

    @Test func usedUpLossesGiveBackForGood() {
        #expect(GuardLossPolicy.afterGiveBack(lossesUsedUp: true) == .tellUser)
    }

    /// The whole loss, as `SwitcherController` runs it with a helper that keeps dying: two
    /// restarts, then the third loss gives ⌘⇥ back for good.
    @Test func theThirdLossGivesTheShortcutBackForGood() {
        let rig = SupervisorRig()
        var owns = true
        var gaveBack = 0
        var reasserts = 0
        rig.start()
        rig.settle()
        func lose(_ launch: Int) {
            rig.launcher.end(launch: launch)
            rig.main.drain()
            #expect(GuardLossPolicy.loss(ownsShortcut: owns, sessionActive: false) == .restartNow)
            rig.supervisor.restartAfterLoss { ready in
                switch GuardLossPolicy.restarted(ownsShortcut: owns, ready: ready) {
                case .ignore: break
                case .giveBack: gaveBack += 1; owns = false
                case .reassert: reasserts += 1
                }
            }
            rig.settle()
        }
        for launch in 0...2 { lose(launch) }
        #expect(reasserts == 2)
        #expect(gaveBack == 1)
        #expect(!owns)
        #expect(GuardLossPolicy.afterGiveBack(lossesUsedUp: rig.supervisor.lossesUsedUp) == .tellUser)
        // Any later loss is ignored.
        #expect(GuardLossPolicy.loss(ownsShortcut: owns, sessionActive: false) == .ignore)
    }

    /// T1's loop, as `SwitcherController` and `AppDelegate` run it: a helper that says ready and then
    /// keeps dying. The restarts reassert; once the losses are used up ⌘⇥ stays with macOS and the user
    /// is told, rather than the unprotected retry retaking it and giving it back again, forever.
    @Test func aHelperThatKeepsDyingAfterReadyLeavesTheShortcutWithMacOS() {
        let run = LossLoop(SupervisorRig())
        run.run()
        #expect(!run.owns)
        #expect(!run.startNext)
        #expect(run.takeovers == 1)
        #expect(run.toldUser == 1)
        #expect(run.rig.launcher.launches == GuardSupervisor.lossLimit)
    }

    /// A restart that isn't ready is given back and retried as a start; the helper it then gets
    /// still counts toward the limit, so the loop ends the same way.
    @Test func aRestartThatIsntReadyIsRetriedAndTheLimitStillHolds() {
        let run = LossLoop(SupervisorRig([FakeGuardHelper(), FakeGuardHelper(saysReady: false)]))
        run.run()
        #expect(!run.owns)
        #expect(!run.startNext)
        #expect(run.retries == 1)
        #expect(run.takeovers == 2)
        #expect(run.toldUser == 1)
        #expect(run.rig.supervisor.losses == GuardSupervisor.lossLimit)
        // The first, the restart that wasn't ready, the retry's, and the second loss's restart.
        #expect(run.rig.launcher.launches == 4)
    }
}

/// The owner's side of a guard loss, as `SwitcherController` (`restartGuard`, `giveBack`) and
/// `AppDelegate` (`started`, `gaveBack`) run it, over a supervisor whose helpers keep dying once ready.
@MainActor private final class LossLoop {
    let rig: SupervisorRig
    var retry = UnprotectedRetry()
    var owns = false
    var takeovers = 0
    var retries = 0
    var toldUser = 0
    var startNext = true

    init(_ rig: SupervisorRig) { self.rig = rig }

    /// Far more rounds than the limit: each takes ⌘⇥ if a start is due, then loses the running helper.
    func run() {
        for _ in 0..<20 {
            if startNext {
                startNext = false
                rig.supervisor.start { [unowned self] ready in
                    if ready {
                        owns = true
                        takeovers += 1
                        retry.reset()
                    } else if case .retry = retry.next() {
                        startNext = true
                    }
                }
                rig.settle()
            }
            guard owns else { return }
            rig.launcher.end(launch: rig.launcher.launches - 1)
            rig.main.drain()
            rig.supervisor.restartAfterLoss { [unowned self] ready in
                switch GuardLossPolicy.restarted(ownsShortcut: owns, ready: ready) {
                case .ignore, .reassert: break
                case .giveBack:
                    owns = false
                    switch GuardLossPolicy.afterGiveBack(lossesUsedUp: rig.supervisor.lossesUsedUp) {
                    case .retry:
                        retries += 1
                        if case .retry = retry.next() { startNext = true }
                    case .tellUser:
                        if retry.giveUp() == .tellUser { toldUser += 1 }
                    }
                }
            }
            rig.settle()
        }
    }
}
