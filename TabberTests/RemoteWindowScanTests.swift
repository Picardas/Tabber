import CoreGraphics
import Foundation
import Testing
@testable import Tabber

/// A stand-in app: what each element ID is, and every ID asked about, in order.
private final class FakeApp {
    var answers: [UInt64: RemoteWindowScan.Answer]
    /// Every ID up to this (exclusive) not in `answers` is some other element.
    var elementsUpTo: UInt64
    private(set) var asked: [UInt64] = []

    init(_ answers: [UInt64: RemoteWindowScan.Answer] = [:], elementsUpTo: UInt64 = 0) {
        self.answers = answers
        self.elementsUpTo = elementsUpTo
    }

    func probe(_ id: UInt64) -> RemoteWindowScan.Answer {
        asked.append(id)
        if let answer = answers[id] { return answer }
        return id < elementsUpTo ? .other : .none
    }
}

/// A sweep's progress and what it found, as `WindowDetails` keeps it (the found ones go to `KeptElements`).
private final class Sweeping {
    var state = RemoteWindowScan.State()
    var found: [UInt64: CGWindowID] = [:]
    var kept: Set<CGWindowID> { Set(found.values) }

    func plan(_ unexplained: Set<CGWindowID>) -> Bool {
        RemoteWindowScan.plan(&state, unexplained: unexplained, kept: kept)
    }

    /// Runs passes until the sweep stops, as read-aheads would (each pass its own trigger's).
    @discardableResult
    func sweep(_ app: FakeApp, maxPasses: Int = 1000) -> [RemoteWindowScan.PassResult] {
        var results: [RemoteWindowScan.PassResult] = []
        for _ in 0..<maxPasses {
            let result = RemoteWindowScan.pass(from: state, known: kept, probe: app.probe, shouldGoOn: { true })
            state.apply(result)
            found.merge(result.found) { _, new in new }
            results.append(result)
            if result.end != .more { break }
        }
        return results
    }
}

@Suite struct RemoteWindowScanPlanTests {
    @Test func nothingUnexplainedNeedsNoSweep() {
        let sweeping = Sweeping()
        #expect(!sweeping.plan([]))
        #expect(sweeping.state.target.isEmpty)
    }

    @Test func anUnexplainedWindowStartsASweepFromZero() {
        let sweeping = Sweeping()
        #expect(sweeping.plan([184]))
        #expect(sweeping.state.target == [184])
        #expect(sweeping.state.next == 0)
    }

    // 1.1.1: a window with a kept element (AXWindows listed it while it was on this desktop) is
    // re-read from it at ⌘⇥, never swept for.
    @Test func aWindowWithAKeptElementIsNeverSweptFor() {
        var state = RemoteWindowScan.State()
        #expect(!RemoteWindowScan.plan(&state, unexplained: [184], kept: [184, 99]))
        #expect(state.target.isEmpty)
        #expect(RemoteWindowScan.plan(&state, unexplained: [184, 185], kept: [184]))
        #expect(state.target == [185])
    }

    // The reviewer's must-fix: a pid and launch is swept again only when its unexplained set
    // gains a window the finished sweep wasn't for.
    @Test func aFinishedSweepIsRepeatedOnlyForNewWindows() {
        let sweeping = Sweeping()
        #expect(sweeping.plan([184, 185]))
        sweeping.state.swept = true
        sweeping.state.highestAnswered = 900
        sweeping.state.next = 1924
        // The same set, or less of it: nothing to do, though none of it was found.
        #expect(!sweeping.plan([184, 185]))
        #expect(!sweeping.plan([185]))
        #expect(sweeping.state.swept)
        // A new window: swept again from just below the highest ID that answered.
        #expect(sweeping.plan([185, 300]))
        #expect(!sweeping.state.swept)
        #expect(sweeping.state.next == 901 - RemoteWindowScan.backtrack)
        #expect(sweeping.state.target.isSuperset(of: [185, 300]))
    }

    @Test func aSweepUnderWayGoesOnAndTakesNewWindows() {
        let sweeping = Sweeping()
        #expect(sweeping.plan([184]))
        sweeping.state.next = 256
        #expect(sweeping.plan([300]))
        #expect(sweeping.state.next == 256)
        #expect(sweeping.state.target == [184, 300])
    }
}

@Suite struct RemoteWindowScanPassTests {
    @Test func aPassMakesAtMostPassSizeCalls() {
        let app = FakeApp([5000: .window(184)], elementsUpTo: 6000)
        let sweeping = Sweeping()
        _ = sweeping.plan([184])
        let result = RemoteWindowScan.pass(from: sweeping.state, probe: app.probe, shouldGoOn: { true })
        #expect(result.end == .more)
        #expect(result.probed == RemoteWindowScan.passSize)
        #expect(app.asked == Array(0..<UInt64(RemoteWindowScan.passSize)))
        #expect(result.next == UInt64(RemoteWindowScan.passSize))
    }

    // Element IDs come from a per-process counter: a long-running app's window is found past 1024,
    // the calls capped per pass rather than the IDs.
    @Test func aWindowFarUpTheRangeIsFoundOverSeveralPasses() {
        let app = FakeApp([5000: .window(184)], elementsUpTo: 6000)
        let sweeping = Sweeping()
        _ = sweeping.plan([184])
        let results = sweeping.sweep(app)
        #expect(results.last?.end == .swept)
        #expect(results.allSatisfy { $0.probed <= RemoteWindowScan.passSize })
        #expect(sweeping.found == [5000: 184])
        // Stopped as soon as the window it was for turned up.
        #expect(app.asked.last == 5000)
        #expect(sweeping.state.swept)
    }

    // A pass ends once every window it's for is kept, found by it or listed by AXWindows meanwhile.
    @Test func aPassEndsWhenItsWindowsAreKept() {
        let app = FakeApp(elementsUpTo: 6000)
        var state = RemoteWindowScan.State()
        _ = RemoteWindowScan.plan(&state, unexplained: [184], kept: [])
        let result = RemoteWindowScan.pass(from: state, known: [184], probe: app.probe, shouldGoOn: { true })
        #expect(result.end == .swept)
        #expect(app.asked.isEmpty)
    }

    @Test func theSweepEndsAGapPastTheHighestIDThatAnswered() {
        let app = FakeApp([3: .window(9)], elementsUpTo: 300)
        let sweeping = Sweeping()
        _ = sweeping.plan([184])
        let results = sweeping.sweep(app)
        #expect(results.last?.end == .swept)
        #expect(sweeping.state.highestAnswered == 299)
        #expect(app.asked.last == 299 + RemoteWindowScan.endGap)
        #expect(sweeping.found == [3: 9])
        #expect(sweeping.state.windowsFound == 1)
    }

    @Test func noIDAtOrPastTheCeilingIsAsked() {
        let app = FakeApp(elementsUpTo: 1_000_000)
        let sweeping = Sweeping()
        _ = sweeping.plan([184])
        let results = sweeping.sweep(app, maxPasses: 10_000)
        #expect(results.last?.end == .swept)
        #expect(app.asked.max() == RemoteWindowScan.ceiling - 1)
        #expect(app.asked.count == Int(RemoteWindowScan.ceiling))
    }

    @Test func aStallEndsThePassWithoutPassingTheID() {
        let app = FakeApp([10: .stalled], elementsUpTo: 50)
        let sweeping = Sweeping()
        _ = sweeping.plan([184])
        let result = RemoteWindowScan.pass(from: sweeping.state, probe: app.probe, shouldGoOn: { true })
        #expect(result.end == .stalled)
        #expect(result.probed == 11)
        sweeping.state.apply(result)
        #expect(sweeping.state.next == 10)
        #expect(!sweeping.state.swept)
    }

    // ⌘⇥'s abandon flag, the pass's budget or the kill switch, checked before every call.
    @Test func theGoOnCheckComesBeforeEveryCall() {
        let app = FakeApp(elementsUpTo: 500)
        let sweeping = Sweeping()
        _ = sweeping.plan([184])
        var checks = 0
        let result = RemoteWindowScan.pass(from: sweeping.state, probe: app.probe, shouldGoOn: {
            checks += 1
            return checks <= 5
        })
        #expect(result.end == .stopped)
        #expect(result.probed == 5)
        #expect(app.asked == [0, 1, 2, 3, 4])
        sweeping.state.apply(result)
        // The next pass picks up where it stopped.
        let next = RemoteWindowScan.pass(from: sweeping.state, probe: app.probe, shouldGoOn: { true })
        #expect(app.asked[5] == 5)
        #expect(next.end == .more)
    }

    // The learned range: once swept, a later read-ahead sweeps nothing for the same windows; a new
    // window is looked for from just below the highest ID that answered.
    @Test func laterSweepsStartFromTheLearnedRange() {
        let app = FakeApp([100: .window(184), 200: .window(185)], elementsUpTo: 400)
        let sweeping = Sweeping()
        _ = sweeping.plan([184, 185])
        sweeping.sweep(app)
        #expect(sweeping.found == [100: 184, 200: 185])
        let firstSweep = app.asked.count
        #expect(!sweeping.plan([184, 185]))
        // A window made since: element 450, past the old range.
        app.answers[450] = .window(186)
        app.elementsUpTo = 500
        #expect(sweeping.plan([184, 185, 186]))
        sweeping.sweep(app)
        #expect(sweeping.state.highestAnswered == 450)
        let second = Array(app.asked[firstSweep...])
        #expect(second == Array((201 - RemoteWindowScan.backtrack)...450))
        #expect(sweeping.found[450] == 186)
    }

    @Test func aWindowWithoutAWindowIDIsCountedButNotFound() {
        let app = FakeApp([2: .window(nil), 3: .window(0)], elementsUpTo: 4)
        let sweeping = Sweeping()
        _ = sweeping.plan([184])
        sweeping.sweep(app)
        #expect(sweeping.found.isEmpty)
        #expect(sweeping.state.windowsFound == 2)
    }
}

@Suite struct RemoteScanCacheTests {
    private let launched = Date(timeIntervalSinceReferenceDate: 700_000_000)

    @Test func aStateIsOfOneLaunch() {
        var cache = RemoteScanCache()
        _ = cache.update(1, launchDate: launched, epoch: 0) { $0.next = 77 }
        #expect(cache.state(1, launchDate: launched)?.next == 77)
        // A reused pid: another launch's state is no use, and is replaced on update.
        #expect(cache.state(1, launchDate: launched.addingTimeInterval(1)) == nil)
        _ = cache.update(1, launchDate: launched.addingTimeInterval(1), epoch: 0) { $0.next = 3 }
        #expect(cache.state(1, launchDate: launched) == nil)
        #expect(cache.state(1, launchDate: launched.addingTimeInterval(1))?.next == 3)
    }

    @Test func aResetForgetsEverythingAndAPassFromBeforeCantRefillIt() {
        var cache = RemoteScanCache()
        _ = cache.update(1, launchDate: launched, epoch: 0) { $0.next = 77 }
        let epoch = cache.epoch
        cache.reset()
        #expect(cache.states.isEmpty)
        #expect(cache.update(1, launchDate: launched, epoch: epoch) { $0.next = 77 } == nil)
        #expect(cache.states.isEmpty)
    }

    @Test func aQuitAppIsForgotten() {
        var cache = RemoteScanCache()
        _ = cache.update(1, launchDate: launched, epoch: 0) { $0.next = 9 }
        _ = cache.update(2, launchDate: launched, epoch: 0) { $0.next = 9 }
        cache.remove(1)
        #expect(cache.state(1, launchDate: launched) == nil)
        #expect(cache.state(2, launchDate: launched) != nil)
    }
}
