import Dispatch
import Testing
@testable import Tabber

@Suite struct WindowActionPlanStartTests {
    private typealias Plan = WindowActionPlan

    @Test func reopenAlwaysReopens() {
        for trusted in [true, false] {
            #expect(Plan.start(restore: .reopen, trusted: trusted, raiseTarget: true, unminimizeTarget: true) == .reopen)
        }
    }

    @Test func withoutAWindowItJustComesForward() {
        for restore in [RestoreAction.activateOnly, .unhide] {
            #expect(Plan.start(restore: restore, trusted: true, raiseTarget: false, unminimizeTarget: false)
                == .bringForward)
        }
    }

    @Test func aNamedWindowIsRaisedOnlyWithThePermission() {
        #expect(Plan.start(restore: .activateOnly, trusted: true, raiseTarget: true, unminimizeTarget: false)
            == .windowWork(raise: true, unminimize: false))
        #expect(Plan.start(restore: .unhide, trusted: false, raiseTarget: true, unminimizeTarget: false)
            == .bringForward)
    }

    @Test func unminimizingNeedsThePermissionAndTheWindowElseReopens() {
        #expect(Plan.start(restore: .unminimize(7), trusted: true, raiseTarget: false, unminimizeTarget: true)
            == .windowWork(raise: false, unminimize: true))
        #expect(Plan.start(restore: .unminimize(7), trusted: true, raiseTarget: true, unminimizeTarget: true)
            == .windowWork(raise: true, unminimize: true))
        #expect(Plan.start(restore: .unminimize(7), trusted: false, raiseTarget: true, unminimizeTarget: true)
            == .reopen)
        #expect(Plan.start(restore: .unminimize(7), trusted: true, raiseTarget: true, unminimizeTarget: false)
            == .reopen)
    }

    @Test func theWaitIs150Milliseconds() {
        #expect(Plan.wait == .milliseconds(150))
    }
}

@Suite struct WindowActionPlanFinishTests {
    private typealias Plan = WindowActionPlan

    @Test func aFailedUnminimizeReopens() {
        #expect(Plan.finish(restored: false, raising: true) == .reopen)
        #expect(Plan.finish(restored: false, raising: false) == .reopen)
    }

    @Test func otherwiseOnlyARaisedWindowComesForward() {
        #expect(Plan.finish(restored: true, raising: true) == .bringForward(allWindows: false))
        #expect(Plan.finish(restored: true, raising: false) == .bringForward(allWindows: true))
        // Not done in time: activation goes ahead.
        #expect(Plan.finish(restored: nil, raising: true) == .bringForward(allWindows: false))
        #expect(Plan.finish(restored: nil, raising: false) == .bringForward(allWindows: true))
    }

    @Test func aLateFailureReopensOnlyIfNoLaterSwitchCame() {
        #expect(Plan.reopensLate(late: true, restored: false, isCurrent: true))
        #expect(!Plan.reopensLate(late: true, restored: false, isCurrent: false))
        #expect(!Plan.reopensLate(late: true, restored: true, isCurrent: true))
        #expect(!Plan.reopensLate(late: false, restored: false, isCurrent: true))
    }
}

@Suite struct WindowActionProgressTests {
    @Test func aResultInTimeIsntLate() {
        let progress = WindowActionProgress()
        #expect(!progress.finish(restored: true))
        #expect(progress.stopWaiting() == true)
    }

    @Test func aResultAfterTheWaitIsLate() {
        let progress = WindowActionProgress()
        #expect(progress.stopWaiting() == nil)
        #expect(progress.finish(restored: false))
    }

    @Test func eitherOrderAcrossThreadsAgrees() async {
        // Whichever side gets there first, the main thread's answer and the worker's lateness agree.
        for _ in 0..<500 {
            let progress = WindowActionProgress()
            async let late = Task.detached { progress.finish(restored: true) }.value
            let result = progress.stopWaiting()
            #expect(await late == (result == nil))
        }
    }
}

@Suite struct ActivationGenerationsTests {
    @Test func onlyTheLatestIsCurrent() {
        let generations = ActivationGenerations()
        let first = generations.next()
        #expect(generations.isCurrent(first))
        let second = generations.next()
        #expect(!generations.isCurrent(first))
        #expect(generations.isCurrent(second))
    }

    @Test func eachActivationGetsANewNumber() {
        let generations = ActivationGenerations()
        let seen = Set((0..<200).map { _ in generations.next() })
        #expect(seen.count == 200)
    }

    @Test func advancingGenerationInvalidatesPendingLateReopen() {
        let generations = ActivationGenerations()
        let prior = generations.next()
        _ = generations.next()
        #expect(!generations.isCurrent(prior))
        #expect(!WindowActionPlan.reopensLate(late: true, restored: false, isCurrent: generations.isCurrent(prior)))
    }
}
