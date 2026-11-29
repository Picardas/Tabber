import Synchronization
import Testing
@testable import Tabber

// MARK: - Fakes

/// Blocks queued for later and run when the test says, so every order of events can be written out.
nonisolated final class ManualQueue: Sendable {
    private let blocks = Mutex<[@Sendable () -> Void]>([])

    var hop: GuardSupervisor.Hop { { block in self.blocks.withLock { $0.append(block) } } }
    var count: Int { blocks.withLock { $0.count } }

    /// Runs what's queued now, and what that queues, until nothing is left.
    func drain() {
        while let block = blocks.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { block() }
    }
}

/// A TabberGuard that says ready (or not), runs until told it died, and records how it was ended.
nonisolated final class FakeGuardHelper: GuardHelper, Sendable {
    private struct State {
        var running = true
        var sentBytes: [UInt8] = []
        var ends: [Bool] = []
        var readyWaits: [Duration] = []
        /// `end` and `kill` calls, in order: "end(true)", "end(false)", "kill".
        var calls: [String] = []
    }
    private let state = Mutex(State())
    private let saysReady: Bool

    init(saysReady: Bool = true) { self.saysReady = saysReady }

    var isRunning: Bool { state.withLock { $0.running } }
    /// Protocol bytes sent while running, in order.
    var sentBytes: [UInt8] { state.withLock { $0.sentBytes } }
    /// Each `end`'s `sendingQuit`, in order.
    var ends: [Bool] { state.withLock { $0.ends } }
    var readyWaits: [Duration] { state.withLock { $0.readyWaits } }
    var kills: Int { state.withLock { $0.calls.filter { $0 == "kill" }.count } }
    var calls: [String] { state.withLock { $0.calls } }

    func die() { state.withLock { $0.running = false } }

    func waitUntilReady(timeout: Duration) -> Bool {
        state.withLock { $0.readyWaits.append(timeout) }
        return saysReady
    }

    func send(_ byte: UInt8) { state.withLock { $0.sentBytes.append(byte) } }

    func end(sendingQuit: Bool) {
        state.withLock {
            $0.ends.append(sendingQuit)
            $0.calls.append("end(\(sendingQuit))")
        }
    }

    func kill() { state.withLock { $0.calls.append("kill") } }
}

/// Hands out the helpers it's given, in order (nil: a spawn that fails), and keeps each launch's end notice.
nonisolated final class FakeGuardLauncher: GuardLauncher, Sendable {
    private struct State {
        var helpers: [FakeGuardHelper?]
        var onEnds: [@Sendable (Int32) -> Void] = []
        var lockWaits = 0
    }
    private let state: Mutex<State>

    init(_ helpers: [FakeGuardHelper?]) { state = Mutex(State(helpers: helpers)) }

    var launches: Int { state.withLock { $0.onEnds.count } }
    var lockWaits: Int { state.withLock { $0.lockWaits } }

    /// Launch `index`'s process ends with `status`: its notice goes out, as a termination handler's would.
    func end(launch index: Int, status: Int32 = 0) {
        let onEnd = state.withLock { $0.onEnds[index] }
        onEnd(status)
    }

    func waitForEarlierHelper() { state.withLock { $0.lockWaits += 1 } }

    func spawn(onEnd: @escaping @Sendable (Int32) -> Void) -> (any GuardHelper)? {
        state.withLock {
            $0.onEnds.append(onEnd)
            return $0.helpers.isEmpty ? FakeGuardHelper() : $0.helpers.removeFirst()
        }
    }
}

/// A supervisor on manual queues, with what it reported.
@MainActor final class SupervisorRig {
    let launcher: FakeGuardLauncher
    let launchQueue = ManualQueue()
    let main = ManualQueue()
    let supervisor: GuardSupervisor
    var events: [GuardSupervisor.Event] = []
    var losses = 0
    /// Each completion's answer, by the name it was started under.
    var answers: [(String, Bool)] = []

    init(_ helpers: [FakeGuardHelper?] = []) {
        launcher = FakeGuardLauncher(helpers)
        supervisor = GuardSupervisor(launcher: launcher, launchQueue: launchQueue.hop, toMain: main.hop,
                                     readyWait: .milliseconds(1234))
        supervisor.onEvent = { [unowned self] in self.events.append($0) }
        supervisor.onLost = { [unowned self] in self.losses += 1 }
    }

    func start(_ name: String = "start") {
        supervisor.start { [unowned self] in self.answers.append((name, $0)) }
    }

    func restart(_ name: String = "restart") {
        supervisor.restartAfterLoss { [unowned self] in self.answers.append((name, $0)) }
    }

    /// The launch runs, then its answer reaches the main thread.
    func settle() {
        launchQueue.drain()
        main.drain()
    }

    var answerNames: [String] { answers.map(\.0) }
    var answerValues: [Bool] { answers.map(\.1) }
}

// MARK: - Tests

@Suite struct GuardSupervisorStartTests {
    @Test func aReadyHelperIsKeptAndTheCompletionHearsSo() {
        let helper = FakeGuardHelper()
        let rig = SupervisorRig([helper])
        rig.start()
        #expect(rig.answers.isEmpty)
        rig.launchQueue.drain()
        // Only once the launch's answer reaches the main thread.
        #expect(rig.answers.isEmpty)
        rig.main.drain()
        #expect(rig.answerValues == [true])
        #expect(rig.supervisor.isReady)
        #expect(rig.launcher.lockWaits == 1)
        #expect(helper.readyWaits == [.milliseconds(1234)])
        #expect(helper.ends.isEmpty)
    }

    @Test func aHelperNotReadyInTimeIsToldToQuitAndNotKept() {
        let helper = FakeGuardHelper(saysReady: false)
        let rig = SupervisorRig([helper])
        rig.start()
        rig.settle()
        // A late "ready" mustn't then restore behind Tabber's back: it's sent the clean quit,
        // then ended, as one stuck before reading its stdin would never see the quit.
        #expect(helper.ends == [true])
        #expect(helper.calls == ["end(true)", "kill"])
        #expect(rig.answerValues == [false])
        #expect(!rig.supervisor.isReady)
    }

    @Test func aKilledHelpersExitIsntALoss() {
        let helper = FakeGuardHelper(saysReady: false)
        let rig = SupervisorRig([helper])
        rig.start()
        rig.settle()
        rig.launcher.end(launch: 0, status: 9)
        rig.main.drain()
        #expect(helper.kills == 1)
        #expect(rig.losses == 0)
        #expect(rig.supervisor.losses == 0)
        #expect(rig.events.isEmpty)
    }

    @Test func aReadyHelperIsNeverKilled() {
        let first = FakeGuardHelper(), second = FakeGuardHelper(), third = FakeGuardHelper()
        let rig = SupervisorRig([first, second, third])
        rig.start()
        rig.settle()
        rig.supervisor.stop(restored: true)
        rig.start()
        rig.settle()
        rig.supervisor.stop(restored: false)
        rig.start()
        rig.settle()
        third.die()
        rig.launcher.end(launch: 2, status: 6)
        rig.main.drain()
        #expect(rig.losses == 1)
        #expect(first.kills == 0)
        #expect(second.kills == 0)
        #expect(third.kills == 0)
    }

    @Test func aReadyHelperAbandonedByAStopIsEndedNotKilled() {
        // Without the restore it must stay alive to restore on EOF.
        for restored in [true, false] {
            let helper = FakeGuardHelper()
            let rig = SupervisorRig([helper])
            rig.start()
            rig.launchQueue.drain()
            rig.supervisor.stop(restored: restored)
            rig.main.drain()
            #expect(helper.ends == [restored])
            #expect(helper.kills == 0)
        }
    }

    @Test func aSpawnThatFailsAnswersFalse() {
        let rig = SupervisorRig([nil])
        rig.start()
        rig.settle()
        #expect(rig.answerValues == [false])
        #expect(!rig.supervisor.isReady)
    }

    @Test func startingWhileReadyAnswersLaterOnTheMainThreadWithoutALaunch() {
        let rig = SupervisorRig()
        rig.start("first")
        rig.settle()
        rig.start("again")
        #expect(rig.answerNames == ["first"])
        #expect(rig.launchQueue.count == 0)
        rig.main.drain()
        #expect(rig.answerNames == ["first", "again"])
        #expect(rig.answerValues == [true, true])
        #expect(rig.launcher.launches == 1)
    }

    @Test func aLaterStartReplacesTheCompletionAndSharesTheLaunch() {
        let rig = SupervisorRig()
        rig.start("first")
        rig.start("second")
        rig.settle()
        #expect(rig.answerNames == ["second"])
        #expect(rig.launcher.launches == 1)
    }

    @Test func aHelperDyingBetweenReadyAndLaunchedIsEndedAndAnswersFalse() {
        let helper = FakeGuardHelper()
        let rig = SupervisorRig([helper])
        rig.start()
        rig.launchQueue.drain()
        // It said ready, then died before its answer reached the main thread.
        helper.die()
        rig.launcher.end(launch: 0, status: 9)
        rig.main.drain()
        #expect(rig.answerValues == [false])
        #expect(helper.ends == [true])
        #expect(!rig.supervisor.isReady)
        // Its own end notice isn't a loss: it was never the running helper.
        #expect(rig.losses == 0)
        #expect(rig.events.isEmpty)
    }

    @Test func aDeadHelpersNoticeAfterItWasRefusedIsIgnored() {
        let helper = FakeGuardHelper()
        let rig = SupervisorRig([helper])
        rig.start()
        rig.launchQueue.drain()
        helper.die()
        rig.main.drain()
        rig.launcher.end(launch: 0, status: 9)
        rig.main.drain()
        #expect(rig.answerValues == [false])
        #expect(rig.losses == 0)
    }
}

@Suite struct GuardSupervisorStopTests {
    @Test func stoppingEndsTheHelperAndItsEndIsntALoss() {
        let helper = FakeGuardHelper()
        let rig = SupervisorRig([helper])
        rig.start()
        rig.settle()
        rig.supervisor.stop(restored: true)
        #expect(helper.ends == [true])
        #expect(!rig.supervisor.isReady)
        rig.launcher.end(launch: 0)
        rig.main.drain()
        #expect(rig.losses == 0)
        #expect(rig.events.isEmpty)
    }

    @Test func stoppingWithoutTheRestoreLeavesItToTheHelperAndSaysSo() {
        let helper = FakeGuardHelper()
        let rig = SupervisorRig([helper])
        rig.start()
        rig.settle()
        rig.supervisor.stop(restored: false)
        // No quit: the EOF makes it restore.
        #expect(helper.ends == [false])
        #expect(rig.events == [.leavingRestoreToHelper])
    }

    @Test func stoppingWithNoHelperSaysNothing() {
        let rig = SupervisorRig()
        rig.supervisor.stop(restored: false)
        #expect(rig.events.isEmpty)
    }

    @Test func stoppingDuringALaunchEndsThatHelperAndNeverAnswers() {
        let helper = FakeGuardHelper()
        let rig = SupervisorRig([helper])
        rig.start()
        rig.launchQueue.drain()
        rig.supervisor.stop(restored: true)
        rig.main.drain()
        #expect(rig.answers.isEmpty)
        #expect(helper.ends == [true])
        #expect(!rig.supervisor.isReady)
    }

    @Test func stoppingDuringALaunchWithoutTheRestoreClosesThatHelpersPipe() {
        let helper = FakeGuardHelper()
        let rig = SupervisorRig([helper])
        rig.start()
        rig.supervisor.stop(restored: false)
        rig.settle()
        #expect(helper.ends == [false])
        #expect(rig.answers.isEmpty)
    }

    @Test func aStartAfterAStopDuringALaunchTakesThatLaunchsHelper() {
        // The stop never reached the helper under way, so the new start uses it rather than
        // launching a second.
        let first = FakeGuardHelper()
        let rig = SupervisorRig([first])
        rig.start("first")
        rig.supervisor.stop(restored: true)
        rig.start("second")
        rig.settle()
        #expect(first.ends.isEmpty)
        #expect(rig.answerNames == ["second"])
        #expect(rig.answerValues == [true])
        #expect(rig.launcher.launches == 1)
        #expect(rig.supervisor.isReady)
    }

    @Test func aStartAfterAnAbandonedLaunchEndedGetsAHelperOfItsOwn() {
        let first = FakeGuardHelper(), second = FakeGuardHelper()
        let rig = SupervisorRig([first, second])
        rig.start("first")
        rig.supervisor.stop(restored: true)
        rig.settle()
        rig.start("second")
        rig.settle()
        #expect(first.ends == [true])
        #expect(second.ends.isEmpty)
        #expect(rig.answerNames == ["second"])
        #expect(rig.launcher.launches == 2)
        #expect(rig.supervisor.isReady)
    }
}

@Suite struct GuardSupervisorLossTests {
    @Test func theRunningHelperEndingIsALoss() {
        let helper = FakeGuardHelper()
        let rig = SupervisorRig([helper])
        rig.start()
        rig.settle()
        helper.die()
        rig.launcher.end(launch: 0, status: 6)
        // Heard on the main thread.
        #expect(rig.losses == 0)
        rig.main.drain()
        #expect(rig.losses == 1)
        #expect(rig.events == [.endedUnexpectedly(status: 6)])
        #expect(helper.ends == [false])
        #expect(!rig.supervisor.isReady)
    }

    @Test func theThirdUnexpectedExitIsntRestarted() {
        let rig = SupervisorRig()
        rig.start()
        rig.settle()
        for launch in 0..<(GuardSupervisor.lossLimit - 1) {
            rig.launcher.end(launch: launch)
            rig.main.drain()
            rig.restart()
            rig.settle()
        }
        #expect(GuardSupervisor.lossLimit == 3)
        #expect(rig.losses == 2)
        #expect(!rig.supervisor.lossesUsedUp)
        #expect(rig.answerValues == [true, true, true])
        rig.launcher.end(launch: 2)
        rig.main.drain()
        #expect(rig.supervisor.losses == 3)
        #expect(rig.supervisor.lossesUsedUp)
        rig.answers = []
        rig.restart("one too many")
        // With no launch, and later on the main thread, as any answer: the owner then gives ⌘⇥
        // back (`GuardLossPolicy`).
        #expect(rig.launchQueue.count == 0)
        #expect(rig.answers.isEmpty)
        rig.main.drain()
        #expect(rig.answerNames == ["one too many"])
        #expect(rig.answerValues == [false])
        #expect(rig.launcher.launches == 3)
        #expect(rig.events.last == .restartsUsedUp)
    }

    @Test func aRestartWhoseHelperIsntReadyIsntALoss() {
        // It couldn't start: that's `UnprotectedRetry`'s to bound, not the losses'.
        let rig = SupervisorRig([FakeGuardHelper(), FakeGuardHelper(saysReady: false),
                                 FakeGuardHelper(saysReady: false), FakeGuardHelper(saysReady: false)])
        rig.start()
        rig.settle()
        rig.launcher.end(launch: 0)
        rig.main.drain()
        for _ in 0..<3 {
            rig.restart()
            rig.settle()
        }
        #expect(rig.answerValues == [true, false, false, false])
        #expect(rig.supervisor.losses == 1)
        #expect(!rig.supervisor.lossesUsedUp)
        #expect(rig.launcher.launches == 4)
        #expect(!rig.events.contains(.restartsUsedUp))
    }

    @Test func startingOnceTheLossesAreUsedUpLaunchesNothingAndAnswersFalseLater() {
        let rig = SupervisorRig()
        rig.start()
        rig.settle()
        for launch in 0..<GuardSupervisor.lossLimit {
            rig.launcher.end(launch: launch)
            rig.main.drain()
            if launch < GuardSupervisor.lossLimit - 1 {
                rig.restart()
                rig.settle()
            }
        }
        rig.answers = []
        rig.start("unprotected retry")
        #expect(rig.launchQueue.count == 0)
        #expect(rig.answers.isEmpty)
        rig.settle()
        #expect(rig.answerNames == ["unprotected retry"])
        #expect(rig.answerValues == [false])
        #expect(rig.launcher.launches == 3)
        #expect(!rig.supervisor.isReady)
    }

    @Test func resettingTheLossesLetsAStartLaunchAgain() {
        let rig = SupervisorRig()
        rig.start()
        rig.settle()
        for launch in 0..<GuardSupervisor.lossLimit {
            rig.launcher.end(launch: launch)
            rig.main.drain()
            if launch < GuardSupervisor.lossLimit - 1 {
                rig.restart()
                rig.settle()
            }
        }
        #expect(rig.supervisor.lossesUsedUp)
        rig.supervisor.resetLosses()
        #expect(rig.supervisor.losses == 0)
        rig.answers = []
        rig.start("try again")
        rig.settle()
        #expect(rig.answerValues == [true])
        #expect(rig.launcher.launches == 4)
        #expect(rig.supervisor.isReady)
    }

    @Test func aHelperRecoveringFromTwoLossesKeepsRunning() {
        let rig = SupervisorRig()
        rig.start()
        rig.settle()
        for launch in 0..<2 {
            rig.launcher.end(launch: launch)
            rig.main.drain()
            rig.restart()
            rig.settle()
        }
        #expect(rig.answerValues == [true, true, true])
        #expect(rig.supervisor.isReady)
        #expect(!rig.supervisor.lossesUsedUp)
    }

    @Test func helpersEndedByAStopDontCountTowardTheLimit() {
        let rig = SupervisorRig()
        for launch in 0..<GuardSupervisor.lossLimit {
            rig.start()
            rig.settle()
            rig.supervisor.stop(restored: true)
            rig.launcher.end(launch: launch)
            rig.main.drain()
        }
        #expect(rig.supervisor.losses == 0)
        #expect(!rig.supervisor.lossesUsedUp)
        #expect(rig.losses == 0)
    }

    @Test func aStopBeforeTheUsedUpAnswerSilencesIt() {
        let rig = SupervisorRig()
        rig.start()
        rig.settle()
        for launch in 0..<2 {
            rig.launcher.end(launch: launch)
            rig.main.drain()
            rig.restart()
            rig.settle()
        }
        rig.launcher.end(launch: 2)
        rig.main.drain()
        rig.answers = []
        rig.restart()
        rig.supervisor.stop(restored: true)
        rig.main.drain()
        #expect(rig.answers.isEmpty)
        #expect(rig.events.last == .restartsUsedUp)
    }

    @Test func aStaleLaunchsNoticeIsIgnoredEvenWithTheSamePid() {
        // Launch 0 is abandoned by a stop and ended; launch 1 then runs. Pids are reused, so the
        // notice of launch 0's exit could carry launch 1's pid: notices are matched by launch.
        let old = FakeGuardHelper(), current = FakeGuardHelper()
        let rig = SupervisorRig([old, current])
        rig.start()
        rig.supervisor.stop(restored: true)
        rig.settle()
        #expect(old.ends == [true])
        rig.start("current")
        rig.settle()
        #expect(rig.supervisor.isReady)
        old.die()
        rig.launcher.end(launch: 0, status: 0)
        rig.main.drain()
        #expect(rig.supervisor.isReady)
        #expect(rig.losses == 0)
        #expect(current.ends.isEmpty)
        // The current one's own end still counts.
        rig.launcher.end(launch: 1, status: 15)
        rig.main.drain()
        #expect(rig.losses == 1)
        #expect(rig.events == [.endedUnexpectedly(status: 15)])
    }

    @Test func anEarlierHelpersLateNoticeDoesntDisarmItsSuccessor() {
        let first = FakeGuardHelper(), second = FakeGuardHelper()
        let rig = SupervisorRig([first, second])
        rig.start()
        rig.settle()
        // Stopped, then started again before the first's exit was heard.
        rig.supervisor.stop(restored: true)
        rig.start()
        rig.settle()
        rig.launcher.end(launch: 0)
        rig.main.drain()
        #expect(rig.supervisor.isReady)
        #expect(rig.losses == 0)
    }

    @Test func aHelperEndingAfterAStopIsntALoss() {
        let rig = SupervisorRig()
        rig.start()
        rig.settle()
        rig.supervisor.stop(restored: true)
        rig.launcher.end(launch: 0, status: 0)
        rig.main.drain()
        #expect(rig.losses == 0)
        #expect(rig.events.isEmpty)
    }
}

@Suite struct GuardSupervisorWindowCycleTests {
    @Test func armingAndDisarmingSendsBytesOnlyOnTransitions() {
        let helper = FakeGuardHelper()
        let rig = SupervisorRig([helper])
        rig.start()
        rig.settle()

        rig.supervisor.setWindowCycleArmed(false)
        rig.supervisor.setWindowCycleArmed(true)
        rig.supervisor.setWindowCycleArmed(true)
        rig.supervisor.setWindowCycleArmed(false)
        rig.supervisor.setWindowCycleArmed(false)
        #expect(helper.sentBytes == [
            ShortcutGuardProtocol.armWindowCycle,
            ShortcutGuardProtocol.disarmWindowCycle,
        ])
    }

    @Test func armedBeforeLaunchCompletesArmsHelperOnLaunchAndAcrossRestarts() {
        let first = FakeGuardHelper(), second = FakeGuardHelper()
        let rig = SupervisorRig([first, second])
        rig.start()
        rig.supervisor.setWindowCycleArmed(true)
        rig.settle()
        #expect(first.sentBytes == [ShortcutGuardProtocol.armWindowCycle])

        rig.launcher.end(launch: 0, status: 6)
        rig.main.drain()
        rig.restart()
        rig.settle()
        #expect(second.sentBytes == [ShortcutGuardProtocol.armWindowCycle])
    }

    @Test func disarmingBeforeLaunchCompletesSendsNothingOnLaunch() {
        let helper = FakeGuardHelper()
        let rig = SupervisorRig([helper])
        rig.start()
        rig.supervisor.setWindowCycleArmed(true)
        rig.supervisor.setWindowCycleArmed(false)
        rig.settle()
        #expect(helper.sentBytes.isEmpty)
    }

    @Test func stoppingWithoutRestoreWhileLaunchingArmsAbandonedHelperBeforeClosing() {
        let helper = FakeGuardHelper()
        let rig = SupervisorRig([helper])
        rig.start()
        rig.supervisor.setWindowCycleArmed(true)
        rig.supervisor.stop(restored: false)
        rig.settle()
        #expect(helper.sentBytes == [ShortcutGuardProtocol.armWindowCycle])
        #expect(helper.ends == [false])
    }
}
