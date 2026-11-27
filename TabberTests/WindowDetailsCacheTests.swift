import CoreGraphics
import Foundation
import Testing
@testable import Tabber

@Suite struct WindowDetailsCacheTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1000)
    private let windows = [AccessibilityWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100), isMinimized: false, title: "A")]

    @Test func entriesLastAMinute() {
        var cache = WindowDetailsCache()
        cache.store(windows, pid: 1, at: start, hasTitles: true, epoch: 0)
        #expect(cache.lookup(1, now: start.addingTimeInterval(59), needTitles: true) == windows)
        #expect(cache.lookup(1, now: start.addingTimeInterval(60), needTitles: true) == nil)
        cache.store(windows, pid: 2, at: start.addingTimeInterval(30), hasTitles: true, epoch: 0)
        cache.purge(now: start.addingTimeInterval(61))
        #expect(Set(cache.entries.keys) == [2])
    }

    @Test func aReadWithoutTitlesDoesntServeTitles() {
        var cache = WindowDetailsCache()
        cache.store(windows, pid: 1, at: start, hasTitles: false, epoch: 0)
        #expect(cache.lookup(1, now: start, needTitles: true) == nil)
        #expect(cache.lookup(1, now: start, needTitles: false) == windows)
        cache.store(windows, pid: 2, at: start, hasTitles: true, epoch: 0)
        #expect(cache.lookup(2, now: start, needTitles: false) == windows)
    }

    @Test func resetEmptiesItAndIgnoresReadsFromBefore() {
        var cache = WindowDetailsCache()
        cache.store(windows, pid: 1, at: start, hasTitles: true, epoch: 0)
        cache.reset()
        #expect(cache.entries.isEmpty)
        cache.store(windows, pid: 1, at: start, hasTitles: true, epoch: 0)
        #expect(cache.entries.isEmpty)
        cache.store(windows, pid: 1, at: start, hasTitles: true, epoch: cache.epoch)
        #expect(cache.entries.count == 1)
        cache.remove(1)
        #expect(cache.entries.isEmpty)
    }

    @Test func readAheadSkipsRecentReadsUnlessTheyLackTitles() {
        var cache = WindowDetailsCache()
        cache.store(windows, pid: 1, at: start, hasTitles: true, epoch: 0)
        cache.store(windows, pid: 2, at: start, hasTitles: false, epoch: 0)
        let soon = start.addingTimeInterval(10)
        #expect(cache.needsReading([3, 2, 1], now: soon, olderThan: 20, needTitles: false) == [3])
        #expect(cache.needsReading([3, 2, 1], now: soon, olderThan: 20, needTitles: true) == [3, 2])
        #expect(cache.needsReading([3, 2, 1], now: start.addingTimeInterval(25), olderThan: 20, needTitles: false) == [3, 2, 1])
    }

    @Test func theNextExpiryIsTheOldestEntrysAndNoneWhenEmpty() {
        var cache = WindowDetailsCache()
        #expect(cache.nextExpiry == nil)
        cache.store(windows, pid: 1, at: start.addingTimeInterval(20), hasTitles: true, epoch: 0)
        cache.store(windows, pid: 2, at: start, hasTitles: false, epoch: 0)
        #expect(cache.nextExpiry == start.addingTimeInterval(WindowDetailsCache.lifetime))
        cache.purge(now: start.addingTimeInterval(WindowDetailsCache.lifetime + 1))
        #expect(cache.nextExpiry == start.addingTimeInterval(20 + WindowDetailsCache.lifetime))
        cache.purge(now: start.addingTimeInterval(20 + WindowDetailsCache.lifetime))
        #expect(cache.nextExpiry == nil)
    }

    @Test func aResetLeavesNothingToExpire() {
        var cache = WindowDetailsCache()
        cache.store(windows, pid: 1, at: start, hasTitles: true, epoch: 0)
        cache.reset()
        #expect(cache.nextExpiry == nil)
    }

    // A pid macOS gave to a new process: the read of the old one never stands in for it.
    @Test func anEntryServesOnlyTheLaunchItWasReadFor() {
        var cache = WindowDetailsCache()
        let launched = start.addingTimeInterval(-3600)
        cache.store(windows, pid: 1, launchDate: launched, at: start, hasTitles: true, epoch: 0)
        #expect(cache.lookup(1, launchDate: launched, now: start, needTitles: true) == windows)
        #expect(cache.lookup(1, launchDate: start, now: start, needTitles: true) == nil)
        #expect(cache.lookup(1, now: start, needTitles: true) == nil)
        #expect(cache.needsReading([1], launchDates: [1: launched], now: start, olderThan: 20, needTitles: false).isEmpty)
        #expect(cache.needsReading([1], launchDates: [1: start], now: start, olderThan: 20, needTitles: false) == [1])
    }

    // How far the sweeps got, and the kept elements, go with the reads' reset paths, but outlive an entry.
    @Test func theSweepsStateAndKeptElementsGoWithAResetAndAQuitButNotWithAnExpiry() {
        var cache = WindowDetailsCache()
        let launched = start.addingTimeInterval(-3600)
        let handle = KeptHandle(object: NSObject())
        cache.store(windows, pid: 1, launchDate: launched, at: start, hasTitles: true, epoch: 0)
        #expect(cache.updateRemote(1, launchDate: launched, epoch: cache.epoch) { $0.next = 40 } != nil)
        #expect(cache.updateKept(epoch: cache.epoch) { $0.keep(handle, pid: 1, launchDate: launched, window: 184) } != nil)
        cache.purge(now: start.addingTimeInterval(120))
        #expect(cache.entries.isEmpty)
        #expect(cache.remoteState(1, launchDate: launched)?.next == 40)
        #expect(cache.kept.windows(pid: 1, launchDate: launched) == [184])
        // A failed read drops the entry, not the sweep's range or the kept elements.
        cache.remove(1)
        #expect(cache.remoteState(1, launchDate: launched) != nil)
        #expect(!cache.kept.entries.isEmpty)
        cache.forgetRemote(1)
        #expect(cache.remoteState(1, launchDate: launched) == nil)
        #expect(cache.kept.entries.isEmpty)
        _ = cache.updateRemote(1, launchDate: launched, epoch: cache.epoch) { $0.next = 40 }
        _ = cache.updateKept(epoch: cache.epoch) { $0.keep(handle, pid: 1, launchDate: launched, window: 184) }
        let before = cache.epoch
        cache.reset()
        #expect(cache.remoteState(1, launchDate: launched) == nil)
        #expect(cache.kept.entries.isEmpty)
        // A pass or read begun before the reset can't refill them.
        #expect(cache.updateRemote(1, launchDate: launched, epoch: before) { $0.next = 40 } == nil)
        #expect(cache.updateKept(epoch: before) { $0.keep(handle, pid: 1, launchDate: launched, window: 184) } == nil)
        #expect(cache.remoteState(1, launchDate: launched) == nil)
        #expect(cache.kept.entries.isEmpty)
    }
}
