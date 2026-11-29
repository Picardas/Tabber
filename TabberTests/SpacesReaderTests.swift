import CoreGraphics
import Foundation
import Dispatch
import Synchronization
import Testing
@testable import Tabber

private nonisolated let lists = SpaceSnapshot(current: [1], shown: [1: [5]], all: [1: [5, 6]])

/// A spaces read the test holds until it lets go.
private nonisolated final class Gate: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    let held = Mutex(false)

    func hold() {
        held.withLock { $0 = true }
        semaphore.wait()
    }

    func release() { semaphore.signal() }
}

private func queue() -> DispatchQueue { DispatchQueue(label: "SpacesReaderTests") }

@Suite struct SpacesReaderListsTests {
    @Test func aReadInTimeIsFresh() {
        let reader = SpacesReader(queue: queue(), lastGoodLifetime: .seconds(10), readLists: { lists })
        let result = reader.snapshot(budget: .seconds(5))
        #expect(result.status == .available)
        #expect(result.snapshot == lists)
    }

    @Test func theAgeOfTheLastGoodReadIsReported() {
        let reader = SpacesReader(queue: queue(), lastGoodLifetime: .seconds(10), readLists: { lists })
        #expect(reader.lastGoodAge == nil)
        #expect(reader.snapshot(budget: .seconds(5)).status == .available)
        let age = reader.lastGoodAge
        #expect(age != nil)
        #expect(age.map { $0 >= .zero && $0 < .seconds(5) } == true)
    }

    @Test func forgettingTheLastGoodReadResetsItsAge() {
        let reader = SpacesReader(queue: queue(), lastGoodLifetime: .seconds(10), readLists: { lists })
        _ = reader.snapshot(budget: .seconds(5))
        reader.forgetLastGood()
        #expect(reader.lastGoodAge == nil)
    }

    @Test func aFailedReadLeavesNoAge() {
        let reader = SpacesReader(queue: queue(), lastGoodLifetime: .seconds(10), readLists: { nil })
        _ = reader.snapshot(budget: .seconds(5))
        #expect(reader.lastGoodAge == nil)
    }

    @Test func aFailedReadIsNil() {
        let reader = SpacesReader(queue: queue(), lastGoodLifetime: .seconds(10), readLists: { nil })
        let result = reader.snapshot(budget: .seconds(5))
        #expect(result.status == .failedRead)
        #expect(result.snapshot == nil)
    }

    @Test func lateListsHandOverTheLastGoodReadMarkedStale() {
        let gate = Gate()
        let calls = Mutex(0)
        let reader = SpacesReader(queue: queue(), lastGoodLifetime: .seconds(10), readLists: {
            let call = calls.withLock { count in
                count += 1
                return count
            }
            if call == 2 { gate.hold() }
            return lists
        })
        #expect(reader.snapshot(budget: .seconds(5)).status == .available)
        let late = reader.snapshot(budget: .milliseconds(20))
        #expect(late.status == .overBudget)
        var stale = lists
        stale.isStale = true
        #expect(late.snapshot == stale)
        // Still running: the next read isn't piled on, and the last good one stands in again.
        let stuck = reader.snapshot(budget: .milliseconds(20))
        #expect(stuck.status == .stuck)
        #expect(stuck.snapshot == stale)
        gate.release()
    }

    @Test func nothingStandsInOnceForgotten() {
        let gate = Gate()
        let calls = Mutex(0)
        let reader = SpacesReader(queue: queue(), lastGoodLifetime: .seconds(10), readLists: {
            if calls.withLock({ count in
                count += 1
                return count
            }) == 2 { gate.hold() }
            return lists
        })
        _ = reader.snapshot(budget: .seconds(5))
        reader.forgetLastGood()
        let late = reader.snapshot(budget: .milliseconds(20))
        #expect(late.status == .overBudget)
        #expect(late.snapshot == nil)
        gate.release()
    }
}

// MARK: - The tags stage

private nonisolated let shownTags: UInt64 = 0x0300_0001_0048_2001
private nonisolated let minimizedTags: UInt64 = 0x1300_0001_0048_0001
private nonisolated let closedTags: UInt64 = 0x0300_0001_0048_0001
private nonisolated let hiddenTags: UInt64 = 0x0300_0081_0048_0001 // as the spike logged it
/// The closed window's tags without bit 32: unreadable.
private nonisolated let unreadableClosedTags: UInt64 = 0x0300_0000_0048_0001

/// Window 5 shown, 6 minimized, 7 closed (kept), 8 a hidden app's: the last three in the full list only.
private nonisolated let tagged = SpaceSnapshot(current: [1], shown: [1: [5]], all: [1: [5, 6, 7, 8]])

/// Injected batched reads: each window's answers in turn (the last repeats; a window with none, or
/// nil, isn't given), each query's status in turn (the last repeats), and the queries made.
private nonisolated final class FakeTags: Sendable {
    let answers: Mutex<[CGWindowID: [UInt64?]]>
    let statuses: Mutex<[WindowTags.Batch.Status]>
    let queries = Mutex<[[CGWindowID]]>([])
    let gate: Gate?

    init(_ answers: [CGWindowID: [UInt64?]], statuses: [WindowTags.Batch.Status] = [.read],
         holdingWith gate: Gate? = nil) {
        self.answers = Mutex(answers)
        self.statuses = Mutex(statuses)
        self.gate = gate
    }

    func read(_ ids: [CGWindowID], deadline: ContinuousClock.Instant) -> WindowTags.Batch {
        queries.withLock { $0.append(ids) }
        if let gate, !gate.held.withLock({ $0 }) { gate.hold() }
        let status = statuses.withLock { statuses in
            let first = statuses.first ?? .read
            if statuses.count > 1 { statuses.removeFirst() }
            return first
        }
        guard status == .read else { return WindowTags.Batch(status: status) }
        var tags: [CGWindowID: UInt64] = [:]
        answers.withLock { answers in
            for id in ids {
                guard var queue = answers[id], let first = queue.first else { continue }
                if queue.count > 1 { queue.removeFirst() }
                answers[id] = queue
                if let first { tags[id] = first }
            }
        }
        return WindowTags.Batch(status: .read, tags: tags)
    }
}

private func reader(lists: @escaping @Sendable () -> SpaceSnapshot? = { tagged }, tags: FakeTags,
                    gate: WindowTagsGate.Status = .available, wait: Duration = .seconds(2)) -> SpacesReader {
    SpacesReader(queue: queue(), lastGoodLifetime: .seconds(10), readLists: lists,
                 tags: SpacesReader.TagsReading(gate: { gate }, read: { tags.read($0, deadline: $1) },
                                                queue: DispatchQueue(label: "SpacesReaderTests.tags"), wait: wait))
}

private let everyTag: [CGWindowID: [UInt64?]] = [
    5: [shownTags], 6: [minimizedTags], 7: [closedTags], 8: [hiddenTags],
]

@Suite struct SpacesReaderTagsTests {
    // The "Show stages:" line's times: each stage that came back is timed, from the clocks it reads anyway.
    @Test func eachStageThatCameBackIsTimed() {
        let slow: @Sendable () -> SpaceSnapshot? = {
            Thread.sleep(forTimeInterval: 0.003)
            return tagged
        }
        let timed = reader(lists: slow, tags: FakeTags(everyTag)).snapshot(budget: .seconds(5), tagCandidates: [6, 7])
        #expect((timed.times.lists ?? .zero) >= .milliseconds(3))
        #expect(timed.times.tags != nil)
        // No tags asked for: the lists alone are timed.
        let listsOnly = reader(tags: FakeTags(everyTag)).snapshot(budget: .seconds(5))
        #expect(listsOnly.times.lists != nil && listsOnly.times.tags == nil)
    }

    @Test func theTagsOfFullListWindowsAndShownOnesAreRead() {
        let tags = FakeTags(everyTag)
        let result = reader(tags: tags).snapshot(budget: .seconds(5), tagCandidates: [5, 6, 7, 8, 99])
        #expect(result.status == .available)
        let snapshot = result.snapshot
        #expect(snapshot?.tagsStatus == .usable)
        #expect(snapshot?.tags == [5: shownTags, 6: minimizedTags, 7: closedTags, 8: hiddenTags])
        // Only the window the tags alone would call closed is read again.
        #expect(snapshot?.tagsReread == [7: closedTags])
        // One query for all of them, the full-list-only ones first, and a second for the re-read.
        #expect(tags.queries.withLock { $0 } == [[6, 7, 8, 5], [7]])
    }

    // A value without bit 32 (0 included) is unreadable: never a drop candidate, so never read again.
    @Test(arguments: [UInt64(0), unreadableClosedTags])
    func aWindowWithUnreadableTagsIsntReadAgain(value: UInt64) {
        let tags = FakeTags([5: [shownTags], 7: [value]])
        let snapshot = reader(tags: tags).snapshot(budget: .seconds(5), tagCandidates: [5, 7]).snapshot
        #expect(snapshot?.tagsStatus == .usable)
        #expect(snapshot?.tags == [5: shownTags, 7: value])
        #expect(snapshot?.tagsReread.isEmpty == true)
        #expect(tags.queries.withLock { $0 } == [[7, 5]])
    }

    @Test func aReReadThatDisagreesIsKeptAsRead() {
        let tags = FakeTags([5: [shownTags], 7: [closedTags, minimizedTags]])
        let snapshot = reader(tags: tags).snapshot(budget: .seconds(5), tagCandidates: [5, 7]).snapshot
        #expect(snapshot?.tags == [5: shownTags, 7: closedTags])
        #expect(snapshot?.tagsReread == [7: minimizedTags])
    }

    @Test func noCandidatesAskedForReadsNoTags() {
        let tags = FakeTags(everyTag)
        let snapshot = reader(tags: tags).snapshot(budget: .seconds(5)).snapshot
        #expect(snapshot?.tagsStatus == .notRead)
        #expect(snapshot?.tags.isEmpty == true)
        #expect(tags.queries.withLock { $0 }.isEmpty)
    }

    @Test func lateListsHandOverTheLastGoodReadWithoutTags() {
        let hold = Gate()
        let calls = Mutex(0)
        let tags = FakeTags(everyTag)
        let spaces = reader(lists: {
            if calls.withLock({ count in
                count += 1
                return count
            }) == 2 { hold.hold() }
            return tagged
        }, tags: tags)
        #expect(spaces.snapshot(budget: .seconds(5), tagCandidates: [6, 7]).snapshot?.tagsStatus == .usable)
        let late = spaces.snapshot(budget: .milliseconds(20), tagCandidates: [6, 7])
        #expect(late.status == .overBudget)
        #expect(late.snapshot?.isStale == true)
        #expect(late.snapshot?.tags.isEmpty == true)
        #expect(late.snapshot?.tagsStatus == .notRead)
        hold.release()
    }

    @Test func lateTagsGiveFreshListsWithoutTagsAndAreThrownAway() {
        let holdTags = Gate()
        let holdLists = Gate()
        let calls = Mutex(0)
        let tags = FakeTags(everyTag, holdingWith: holdTags)
        let spaces = reader(lists: {
            if calls.withLock({ count in
                count += 1
                return count
            }) == 2 { holdLists.hold() }
            return tagged
        }, tags: tags, wait: .milliseconds(5))
        let result = spaces.snapshot(budget: .seconds(5), tagCandidates: [6, 7])
        #expect(result.status == .available)
        #expect(result.snapshot?.isStale == false)
        #expect(result.snapshot?.tagsStatus == .late)
        #expect(result.snapshot?.tags.isEmpty == true)
        holdTags.release()
        // Once back, the late tags aren't kept: the last good read standing in next has none.
        let stale = spaces.snapshot(budget: .milliseconds(20), tagCandidates: [6, 7])
        #expect(stale.snapshot?.isStale == true)
        #expect(stale.snapshot?.tags.isEmpty == true)
        holdLists.release()
    }

    // A tags call that never comes back: the next ⌘⇥'s lists are fresh (the lists' flag is free),
    // its tags are "stuck", and no second call piles on.
    @Test func aStuckTagsCallLeavesTheNextListsFresh() {
        let hold = Gate()
        let tags = FakeTags(everyTag, holdingWith: hold)
        let spaces = reader(tags: tags, wait: .milliseconds(5))
        #expect(spaces.snapshot(budget: .seconds(5), tagCandidates: [6]).snapshot?.tagsStatus == .late)
        let next = spaces.snapshot(budget: .seconds(5), tagCandidates: [6])
        #expect(next.status == .available)
        #expect(next.snapshot?.isStale == false)
        #expect(next.snapshot?.tagsStatus == .stuck)
        #expect(tags.queries.withLock { $0 } == [[6]])
        hold.release()
    }

    // The shown sample gives way to the full-list-only windows, down to 8: 248 of them and 32 shown
    // make one query of 256. One more full-list-only window and none is made.
    @Test func theSampleIsTrimmedBeforeAQueryIsCapped() {
        let putAway = (1...300).map { CGWindowID($0) }
        let shownIDs = (1001...1032).map { CGWindowID($0) }
        let many = SpaceSnapshot(current: [1], shown: [1: Set(shownIDs)], all: [1: Set(putAway + shownIDs)])
        var answers = Dictionary(uniqueKeysWithValues: putAway.map { ($0, [UInt64?](arrayLiteral: closedTags)) })
        for id in shownIDs { answers[id] = [shownTags] }
        let fits = FakeTags(answers)
        let read = reader(lists: { many }, tags: fits).snapshot(budget: .seconds(5),
                                                               tagCandidates: Array(putAway.prefix(248)) + shownIDs)
        #expect(read.snapshot?.tagsStatus == .usable)
        // 248 and the frontmost 8 shown; then the 248 drop candidates read again.
        #expect(fits.queries.withLock { $0 } == [Array(putAway.prefix(248)) + shownIDs.prefix(8), Array(putAway.prefix(248))])
        let over = FakeTags(answers)
        let capped = reader(lists: { many }, tags: over).snapshot(budget: .seconds(5),
                                                                  tagCandidates: Array(putAway.prefix(249)) + shownIDs)
        #expect(capped.snapshot?.tagsStatus == .capped)
        #expect(capped.snapshot?.tags.isEmpty == true)
        #expect(over.queries.withLock { $0 }.isEmpty)
    }

    // Fewer full-list-only windows: the whole sample of 32.
    @Test func aSmallReadKeepsTheWholeSample() {
        let putAway = (1...10).map { CGWindowID($0) }
        let shownIDs = (1001...1040).map { CGWindowID($0) }
        let lists = SpaceSnapshot(current: [1], shown: [1: Set(shownIDs)], all: [1: Set(putAway + shownIDs)])
        let tags = FakeTags([:])
        _ = reader(lists: { lists }, tags: tags).snapshot(budget: .seconds(5), tagCandidates: putAway + shownIDs)
        #expect(tags.queries.withLock { $0.first?.count } == 42)
    }

    @Test func atMostThirtyTwoShownWindowsAreReadFrontmostFirst() {
        let shown = SpaceSnapshot(current: [1], shown: [1: Set((1...40).map { CGWindowID($0) })],
                                  all: [1: Set((1...40).map { CGWindowID($0) })])
        let tags = FakeTags([:])
        _ = reader(lists: { shown }, tags: tags).snapshot(budget: .seconds(5), tagCandidates: (1...40).map { CGWindowID($0) })
        #expect(tags.queries.withLock { $0 } == [(1...32).map { CGWindowID($0) }])
    }

    // A full-screen app's title-bar strip is told by its tags (bit 7): every candidate shown on a
    // full-screen space is read, beyond the 32 of the sample.
    @Test func windowsShownOnAFullScreenSpaceAreReadPastTheSample() {
        let shownIDs = (1...40).map { CGWindowID($0) }
        let lists = SpaceSnapshot(current: [1], shown: [1: Set(shownIDs), 3: [500, 501]],
                                  all: [1: Set(shownIDs), 3: [500, 501]], fullScreen: [3])
        let tags = FakeTags([:])
        _ = reader(lists: { lists }, tags: tags).snapshot(budget: .seconds(5), tagCandidates: shownIDs + [500, 501])
        #expect(tags.queries.withLock { $0 } == [Array(shownIDs.prefix(32)) + [500, 501]])
        // Ahead of the ordinary sample in the candidates' order too: still read once each.
        let first = FakeTags([:])
        _ = reader(lists: { lists }, tags: first).snapshot(budget: .seconds(5), tagCandidates: [501] + shownIDs + [500])
        #expect(first.queries.withLock { $0 } == [Array(shownIDs.prefix(32)) + [501, 500]])
    }

    // The cap of 256 still holds: full-screen windows take the sample's room, never more.
    @Test func fullScreenWindowsStayWithinTheCap() {
        let putAway = (1...240).map { CGWindowID($0) }
        let shownIDs = (1001...1032).map { CGWindowID($0) }
        let fullScreen = (2001...2020).map { CGWindowID($0) }
        let lists = SpaceSnapshot(current: [1], shown: [1: Set(shownIDs), 3: Set(fullScreen)],
                                  all: [1: Set(putAway + shownIDs), 3: Set(fullScreen)], fullScreen: [3])
        let tags = FakeTags([:])
        _ = reader(lists: { lists }, tags: tags).snapshot(budget: .seconds(5),
                                                          tagCandidates: putAway + shownIDs + fullScreen)
        let query = tags.queries.withLock { $0.first } ?? []
        #expect(query.count == 256)
        #expect(Array(query.prefix(240)) == putAway)
        // The 20 full-screen windows, then what's left of the sample: 16 − 20 → none.
        #expect(Set(query.suffix(16)).isSubset(of: Set(fullScreen)))
        #expect(!query.contains { shownIDs.contains($0) })
    }

    @Test func smallShownCandidatesAreReadOnlyOnCurrentDesktopWithinCapAndNeverReread() {
        let lists = SpaceSnapshot(current: [1], shown: [1: [5, 500], 2: [501]],
                                  all: [1: [5, 500, 502], 2: [501]])
        let tags = FakeTags([5: [shownTags], 500: [0x1_400c_2281], 501: [shownTags], 502: [closedTags], 503: [shownTags]])
        let result = reader(lists: { lists }, tags: tags).snapshot(
            budget: .seconds(5), tagCandidates: [5], smallShownCandidates: [500, 501, 502, 503, 500, 0])
        #expect(result.snapshot?.tagsStatus == .usable)
        #expect(tags.queries.withLock { $0 } == [[5, 500]])
        #expect(result.snapshot?.tagsReread.isEmpty == true)

        // Cap of 256 holds when small shown windows would push past it.
        let putAway = (1...240).map { CGWindowID($0) }
        let small = (3001...3025).map { CGWindowID($0) }
        let cappedLists = SpaceSnapshot(current: [1], shown: [1: Set(small)], all: [1: Set(putAway + small)])
        let capTags = FakeTags([:])
        _ = reader(lists: { cappedLists }, tags: capTags).snapshot(
            budget: .seconds(5), tagCandidates: putAway, smallShownCandidates: small)
        let capQuery = capTags.queries.withLock { $0.first } ?? []
        #expect(capQuery.count == 256)
        #expect(capQuery == putAway + Array(small.prefix(16)))
    }

    @Test func theGateStopsEveryCall() {
        for gate in [WindowTagsGate.Status.untestedMacOS, .disabled, .missingSymbol] {
            let tags = FakeTags(everyTag)
            let snapshot = reader(tags: tags, gate: gate).snapshot(budget: .seconds(5), tagCandidates: [6, 7]).snapshot
            #expect(snapshot?.tagsStatus == .gate)
            #expect(tags.queries.withLock { $0 }.isEmpty)
        }
    }

    // A symbol missing at the read is the gate's status; the lists are still fresh.
    @Test func aMissingSymbolIsTheGate() {
        let result = reader(tags: FakeTags(everyTag, statuses: [.missingSymbol]))
            .snapshot(budget: .seconds(5), tagCandidates: [6, 7])
        #expect(result.snapshot?.isStale == false)
        #expect(result.snapshot?.tagsStatus == .gate)
        #expect(result.snapshot?.tags.isEmpty == true)
    }

    // An iterator that runs past its deadline gives up: no tags this ⌘⇥.
    @Test func aLateIteratorIsLate() {
        let snapshot = reader(tags: FakeTags(everyTag, statuses: [.late]))
            .snapshot(budget: .seconds(5), tagCandidates: [6, 7]).snapshot
        #expect(snapshot?.tagsStatus == .late)
        #expect(snapshot?.tags.isEmpty == true)
    }

    @Test func aFailedQueryIsFailed() {
        let snapshot = reader(tags: FakeTags(everyTag, statuses: [.failed]))
            .snapshot(budget: .seconds(5), tagCandidates: [6, 7]).snapshot
        #expect(snapshot?.tagsStatus == .failed)
    }

    // What went wrong with the read (a type, by the name seen) reaches the caller for the log.
    @Test func aFailedQuerysNoteIsPassedOn() {
        let failing = SpacesReader(queue: queue(), lastGoodLifetime: .seconds(10), readLists: { tagged },
                                   tags: SpacesReader.TagsReading(
                                       gate: { .available },
                                       read: { _, _ in WindowTags.Batch(status: .failed, note: "expected a X, got a Y") },
                                       queue: DispatchQueue(label: "SpacesReaderTests.tags")))
        let result = failing.snapshot(budget: .seconds(5), tagCandidates: [6])
        #expect(result.snapshot?.tagsStatus == .failed)
        #expect(result.tagsNote == "expected a X, got a Y")
    }

    // The re-read query failing, late or missing the window: nothing was read twice, so nothing can be dropped.
    @Test func aFailedReReadLeavesNothingReadTwice() {
        for second in [WindowTags.Batch.Status.failed, .late, .missingSymbol] {
            let tags = FakeTags(everyTag, statuses: [.read, second])
            let snapshot = reader(tags: tags).snapshot(budget: .seconds(5), tagCandidates: [5, 6, 7]).snapshot
            #expect(snapshot?.tagsStatus == .usable)
            #expect(snapshot?.tags == [5: shownTags, 6: minimizedTags, 7: closedTags])
            #expect(snapshot?.tagsReread.isEmpty == true)
            #expect(tags.queries.withLock { $0 } == [[6, 7, 5], [7]])
        }
        let missing = FakeTags([5: [shownTags], 7: [closedTags, nil]])
        let snapshot = reader(tags: missing).snapshot(budget: .seconds(5), tagCandidates: [5, 7]).snapshot
        #expect(snapshot?.tags == [5: shownTags, 7: closedTags])
        #expect(snapshot?.tagsReread.isEmpty == true)
    }

    // Until a shown window of another app has read with bits 32 and 13 in this run, the tags aren't
    // verified: they can confirm but not drop, so nothing is read again. One verifying ⌘⇥ is enough
    // for the run (filtering is per process).
    @Test func tagsDropOnlyOnceTheRunIsVerified() {
        let tags = FakeTags([5: [shownTags], 6: [minimizedTags], 7: [closedTags]])
        let spaces = reader(tags: tags)
        let before = spaces.snapshot(budget: .seconds(5), tagCandidates: [6, 7]).snapshot
        #expect(before?.tagsStatus == .usable)
        #expect(before?.tagsVerified == false)
        #expect(before?.tagsReread.isEmpty == true)
        let verifying = spaces.snapshot(budget: .seconds(5), tagCandidates: [5, 7]).snapshot
        #expect(verifying?.tagsVerified == true)
        #expect(verifying?.tagsReread == [7: closedTags])
        let after = spaces.snapshot(budget: .seconds(5), tagCandidates: [6, 7]).snapshot
        #expect(after?.tagsVerified == true)
        #expect(after?.tagsReread == [7: closedTags])
        #expect(tags.queries.withLock { $0 } == [[6, 7], [7, 5], [7], [6, 7], [7]])
    }

    // Windows the iterator didn't give (gone since the lists) have no tags; one it gave unasked is ignored.
    @Test func onlyTheWindowsAskedForAndGivenHaveTags() {
        let tags = FakeTags([6: [minimizedTags], 7: [nil]])
        let snapshot = reader(tags: tags).snapshot(budget: .seconds(5), tagCandidates: [6, 7]).snapshot
        #expect(snapshot?.tags == [6: minimizedTags])
        #expect(snapshot?.tagsReread.isEmpty == true)
    }

    @Test func aFailedSanityCheckTurnsTagsOffForTheRun() {
        let tags = FakeTags(everyTag)
        let spaces = reader(tags: tags)
        spaces.turnTagsOff(.sanity)
        #expect(spaces.snapshot(budget: .seconds(5), tagCandidates: [6]).snapshot?.tagsStatus == .sanity)
        #expect(tags.queries.withLock { $0 }.isEmpty)
    }

    // Every value 0, as the per-window call reads other apps' windows without Screen Recording: no shown
    // window reads as ordered in, so this ⌘⇥ is filtered and goes without tags. The reader doesn't latch
    // it: the caller counts it (`WindowTagsCheck.Tally`), and two in a row turn the tags off.
    @Test func allZerosAreFilteredForThatCommandTab() {
        let zeros: [CGWindowID: [UInt64?]] = [5: [0, shownTags], 6: [0, minimizedTags], 7: [0, closedTags], 8: [0, hiddenTags]]
        let tags = FakeTags(zeros)
        let spaces = reader(tags: tags)
        let first = spaces.snapshot(budget: .seconds(5), tagCandidates: [5, 6, 7, 8])
        #expect(first.snapshot?.tagsStatus == .filtered)
        #expect(first.snapshot?.tags.isEmpty == true)
        #expect(first.snapshot?.tagsVerified == false)
        #expect(first.tagsCounts == WindowTags.Counts(read: 4, readable: 0, shownOrderedIn: 0))
        #expect(spaces.tagsOffReason == nil)
        // Clean the next time: usable, and verified.
        let next = spaces.snapshot(budget: .seconds(5), tagCandidates: [5, 6, 7, 8]).snapshot
        #expect(next?.tagsStatus == .usable)
        #expect(next?.tagsVerified == true)
        // Once the caller turns them off (two in a row), no more queries.
        spaces.turnTagsOff(.filtered)
        #expect(spaces.snapshot(budget: .seconds(5), tagCandidates: [5, 6]).snapshot?.tagsStatus == .filtered)
        #expect(tags.queries.withLock { $0.count } == 3)
    }

    // Shown windows read with bit 13 but without bit 32 don't count as ordered in either.
    @Test func shownWindowsWithoutBit32AreFiltered() {
        let tags = FakeTags([5: [0x2001], 7: [closedTags]])
        #expect(reader(tags: tags).snapshot(budget: .seconds(5), tagCandidates: [5, 7]).snapshot?.tagsStatus == .filtered)
    }

    // No shown window of another app in the sample (or none given): no verdict from the filtered check.
    @Test func noShownWindowReadIsNoVerdict() {
        let onlyPutAway = reader(tags: FakeTags(everyTag)).snapshot(budget: .seconds(5), tagCandidates: [6, 7])
        #expect(onlyPutAway.snapshot?.tagsStatus == .usable)
        let shownGone = reader(tags: FakeTags([5: [nil], 6: [minimizedTags]]))
            .snapshot(budget: .seconds(5), tagCandidates: [5, 6])
        #expect(shownGone.snapshot?.tagsStatus == .usable)
    }

    // Every value read unreadable: never "usable", and the lists' verdicts stand. It isn't latched.
    @Test func allUnreadableValuesAreNeverUsable() {
        let tags = FakeTags([6: [0], 7: [unreadableClosedTags]])
        let spaces = reader(tags: tags)
        let result = spaces.snapshot(budget: .seconds(5), tagCandidates: [6, 7])
        #expect(result.snapshot?.tagsStatus == .unreadable)
        #expect(result.snapshot?.tags.isEmpty == true)
        #expect(result.tagsCounts == WindowTags.Counts(read: 2, readable: 0, shownOrderedIn: 0))
        #expect(spaces.tagsOffReason == nil)
        #expect(spaces.snapshot(budget: .seconds(5), tagCandidates: [6, 7]).snapshot?.tagsStatus == .unreadable)
        #expect(tags.queries.withLock { $0.count } == 2)
    }

    @Test func aUsableReadIsCounted() {
        let result = reader(tags: FakeTags(everyTag)).snapshot(budget: .seconds(5), tagCandidates: [5, 6, 7, 8])
        #expect(result.tagsCounts == WindowTags.Counts(read: 4, readable: 4, shownOrderedIn: 1))
        #expect(result.tagsCounts?.line == "Window tags: 4 read, 4 with bit 32, 1 shown with bit 13")
        #expect(result.tagsNote == nil)
        #expect(result.snapshot?.tagsVerified == true)
    }

    // No candidate the lists have: nothing read, so nothing vouched for.
    @Test func noWindowToReadIsNotRead() {
        let tags = FakeTags(everyTag)
        #expect(reader(tags: tags).snapshot(budget: .seconds(5), tagCandidates: [99]).snapshot?.tagsStatus == .notRead)
        #expect(tags.queries.withLock { $0 }.isEmpty)
    }

    @Test func everyCallFailingIsFailed() {
        let snapshot = reader(tags: FakeTags([:])).snapshot(budget: .seconds(5), tagCandidates: [6, 7]).snapshot
        #expect(snapshot?.tagsStatus == .failed)
    }
}

@Suite struct WindowTagsTests {
    // Bit 32 was set in every real window measured; without it (0 included) a value is unreadable.
    @Test func onlyValuesWithBit32AreReadable() {
        for tags in [shownTags, minimizedTags, closedTags, hiddenTags] { #expect(WindowTags.isReadable(tags)) }
        for tags in [UInt64(0), unreadableClosedTags, 0x0000_2000_0009_0040] { #expect(!WindowTags.isReadable(tags)) }
        #expect(WindowTags.readsOrderedIn(shownTags))
        #expect(!WindowTags.readsOrderedIn(0x2001))
        #expect(!WindowTags.readsOrderedIn(closedTags))
    }
}

@Suite struct WindowTagsGateTests {
    @Test func onlyCheckedMajorsReadTags() {
        #expect(WindowTagsGate.isSupported(osMajor: 27))
        #expect(!WindowTagsGate.isSupported(osMajor: 28))
    }

    @Test func theGateTheKillSwitchAndTheSymbolEachTurnItOff() {
        #expect(WindowTagsGate.status(osMajor: 27, isDisabled: false, hasSymbol: true) == .available)
        #expect(WindowTagsGate.status(osMajor: 28, isDisabled: false, hasSymbol: true) == .untestedMacOS)
        #expect(WindowTagsGate.status(osMajor: 27, isDisabled: true, hasSymbol: true) == .disabled)
        #expect(WindowTagsGate.status(osMajor: 27, isDisabled: false, hasSymbol: false) == .missingSymbol)
    }

    @Test func theKillSwitchComesFirstEvenOnAnUntestedMacOS() {
        #expect(WindowTagsGate.status(osMajor: 28, isDisabled: true, hasSymbol: false) == .disabled)
        #expect(WindowTagsGate.status(osMajor: 28, isDisabled: false, hasSymbol: false) == .untestedMacOS)
    }

    @Test func theSymbolsAreLookedUpOnlyPastTheKillSwitchAndTheGate() {
        var asked = 0
        func lookUp() -> Bool {
            asked += 1
            return true
        }
        // Called outside `#expect`, which evaluates a call's arguments itself to show them.
        let untested = WindowTagsGate.status(osMajor: 28, isDisabled: false, hasSymbol: lookUp())
        let disabled = WindowTagsGate.status(osMajor: 27, isDisabled: true, hasSymbol: lookUp())
        #expect(untested == .untestedMacOS)
        #expect(disabled == .disabled)
        #expect(asked == 0)
        let available = WindowTagsGate.status(osMajor: 27, isDisabled: false, hasSymbol: lookUp())
        #expect(available == .available)
        #expect(asked == 1)
    }
}
