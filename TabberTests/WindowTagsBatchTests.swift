import CoreFoundation
import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import Tabber

/// Counts the fake Core Foundation objects alive, so a read path that doesn't release one shows.
private nonisolated final class Live: Sendable {
    let count = Mutex(0)
    let made = Mutex(0)
}

/// Stands in for SkyLight's query result.
private nonisolated final class FakeResult: Sendable {
    let live: Live
    let windows: [(CGWindowID, UInt64)]

    init(_ live: Live, windows: [(CGWindowID, UInt64)]) {
        self.live = live
        self.windows = windows
        live.count.withLock { $0 += 1 }
        live.made.withLock { $0 += 1 }
    }

    deinit { live.count.withLock { $0 -= 1 } }
}

/// Stands in for its iterator: before the first `advance` it's on no window.
private nonisolated final class FakeIterator: Sendable {
    let live: Live
    let windows: [(CGWindowID, UInt64)]
    let position = Mutex(-1)
    /// Never ends: advancing always succeeds, on the last window.
    let endless: Bool

    init(_ live: Live, windows: [(CGWindowID, UInt64)], endless: Bool = false) {
        self.live = live
        self.windows = windows
        self.endless = endless
        live.count.withLock { $0 += 1 }
        live.made.withLock { $0 += 1 }
    }

    deinit { live.count.withLock { $0 -= 1 } }

    func advance() -> Bool {
        position.withLock { position in
            if endless { position = min(position + 1, windows.count - 1); return true }
            position += 1
            return position < windows.count
        }
    }

    var current: (CGWindowID, UInt64) { windows[position.withLock { $0 }] }
}

/// What the fake calls do; each returns its objects retained (+1), as SkyLight's do.
private nonisolated struct Behavior: Sendable {
    /// What the iterator gives; nil: the windows asked for, each with tags equal to its ID.
    var windows: [(CGWindowID, UInt64)]?
    var queryFails = false
    var resultIsWrongType = false
    var copyFails = false
    var iteratorIsWrongType = false
    var endless = false
    /// Each advance takes this long.
    var advanceDelay: Duration = .zero
}

private nonisolated func fakeCalls(_ behavior: Behavior, live: Live) -> WindowTags.BatchCalls {
    WindowTags.BatchCalls(
        query: { windows, count in
            guard !behavior.queryFails else { return nil }
            let asked = (windows as NSArray).compactMap { ($0 as? NSNumber)?.uint32Value }
            #expect(asked.count == Int(count))
            let given = behavior.windows ?? asked.map { ($0, UInt64($0)) }
            // A wrong type: an iterator where the result should be.
            let object: AnyObject = behavior.resultIsWrongType
                ? FakeIterator(live, windows: given) : FakeResult(live, windows: given)
            return Unmanaged.passRetained(object)
        },
        copyWindows: { result in
            guard !behavior.copyFails, let result = result as? FakeResult else { return nil }
            let object: AnyObject = behavior.iteratorIsWrongType
                ? FakeResult(live, windows: result.windows)
                : FakeIterator(live, windows: result.windows, endless: behavior.endless)
            return Unmanaged.passRetained(object)
        },
        advance: { iterator in
            if behavior.advanceDelay > .zero { Thread.sleep(forTimeInterval: behavior.advanceDelay.seconds) }
            return (iterator as? FakeIterator)?.advance() ?? false
        },
        windowID: { ($0 as? FakeIterator)?.current.0 ?? 0 },
        tags: { ($0 as? FakeIterator)?.current.1 ?? 0 },
        typeName: { object in
            object is FakeResult ? WindowTags.resultTypeName
                : object is FakeIterator ? WindowTags.iteratorTypeName : "something else"
        })
}

private nonisolated extension Duration {
    var seconds: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}

private nonisolated func read(_ ids: [CGWindowID], _ behavior: Behavior = Behavior(), live: Live,
                              deadline: ContinuousClock.Instant = .now + .seconds(5)) -> WindowTags.Batch {
    WindowTags.batchRead(ids, deadline: deadline, calls: fakeCalls(behavior, live: live))
}

@Suite struct WindowTagsBatchTests {
    @Test func eachWindowAskedForGetsItsTags() {
        let live = Live()
        let batch = read([5, 6, 7], live: live)
        #expect(batch == WindowTags.Batch(status: .read, tags: [5: 5, 6: 6, 7: 7]))
        #expect(live.made.withLock { $0 } == 2)
        #expect(live.count.withLock { $0 } == 0)
    }

    // The iterator leaves out a window that's gone; one it gives that wasn't asked for is ignored.
    @Test func onlyTheWindowsAskedForAndGivenCount() {
        let live = Live()
        let batch = read([5, 6, 7], Behavior(windows: [(5, 0x10), (99, 0x20), (7, 0x30)]), live: live)
        #expect(batch == WindowTags.Batch(status: .read, tags: [5: 0x10, 7: 0x30]))
        #expect(live.count.withLock { $0 } == 0)
    }

    // A window given twice, or more windows than asked for: not the iterator measured.
    @Test func anIteratorGivingAWindowTwiceOrTooManyFails() {
        let live = Live()
        let twice = read([5, 6], Behavior(windows: [(5, 1), (5, 2)]), live: live)
        #expect(twice == WindowTags.Batch(status: .failed, note: "the iterator gave a window twice"))
        let tooMany = read([5, 6], Behavior(windows: [(5, 1), (99, 2), (6, 3)]), live: live)
        #expect(tooMany == WindowTags.Batch(status: .failed, note: "the iterator ran past the windows asked for"))
        #expect(live.made.withLock { $0 } == 4)
        #expect(live.count.withLock { $0 } == 0)
    }

    // A result or an iterator of another type fails, naming the type seen, and is released.
    @Test func aTypeMismatchNamesTheTypeSeenAndReleasesWhatItGot() {
        let live = Live()
        #expect(read([5], Behavior(resultIsWrongType: true), live: live)
            == WindowTags.Batch(status: .failed, note: "expected a SLSWindowQueryResult, got a SLSWindowIterator"))
        #expect(read([5], Behavior(iteratorIsWrongType: true), live: live)
            == WindowTags.Batch(status: .failed, note: "expected a SLSWindowIterator, got a SLSWindowQueryResult"))
        // The query's result, the wrong-typed one, then the result and the wrong-typed iterator.
        #expect(live.made.withLock { $0 } == 3)
        #expect(live.count.withLock { $0 } == 0)
    }

    @Test func noWindowsMakeNoQuery() {
        let live = Live()
        #expect(read([], live: live) == WindowTags.Batch(status: .read))
        #expect(live.made.withLock { $0 } == 0)
    }

    @Test func aDeadlineAlreadyPassedMakesNoQuery() {
        let live = Live()
        #expect(read([5], live: live, deadline: .now - .milliseconds(1)).status == .late)
        #expect(live.made.withLock { $0 } == 0)
    }

    // Every way the read can fail, and each object it got is released.
    @Test(arguments: [
        Behavior(queryFails: true), Behavior(resultIsWrongType: true), Behavior(copyFails: true),
        Behavior(iteratorIsWrongType: true), Behavior(endless: true),
    ])
    fileprivate func aFailureIsFailedAndReleasesWhatItGot(_ behavior: Behavior) {
        let live = Live()
        #expect(read([5, 6], behavior, live: live).status == .failed)
        #expect(live.count.withLock { $0 } == 0)
    }

    @Test func anIteratorPastTheDeadlineIsLateAndReleased() {
        let live = Live()
        let batch = read([5, 6, 7], Behavior(advanceDelay: .milliseconds(3)), live: live,
                         deadline: .now + .milliseconds(2))
        #expect(batch == WindowTags.Batch(status: .late))
        #expect(live.made.withLock { $0 } == 2)
        #expect(live.count.withLock { $0 } == 0)
    }

    // The leak harness: the read path many times over, through every outcome. Each fake object counts
    // itself in and out, so one not released on any path would leave the count above zero.
    @Test func manyReadsReleaseEverything() {
        let live = Live()
        let behaviors = [
            Behavior(), Behavior(windows: [(5, 1), (99, 2)]), Behavior(queryFails: true),
            Behavior(resultIsWrongType: true), Behavior(copyFails: true), Behavior(iteratorIsWrongType: true),
            Behavior(endless: true), Behavior(windows: [(5, 1), (5, 2)]), Behavior(windows: [(1, 1), (2, 2), (3, 3), (4, 4)]),
            Behavior(advanceDelay: .microseconds(50)),
        ]
        for round in 0..<2_000 {
            let ids = (0..<(round % 40)).map { CGWindowID($0 + 1) }
            let behavior = behaviors[round % behaviors.count]
            // The slow iterator against a deadline it passes mid-way.
            let deadline: ContinuousClock.Instant = behavior.advanceDelay > .zero ? .now + .microseconds(60) : .now + .seconds(5)
            _ = read(ids, behavior, live: live, deadline: deadline)
        }
        #expect(live.made.withLock { $0 } > 2_000)
        #expect(live.count.withLock { $0 } == 0)
    }
}
