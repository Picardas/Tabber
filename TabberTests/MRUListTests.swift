import Foundation
import Testing
@testable import Tabber

@Suite struct MRUListTests {
    @Test func seedKeepsTheFirstOfEachDuplicate() {
        #expect(MRUList(seed: [3, 1, 3, 2, 1]).pids == [3, 1, 2])
        #expect(MRUList().pids.isEmpty)
    }

    @Test func activatingMovesToTheFront() {
        var mru = MRUList(seed: [1, 2, 3])
        mru.activated(3)
        #expect(mru.pids == [3, 1, 2])
        mru.activated(3)
        #expect(mru.pids == [3, 1, 2])
        mru.activated(4)
        #expect(mru.pids == [4, 3, 1, 2])
    }

    @Test func appendingNewAppsKeepsTheKnownOnesInPlace() {
        var mru = MRUList(seed: [1, 2])
        mru.appendNew([7, 2, 8, 7, 1])
        #expect(mru.pids == [1, 2, 7, 8])
        mru.appendNew([8, 9, 7])
        #expect(mru.pids == [1, 2, 7, 8, 9])
        mru.activated(8)
        #expect(mru.pids == [8, 1, 2, 7, 9])
        mru.appendNew([])
        #expect(mru.pids == [8, 1, 2, 7, 9])
    }

    @Test func newAppsGoOldestLaunchedFirst() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var mru = MRUList(seed: [1])
        // Stacked newest on top (as background launches are), but listed in launch order.
        mru.appendNew([30, 20, 10], launchDates: [10: start, 20: start + 5, 30: start + 9])
        #expect(mru.pids == [1, 10, 20, 30])
        // Apps without a date follow those with one, in the given order.
        mru.appendNew([50, 40, 60], launchDates: [60: start + 20])
        #expect(mru.pids == [1, 10, 20, 30, 60, 50, 40])
        // Activating one still moves it to the front.
        mru.activated(30)
        #expect(mru.pids == [30, 1, 10, 20, 60, 50, 40])
    }

    @Test func removingDropsTheAppAndIgnoresUnknownOnes() {
        var mru = MRUList(seed: [1, 2, 3])
        mru.removed(2)
        #expect(mru.pids == [1, 3])
        mru.removed(42)
        #expect(mru.pids == [1, 3])
    }

    @Test func orderedSortsCandidatesOnly() {
        let mru = MRUList(seed: [4, 2, 9, 1])
        #expect(mru.ordered([1, 2, 3, 4]) == [4, 2, 1, 3])
        #expect(mru.ordered([]).isEmpty)
        #expect(MRUList().ordered([3, 1, 2]) == [3, 1, 2])
    }

    @Test func aReusedPIDStartsUnranked() {
        var mru = MRUList(seed: [1, 2, 3])
        mru.removed(1)
        #expect(mru.ordered([1, 2, 3]) == [2, 3, 1])
        mru.activated(1)
        #expect(mru.ordered([1, 2, 3]) == [1, 2, 3])
    }
}
