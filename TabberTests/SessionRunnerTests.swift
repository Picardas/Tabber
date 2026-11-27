import CoreGraphics
import Foundation
import Testing
@testable import Tabber

/// The system side of a session, recorded: keys, tick and what was applied.
final class FakeSessionHost: SessionHost {
    var calls: [String] = []
    var applied: [SwitcherState.Effect] = []
    var keysHeld = false
    var ticking = false
    var blocked = false
    var registrations = 0
    var unregistrations = 0
    var begun = 0
    var ended = 0
    var lockEnds = 0
    var tapOn = false
    var tapEnables = 0
    /// The time the tick is armed for now, and its leeway; nil once stopped.
    var armed: (at: TimeInterval, leeway: Duration)?
    var schedules: [(at: TimeInterval, leeway: Duration)] = []
    var tickApplications: [TimeInterval] = []
    var onTickApplied: ((TimeInterval) -> Void)?
    /// What `tickDeadline` answers (the transient watch's next poll in the app).
    var watchDeadline: TimeInterval?
    /// What `panelKeySince` answers: since when the shown panel has been key.
    var panelKeySince: TimeInterval?
    /// Runs inside `apply`, as the panel's own callbacks do inside `show()`.
    var onApply: ((SwitcherState.Effect) -> Void)?

    func registerSessionKeys() { keysHeld = true; registrations += 1; calls.append("register") }
    func unregisterSessionKeys() { keysHeld = false; unregistrations += 1; calls.append("unregister") }
    func scheduleTick(at deadline: TimeInterval, leeway: Duration) {
        if !ticking { calls.append("startTick") }
        ticking = true
        armed = (deadline, leeway)
        schedules.append((deadline, leeway))
    }
    func stopTick() { ticking = false; armed = nil; calls.append("stopTick") }
    func tickApplied(at time: TimeInterval) {
        tickApplications.append(time)
        // As the transient watch does: a poll at or after its time is taken.
        if let due = watchDeadline, time >= due { watchDeadline = nil }
        onTickApplied?(time)
    }
    func tickDeadline(after time: TimeInterval) -> TimeInterval? { watchDeadline }
    func enableScrollTap() { tapOn = true; tapEnables += 1; calls.append("tapOn") }
    func disableScrollTap() { tapOn = false; calls.append("tapOff") }
    func sessionBegan() { begun += 1; calls.append("began") }
    func sessionEnded() { ended += 1; calls.append("ended") }
    var sessionIsBlocked: Bool { blocked }
    func willApply(_ effects: [SwitcherState.Effect], after event: SwitcherState.Event) {}
    func endingForLock() { lockEnds += 1 }
    func apply(_ effect: SwitcherState.Effect) {
        applied.append(effect)
        onApply?(effect)
    }
}

/// A runner on a fake host and a clock the test moves.
@MainActor final class RunnerRig {
    let host = FakeSessionHost()
    var clock: TimeInterval = 100
    lazy var runner = SessionRunner(host: host, timing: { .test }, now: { [unowned self] in self.clock })

    func open(_ items: [SwitcherItemID], frontmost: SwitcherItemID? = nil, backward: Bool = false) -> Bool {
        runner.open(backward: backward, pressedAt: clock) {
            // The keys are already held while the read runs.
            #expect(host.keysHeld)
            return SessionRunner.Opening(items: items, frontmost: frontmost)
        }
    }

    func tick(after seconds: TimeInterval, commandDown: Bool = true) {
        clock += seconds
        runner.send(.tick(commandDown: commandDown))
    }

    /// The timer firing: the clock moves to the armed time (plus `late`, never back) and a tick is sent.
    func fire(commandDown: Bool = true, late: TimeInterval = 0, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let armed = host.armed else {
            Issue.record("the tick isn't armed", sourceLocation: sourceLocation)
            return
        }
        clock = max(clock, armed.at + late)
        runner.send(.tick(commandDown: commandDown))
    }

    /// Nothing of a session is left: no keys, no tick, every begin matched by an end.
    func expectIdle(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!runner.isActive, sourceLocation: sourceLocation)
        #expect(!host.keysHeld, sourceLocation: sourceLocation)
        #expect(!runner.holdsSessionKeys, sourceLocation: sourceLocation)
        #expect(!host.ticking, sourceLocation: sourceLocation)
        #expect(host.armed == nil, sourceLocation: sourceLocation)
        #expect(!runner.isTicking, sourceLocation: sourceLocation)
        #expect(!host.tapOn, sourceLocation: sourceLocation)
        #expect(!runner.holdsScrollTap, sourceLocation: sourceLocation)
        #expect(host.begun == host.ended, sourceLocation: sourceLocation)
    }

    var activations: [SwitcherItemID] {
        host.applied.compactMap { if case let .activate(item) = $0 { item } else { nil } }
    }
}

@Suite struct SessionRunnerKeyTests {
    @Test func nothingToSwitchToGivesTheKeysBackAtOnce() {
        let rig = RunnerRig()
        #expect(!rig.open([]))
        #expect(rig.host.calls == ["register", "unregister"])
        rig.expectIdle()
    }

    @Test func aSessionHoldsTheKeysAndTheTickUntilItEnds() {
        let rig = RunnerRig()
        #expect(rig.open([1, 2, 3], frontmost: 1))
        #expect(rig.runner.isActive)
        #expect(rig.host.keysHeld && rig.host.ticking)
        // The tick is armed as the open's send ends, after `began`: its first poll is due at once.
        #expect(rig.host.calls == ["register", "register", "began", "startTick"])
        #expect(rig.host.armed?.at == rig.clock)
        rig.runner.send(.cancel)
        #expect(rig.host.calls.suffix(3) == ["unregister", "stopTick", "ended"])
        rig.expectIdle()
    }

    @Test func aQuickTapSwitchesAndEnds() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.tick(after: 0.03, commandDown: false)
        rig.tick(after: 0.01, commandDown: false)  // the second read confirms it (N5)
        #expect(rig.activations == [2])
        #expect(!rig.host.applied.contains { if case .show = $0 { true } else { false } })
        rig.expectIdle()
    }

    @Test func releasingAfterTheShowSwitchesAndEnds() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.tick(after: 0.05)
        #expect(rig.host.applied.isEmpty)
        // The hold-back (0.12 s here) counts from the press.
        rig.tick(after: 0.08)
        #expect(rig.host.applied == [.show(items: [1, 2, 3], selection: 1)])
        rig.runner.send(.tabDown(backward: false))
        rig.tick(after: 0.01, commandDown: false)
        #expect(rig.activations == [3])
        rig.expectIdle()
    }

    @Test func theHoldBackCountsFromThePressNotTheRead() {
        let rig = RunnerRig()
        let pressed = rig.clock
        _ = rig.runner.open(backward: false, pressedAt: pressed) {
            rig.clock += 0.1  // a slow read
            return SessionRunner.Opening(items: [1, 2], frontmost: 1)
        }
        rig.tick(after: 0.03)
        #expect(rig.host.applied == [.show(items: [1, 2], selection: 1)])
        rig.runner.send(.cancel)
        rig.expectIdle()
    }

    @Test func theScrollTapIsOnOnlyOnceThePanelShows() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        // During the hold-back: no tap, so nothing is spent before the panel is up.
        rig.tick(after: 0.05)
        #expect(!rig.host.tapOn)
        rig.tick(after: 0.08)
        #expect(rig.host.tapOn)
        #expect(rig.host.calls.suffix(1) == ["tapOn"])
        // Steps and reloads don't turn it on again.
        rig.runner.send(.tabDown(backward: false))
        rig.runner.send(.appTerminated(3))
        #expect(rig.host.tapEnables == 1)
        rig.runner.send(.cancel)
        rig.expectIdle()
    }

    @Test func aQuickTapNeverTurnsTheScrollTapOn() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.tick(after: 0.03, commandDown: false)
        rig.tick(after: 0.01, commandDown: false)  // the second read confirms it (N5)
        #expect(rig.host.tapEnables == 0)
        rig.expectIdle()
    }

    @Test func escapeEnds() {
        let rig = RunnerRig()
        _ = rig.open([1, 2])
        rig.tick(after: 0.2)
        rig.runner.send(.cancel)
        #expect(rig.activations.isEmpty)
        rig.expectIdle()
    }

    @Test func aClickSwitchesAndEnds() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.tick(after: 0.2)
        rig.runner.send(.click(2))
        #expect(rig.activations == [3])
        rig.expectIdle()
    }

    @Test func theLastAppQuittingEnds() {
        let rig = RunnerRig()
        _ = rig.open([1, 2])
        rig.runner.send(.appTerminated(1))
        #expect(rig.runner.isActive)
        rig.runner.send(.appTerminated(2))
        rig.expectIdle()
    }

    @Test func theLastWindowClosingEnds() {
        let rig = RunnerRig()
        _ = rig.open([.window(1, 10), .window(2, 20)])
        rig.tick(after: 0.2)
        rig.runner.send(.windowClosed(10))
        #expect(rig.runner.isActive)
        rig.runner.send(.windowClosed(20))
        rig.expectIdle()
    }

    @Test func aSessionHeldForAnHourStaysOpenWithItsKeysAndTick() {
        let rig = RunnerRig()
        _ = rig.open([1, 2])
        rig.tick(after: 3600)
        #expect(rig.runner.isActive && rig.runner.holdsSessionKeys && rig.runner.isTicking)
        #expect(rig.activations.isEmpty)
        rig.tick(after: 0.1, commandDown: false)
        rig.expectIdle()
    }

    @Test func aLockMidSessionEndsItWithoutActing() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.tick(after: 0.2)
        rig.host.blocked = true
        rig.runner.send(.quitSelected)
        #expect(!rig.host.applied.contains { $0.actsOnApp })
        #expect(rig.host.lockEnds == 1)
        rig.expectIdle()
    }

    @Test func aLockedCommitDoesntSwitch() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.host.blocked = true
        rig.tick(after: 0.01, commandDown: false)
        rig.tick(after: 0.01, commandDown: false)  // the second read confirms it (N5)
        #expect(rig.activations.isEmpty)
        rig.expectIdle()
    }

    @Test func hidingKeepsTheSessionAndItsKeys() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.runner.send(.hideSelected)
        #expect(rig.host.applied == [.hide(2)])
        #expect(rig.runner.isActive && rig.host.keysHeld && rig.host.ticking)
        rig.runner.send(.cancel)
        rig.expectIdle()
    }

    @Test func aSecondSessionTakesTheKeysAgain() {
        let rig = RunnerRig()
        _ = rig.open([1, 2])
        rig.runner.send(.cancel)
        _ = rig.open([1, 2])
        #expect(rig.host.keysHeld && rig.host.ticking)
        rig.runner.send(.cancel)
        rig.expectIdle()
        #expect(rig.host.begun == 2)
        #expect(rig.host.registrations == 4)
        #expect(rig.host.unregistrations == 2)
    }

    @Test func eventsWithNoSessionChangeNothing() {
        let rig = RunnerRig()
        for event: SwitcherState.Event in [.cancel, .tick(commandDown: false), .tabDown(backward: false),
                                            .quitSelected, .appTerminated(1), .click(0)] {
            rig.runner.send(event)
        }
        #expect(rig.host.calls.isEmpty)
        rig.expectIdle()
    }

    /// Random runs of every event, the lock coming and going: whenever no session is open, its keys
    /// and its tick have gone, whichever way it ended.
    @Test(arguments: 0..<20) func everyWayOutGivesTheKeysBack(seed: Int) {
        var random = Generator(state: UInt64(seed) &+ 1)
        let rig = RunnerRig()
        for _ in 0..<400 {
            if !rig.runner.isActive {
                let count = random.next(4)
                let items = (0..<count).map { SwitcherItemID.window(pid_t($0 % 3 + 1), CGWindowID($0 + 10)) }
                _ = rig.open(items, frontmost: items.first, backward: random.chance(3))
                if !rig.runner.isActive { rig.expectIdle() }
                continue
            }
            rig.host.blocked = random.chance(8)
            let event: SwitcherState.Event = switch random.next(12) {
            case 0: .tick(commandDown: false)
            case 1: .cancel
            case 2: .appTerminated(pid_t(random.next(3) + 1))
            case 3: .windowClosed(CGWindowID(random.next(4) + 10))
            case 4: .quitSelected
            case 5: .hideSelected
            case 6: .closeSelected
            case 7: .click(random.next(4))
            case 8: .hover(random.next(4))
            case 9: .tabDown(backward: random.chance(2))
            case 10: .arrowDown(by: random.chance(2) ? 1 : -1)
            default: .tick(commandDown: true)
            }
            rig.clock += Double(random.next(300)) / 1000
            rig.runner.send(event)
            if rig.runner.isActive {
                #expect(rig.host.keysHeld && rig.host.ticking)
                #expect(rig.host.tapOn == rig.runner.holdsScrollTap)
            } else {
                rig.expectIdle()
            }
        }
        rig.runner.send(.cancel)
        rig.expectIdle()
    }
}

/// The one-shot tick: re-armed after every event, always on the 10 ms grid from the session's start, so
/// the show and a held key's repeats come on the same ticks as before.
@MainActor @Suite struct SessionRunnerTimingTests {
    private let ms = 0.001

    @Test func theFirstPollIsDueAtOnceThenEveryTenMilliseconds() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        #expect(rig.host.armed?.at == 100)
        #expect(rig.host.armed?.leeway == SessionTick.leeway)
        #expect(rig.runner.armedKind == .poll)
        rig.fire()
        #expect(abs(rig.host.armed!.at - 100.010) < 1e-9)
        rig.fire(late: 0.004)
        #expect(abs(rig.host.armed!.at - 100.020) < 1e-9)
    }

    @Test func anEventBetweenPollsDoesntMoveTheGrid() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.fire()
        rig.clock += 0.004
        rig.runner.send(.tabUp)
        #expect(abs(rig.host.armed!.at - 100.010) < 1e-9)
    }

    /// The panel appears, and a held key steps, on the first 10 ms tick at or after
    /// its time: no deadline moves either earlier.
    @Test func theShowAndAHeldKeysRepeatComeOnTheGridAsBefore() {
        let rig = RunnerRig()
        // Pressed 3 ms before the read finished: the hold-back ends at 100.117, between two ticks.
        _ = rig.runner.open(backward: false, pressedAt: rig.clock - 0.003) {
            SessionRunner.Opening(items: (1...10).map { SwitcherItemID.app(pid_t($0)) }, frontmost: .app(1))
        }
        var shownAt: TimeInterval?
        var firstStepAt: TimeInterval?
        while firstStepAt == nil {
            #expect(rig.runner.armedKind == .poll)
            #expect(rig.host.armed?.leeway == SessionTick.leeway)
            rig.fire()
            if shownAt == nil, rig.runner.state.phase == .shown { shownAt = rig.clock }
            if rig.host.applied.contains(.select(2)) { firstStepAt = rig.clock }
        }
        // The tick at 100.12, not 100.117; the first repeat (99.997 + 0.5) at 100.50.
        #expect(abs(shownAt! - 100.120) < 1e-9)
        #expect(abs(firstStepAt! - 100.500) < 1e-9)
    }

    @Test(arguments: [
        SwitcherState.Event.tabDown(backward: false), .tabUp, .move(by: 1), .arrowDown(by: -1), .tick(commandDown: true),
        .hover(2), .scroll(steps: 1, firstWraps: false), .hideSelected, .quitSelected, .closeSelected, .appTerminated(3),
        .appLaunched(9), .windowClosed(31), .refresh(items: [1, 2, 3]),
    ])
    func everyEventKindReArmsTheTick(event: SwitcherState.Event) {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.tick(after: 0.2)
        let before = rig.host.schedules.count
        rig.clock += 0.002
        rig.runner.send(event)
        #expect(rig.runner.isActive)
        #expect(rig.host.schedules.count == before + 1)
        #expect(rig.host.armed!.at <= rig.clock + SessionTick.pollInterval.inSeconds + 1e-9)
    }

    @Test(arguments: [SwitcherState.Event.cancel, .tick(commandDown: false), .click(0)])
    func everyEndStopsTheTickAndNothingReArmsIt(event: SwitcherState.Event) {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.tick(after: 0.2)
        rig.runner.send(event)
        rig.expectIdle()
        let after = rig.host.schedules.count
        rig.runner.send(.tabDown(backward: false))
        rig.runner.send(.tick(commandDown: true))
        #expect(rig.host.schedules.count == after)
        rig.expectIdle()
    }

    @Test func theLockPathsEarlyReturnAndItsNestedCancelLeaveNothingArmed() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.tick(after: 0.2)
        rig.host.blocked = true
        rig.runner.send(.quitSelected)
        #expect(rig.host.lockEnds == 1)
        rig.expectIdle()
    }

    @Test func theWatchRunsAfterATicksEffectsAndBeforeTheReArm() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.runner.send(.tabUp)
        var seen: (shown: Bool, schedules: Int)?
        rig.host.onTickApplied = { _ in
            seen = (rig.host.applied.contains(.show(items: [1, 2, 3], selection: 1)), rig.host.schedules.count)
        }
        let before = rig.host.schedules.count
        rig.tick(after: 0.12)
        #expect(seen?.shown == true)
        #expect(seen?.schedules == before)
        #expect(rig.host.schedules.count == before + 1)
        #expect(rig.host.tickApplications == [rig.clock])
    }

    /// N5: before the show, a release commits on the second poll that reads it, never on one read alone.
    @Test func aQuickTapCommitsOnTheSecondPollThatReadsTheRelease() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.fire()
        rig.fire()
        // ⌘ released at 100.013; the poll at 100.02 reads it, the one at 100.03 confirms it.
        rig.fire(commandDown: false)
        #expect(rig.activations.isEmpty && rig.runner.isActive)
        rig.fire(commandDown: false)
        #expect(abs(rig.clock - 100.030) < 1e-9)
        #expect(rig.activations == [2])
        rig.expectIdle()
    }

    /// N5: quick ⌘⇧⇥ (`backward: true`) release before the show confirms on the second poll and selects the last item.
    @Test func aQuickBackwardTapCommitsLastItemOnSecondPollThatReadsTheRelease() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1, backward: true)
        rig.fire()
        rig.fire(commandDown: false)
        #expect(rig.activations.isEmpty && rig.runner.isActive)
        #expect(!rig.host.applied.contains { if case .show = $0 { true } else { false } })
        rig.fire(commandDown: false)
        #expect(abs(rig.clock - 100.020) < 1e-9)
        #expect(rig.activations == [3])
        #expect(!rig.host.applied.contains { if case .show = $0 { true } else { false } })
        rig.expectIdle()
    }

    /// N5: a single false read of ⌘ up while it's held does nothing at all: no commit, no show, no step.
    @Test func aSingleFalseReleaseBeforeTheShowIsIgnored() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.fire()
        rig.fire(commandDown: false)
        rig.fire()
        #expect(rig.runner.isActive && rig.activations.isEmpty)
        while rig.runner.state.phase != .shown { rig.fire() }
        #expect(rig.host.applied == [.show(items: [1, 2, 3], selection: 1)])
    }

    /// N5: the single read held back at the show's own tick doesn't show the panel either.
    @Test func aReleaseReadAtTheShowsTickNeitherShowsNorCommitsUntilConfirmed() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        while rig.host.armed!.at < 100.12 - 1e-6 { rig.fire() }
        rig.fire(commandDown: false)
        #expect(rig.host.applied.isEmpty)
        rig.fire(commandDown: false)
        #expect(rig.activations == [2])
        #expect(!rig.host.applied.contains { if case .show = $0 { true } else { false } })
    }

    /// Liveness (A5): random events, the clock jumping to the armed time or a hair either side. After every
    /// send, an open session has a tick armed within one poll and its leeway; a closed one has none. Ticks
    /// only ever come from the armed time, so no deadline is ever skipped or repeated for ever.
    @Test(arguments: 0..<40) func anOpenSessionAlwaysHasATickArmedSoon(seed: Int) {
        var random = Generator(state: UInt64(seed) &+ 7)
        let rig = RunnerRig()
        for _ in 0..<600 {
            if !rig.runner.isActive {
                rig.clock += Double(random.next(400)) / 1000
                let count = random.next(5)
                _ = rig.open((0..<count).map { SwitcherItemID.app(pid_t($0 + 1)) }, frontmost: .app(1),
                             backward: random.chance(4))
            } else if random.next(3) == 0 {
                rig.clock += Double(random.next(30)) / 1000
                let event: SwitcherState.Event = switch random.next(9) {
                case 0: .tabDown(backward: random.chance(2))
                case 1: .tabUp
                case 2: .arrowDown(by: random.chance(2) ? 1 : -1)
                case 3: .hover(random.next(4))
                case 4: .scroll(steps: random.next(5) - 2, firstWraps: random.chance(2))
                case 5: .appTerminated(pid_t(random.next(5)))
                case 6: random.chance(4) ? .cancel : .hideSelected
                case 7: .click(random.next(4))
                default: .refresh(items: (0..<random.next(4)).map { SwitcherItemID.app(pid_t($0 + 1)) })
                }
                rig.host.watchDeadline = random.chance(5) ? rig.clock + Double(random.next(100)) / 1000 : nil
                // The panel becoming key, or losing it.
                if random.chance(4) { rig.host.panelKeySince = random.chance(3) ? nil : rig.clock }
                        rig.runner.send(event)
            } else {
                let late = [-0.0004, 0, 0, 0.0006, 0.004][random.next(5)]
                let due = rig.host.armed!.at
                rig.fire(commandDown: random.next(40) != 0, late: late)
                // A tick at or after its time takes what it was armed for: the next is later, never the same.
                if rig.clock >= due, rig.runner.isActive {
                    #expect(rig.host.armed!.at > due, "re-armed for the moment it just fired at")
                }
            }
            if rig.runner.isActive {
                guard let armed = rig.host.armed else {
                    Issue.record("an open session has no tick armed")
                    return
                }
                // Once the panel hears ⌘ released, the safety poll's bound; otherwise one 10 ms poll's.
                let bound = rig.host.panelKeySince == nil
                    ? SessionTick.pollInterval + SessionTick.leeway : SessionTick.missedReleaseBound
                #expect(armed.at <= rig.clock + bound.inSeconds + 1e-9)
            } else {
                rig.expectIdle()
            }
        }
    }
}

/// Once the panel shows, is key and is past the hand-off grace, a ⌘ release is heard from its
/// modifier changes, and a 50 ms safety poll replaces the 10 ms one.
@MainActor @Suite struct SessionRunnerModifierTests {
    /// A session whose panel has just shown, the panel key from `keyAt` relative to the show (nil: not key).
    private func shown(keyAt offset: TimeInterval? = 0) -> RunnerRig {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.runner.send(.tabUp)
        rig.host.onApply = { effect in
            if case .show = effect, let offset { rig.host.panelKeySince = rig.clock + offset }
        }
        while rig.runner.state.phase != .shown { rig.fire() }
        return rig
    }

    private var grace: TimeInterval { SessionTick.handoffGrace.inSeconds }

    @Test func beforeTheShowThePollStaysEveryTenMillisecondsEvenWithThePanelKey() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.host.panelKeySince = rig.clock
        rig.fire()
        rig.fire()
        #expect(rig.runner.armedKind == .poll)
        #expect(abs(rig.host.armed!.at - 100.020) < 1e-9)
    }

    @Test func shownButNotKeyThePollStaysEveryTenMilliseconds() {
        let rig = shown(keyAt: nil)
        rig.fire()
        rig.fire()
        #expect(rig.runner.armedKind == .poll)
        #expect(rig.host.armed!.at - rig.clock <= 0.010 + 1e-9)
    }

    @Test func theGridRunsJustInsideTheGraceAndTheSafetyPollJustPastIt() {
        let rig = shown()
        let shownAt = rig.clock
        #expect(rig.runner.armedKind == .poll)
        rig.fire()  // 10 ms after the show: inside the grace.
        #expect(rig.clock - shownAt < grace)
        #expect(rig.runner.armedKind == .poll)
        #expect(rig.host.armed!.at - rig.clock <= 0.010 + 1e-9)
        rig.fire(late: 0.001)  // just past it
        #expect(rig.clock - shownAt >= grace)
        #expect(rig.runner.armedKind == .safetyPoll)
        #expect(abs(rig.host.armed!.at - (rig.clock + 0.050)) < 1e-9)
        #expect(rig.host.armed?.leeway == SessionTick.leeway)
    }

    /// R1: a cold first show's `becomeKey` came 29 ms before `makeKey()` returned; the grace still counts
    /// from the show, so the 10 ms grid runs for 20 ms after it.
    @Test func aPanelKeyEarlyStillGetsTheWholeGraceAfterTheShow() {
        let rig = shown(keyAt: -0.029)
        let shownAt = rig.clock
        #expect(rig.runner.armedKind == .poll)
        rig.fire()
        #expect(rig.runner.armedKind == .poll)
        #expect(!rig.runner.hearsModifierChanges(at: shownAt + grace - 0.0001))
        #expect(rig.runner.hearsModifierChanges(at: shownAt + grace))
    }

    @Test func aModifierTickMovesTheSafetyPollFiftyMillisecondsOn() {
        let rig = shown()
        rig.clock += 0.025
        rig.runner.send(.tick(commandDown: true))
        #expect(rig.runner.armedKind == .safetyPoll)
        rig.clock += 0.03
        rig.runner.send(.tick(commandDown: true))
        #expect(abs(rig.host.armed!.at - (rig.clock + 0.050)) < 1e-9)
    }

    @Test func losingKeyGoesBackToTheGridAtOnceAndRegainingStartsANewGrace() {
        let rig = shown()
        rig.clock += 0.025
        rig.runner.send(.tick(commandDown: true))
        #expect(rig.runner.armedKind == .safetyPoll)
        rig.clock += 0.01
        rig.host.panelKeySince = nil
        rig.runner.keyLost(commandDown: true)
        #expect(rig.runner.armedKind == .poll)
        #expect(rig.host.armed!.at - rig.clock <= 0.010 + 1e-9)
        rig.host.panelKeySince = rig.clock
        rig.fire()
        #expect(rig.runner.armedKind == .poll)
        rig.clock += grace
        rig.runner.send(.tick(commandDown: true))
        #expect(rig.runner.armedKind == .safetyPoll)
    }

    /// A held ⇥ or arrow keeps the 10 ms poll, so its repeats step on the same 10 ms grid.
    @Test func aHeldKeyKeepsTheTenMillisecondPollWhileHeard() {
        let rig = shown()
        rig.clock += 0.025
        rig.runner.send(.tick(commandDown: true))
        #expect(rig.runner.armedKind == .safetyPoll)
        rig.runner.send(.arrowDown(by: 1))
        #expect(rig.runner.armedKind == .poll)
        #expect(rig.host.armed!.at - rig.clock <= 0.010 + 1e-9)
        rig.runner.send(.tabUp)
        #expect(rig.runner.armedKind == .safetyPoll)
    }

    @Test func aModifierTickWithCommandUpCommitsAtOnce() {
        let rig = shown()
        rig.clock += 0.04
        rig.runner.send(.tick(commandDown: false))
        #expect(rig.activations == [2])
        rig.expectIdle()
    }

    /// If the panel never hears the release (remote input, say), the safety poll commits it
    /// within `missedReleaseBound`.
    @Test(arguments: 0..<30) func aReleaseNeverHeardCommitsWithinTheBound(seed: Int) {
        var random = Generator(state: UInt64(seed) &+ 3)
        let rig = shown()
        let released = rig.clock + 0.03 + Double(random.next(300)) / 1000
        while rig.runner.isActive {
            let late = [0, 0.002, 0.005][random.next(3)]
            // ⌘ as it reads when the tick actually comes.
            let firesAt = max(rig.clock, rig.host.armed!.at + late)
            rig.fire(commandDown: firesAt < released, late: late)
        }
        #expect(rig.activations == [2])
        #expect(rig.clock - released <= SessionTick.missedReleaseBound.inSeconds + 1e-9)
    }

    /// R2: the panel's key callbacks run inside `show()`, inside the show's send: no tick nests there, so
    /// nothing commits or dismisses mid-show, and the outer send is the only one.
    @Test func aKeyChangeInsideTheShowSendsNoNestedTick() {
        let rig = RunnerRig()
        _ = rig.open([1, 2, 3], frontmost: 1)
        rig.runner.send(.tabUp)
        var sendingDuringShow: Bool?
        rig.host.onApply = { effect in
            guard case .show = effect else { return }
            sendingDuringShow = rig.runner.isSending
            // ⌘ already up: a nested tick here would commit inside the show.
            rig.runner.keyLost(commandDown: false)
        }
        let ticks = rig.host.tickApplications.count
        while rig.runner.state.phase != .shown { rig.fire() }
        #expect(sendingDuringShow == true)
        #expect(rig.activations.isEmpty)
        #expect(rig.runner.isActive)
        #expect(rig.host.tickApplications.count > ticks)
        #expect(rig.host.applied.filter { if case .show = $0 { true } else { false } }.count == 1)
    }

    @Test func keyLostOutsideASendTicksAtOnce() {
        let rig = shown()
        rig.clock += 0.04
        rig.host.panelKeySince = nil
        rig.runner.keyLost(commandDown: false)
        #expect(rig.activations == [2])
        rig.expectIdle()
    }
}
