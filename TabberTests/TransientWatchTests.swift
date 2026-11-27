import CoreGraphics
import Foundation
import Testing
@testable import Tabber

@Suite struct TransientWatchTests {
    private let items: [SwitcherItemID] = [.window(9, 1), .window(5, 2609), .window(7, 3), .app(4)]

    @Test func theUntitledListedWindowsAreWatched() {
        #expect(TransientWatch.untitled(items, titles: [1: "Notes", 3: ""]) == [2609, 3])
        #expect(TransientWatch.untitled([.app(1), .app(2)], titles: [:]).isEmpty)
    }

    @Test func nothingIsWatchedWhenEveryWindowHasATitle() {
        var watch = TransientWatch(windows: TransientWatch.untitled(items, titles: [1: "A", 2609: "B", 3: "C"]))
        #expect(!watch.isWatching)
        #expect(watch.shouldPoll(at: 1, shown: true) == false)
    }

    // Nothing before the panel shows: the hold-back and the ⌘⇥ read are untouched.
    @Test func itPollsOnlyWhileThePanelShowsEveryHundredMilliseconds() {
        var watch = TransientWatch(windows: [2609])
        #expect(watch.shouldPoll(at: 0.05, shown: false) == false)
        #expect(watch.shouldPoll(at: 0.12, shown: true) == true)
        #expect(watch.shouldPoll(at: 0.17, shown: true) == false)
        #expect(watch.shouldPoll(at: 0.23, shown: true) == true)
    }

    @Test func itStopsAfterItsLifetime() {
        var watch = TransientWatch(windows: [2609])
        #expect(watch.shouldPoll(at: 1, shown: true) == true)
        #expect(watch.shouldPoll(at: 1 + TransientWatch.lifetime, shown: true) == true)
        #expect(watch.shouldPoll(at: 1.01 + TransientWatch.lifetime, shown: true) == false)
        #expect(!watch.isWatching)
    }

    @Test func aWatchedWindowGoneCallsForARead() {
        var watch = TransientWatch(windows: [2609, 3])
        #expect(watch.shouldRefresh(present: [2609, 3], at: 0.3) == false)
        #expect(watch.shouldRefresh(present: [3], at: 0.8) == true)
        #expect(watch.refreshes == 1)
    }

    @Test func afterAReadTheNewUntitledWindowsAreWatchedAndALostAppRechecked() {
        var watch = TransientWatch(windows: [2609])
        #expect(watch.shouldRefresh(present: [], at: 0.8) == true)
        // The real window not back yet: Safari has no item, so one more read 150 ms later.
        watch.refreshed(items: [.window(9, 1)], titles: [1: "Notes"], appsWithoutItems: true, at: 0.8)
        #expect(watch.isWatching)
        #expect(watch.shouldRefresh(present: [], at: 0.9) == false)
        #expect(watch.shouldRefresh(present: [], at: 0.96) == true)
        watch.refreshed(items: [.window(9, 1), .window(5, 2603)], titles: [1: "Notes", 2603: "Page"],
                        appsWithoutItems: false, at: 0.96)
        #expect(!watch.isWatching)
    }

    @Test func readsAreCapped() {
        var watch = TransientWatch(windows: [1])
        for _ in 0..<TransientWatch.maximumRefreshes {
            #expect(watch.shouldRefresh(present: [], at: 1) == true)
            watch.refreshed(items: [.window(5, 1)], titles: [:], appsWithoutItems: false, at: 1)
        }
        #expect(!watch.isWatching)
    }

    // When the session's one-shot tick should next come for the watch.
    @Test func thereIsNoNextPollBeforeTheShowOrWithNothingWatched() {
        #expect(TransientWatch(windows: [2609]).nextPoll(at: 0.05, shown: false) == nil)
        #expect(TransientWatch().nextPoll(at: 0.2, shown: true) == nil)
    }

    @Test func theFirstPollIsDueAtOnceThenEveryIntervalAtExactlyItsTime() {
        var watch = TransientWatch(windows: [2609])
        #expect(watch.nextPoll(at: 0.12, shown: true) == 0.12)
        #expect(watch.shouldPoll(at: 0.12, shown: true) == true)
        let next = watch.nextPoll(at: 0.13, shown: true)!
        #expect(abs(next - 0.22) < 1e-9)
        #expect(watch.shouldPoll(at: next - 0.001, shown: true) == false)
        #expect(watch.shouldPoll(at: next, shown: true) == true)
    }

    @Test func thereIsNoNextPollPastTheLifetime() {
        var watch = TransientWatch(windows: [2609])
        #expect(watch.shouldPoll(at: 1, shown: true) == true)
        var now = 1.0
        while let next = watch.nextPoll(at: now, shown: true) {
            now = next
            _ = watch.shouldPoll(at: now, shown: true)
        }
        #expect(now <= 1 + TransientWatch.lifetime)
        #expect(now > 1 + TransientWatch.lifetime - 2 * TransientWatch.interval)
    }
}
