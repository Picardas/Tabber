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

    /// The whole loss, as `SwitcherController` runs it with a supervisor whose restarts keep
    /// failing: three restarts, then ⌘⇥ is given back.
    @Test func threeRestartsThenTheShortcutIsGivenBack() {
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
        for launch in 0...3 { lose(launch) }
        #expect(reasserts == 3)
        #expect(gaveBack == 1)
        #expect(!owns)
        // Any later loss is ignored.
        #expect(GuardLossPolicy.loss(ownsShortcut: owns, sessionActive: false) == .ignore)
    }
}
