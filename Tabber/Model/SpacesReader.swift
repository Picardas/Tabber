import CoreGraphics
import Dispatch
import Foundation
import Synchronization

/// Runs `WindowSpaces` reads off the caller's thread in two stages so slow tags never stall lists:
/// 1. **Lists** (`queue`, serialized via `inFlight`): cached on completion; late callers receive the last
///    good snapshot (`lastGoodLifetime`) marked stale without tags.
/// 2. **Tags** (`tagsReading.queue`, serialized via `tagsInFlight`): batched query for full-list-only,
///    full-screen-shown, and sampled shown windows within `cap`, followed by a re-read of drop candidates.
///    Late tags are discarded; stuck reads return fresh lists without tags.
nonisolated final class SpacesReader: Sendable {
    /// How a snapshot's lists went.
    enum ListsStatus: String, Sendable {
        case available, failedRead, overBudget
        /// A read is still running (a slow one, or the read-ahead): the last good one stands in.
        case stuck
    }

    /// The two stages, for the signposts.
    enum Stage: Sendable {
        case lists, tags
    }

    /// Stage 2's calls and limits.
    struct TagsReading: Sendable {
        /// The kill switch, the gate and the symbols (`WindowTagsGate`), checked at each read.
        var gate: @Sendable () -> WindowTagsGate.Status
        /// One batched read: these windows' tags, given up at the deadline (`WindowTags.batchRead`).
        var read: @Sendable ([CGWindowID], ContinuousClock.Instant) -> WindowTags.Batch
        /// The tags' own serial queue.
        var queue: DispatchQueue
        /// How long after the lists the caller waits for the tags.
        var wait: Duration = .milliseconds(5)
        /// The most windows in one query (the re-read's are some of the first's); more would be
        /// needed, none is made. A query costs one round trip whatever its size (about 55 µs for 31
        /// windows on 27.2.1), so this bounds the array and the iteration, not the calls: Windows
        /// mode's own cap is 256 windows.
        var cap = 256
        /// How many shown windows are read for the sanity checks, the frontmost first.
        var shownSample = 32
        /// How many of them are always kept: the sample is trimmed to make room for the full-list-only
        /// windows, down to this; more full-list-only windows than `cap` less this, and none is read.
        var minimumSample = 8
    }

    /// How long each stage of a snapshot's own read took, from clocks the stages read anyway:
    /// nil for a stage that didn't come back in time for the caller (or didn't run).
    struct StageTimes: Sendable, Equatable {
        var lists: Duration?
        var tags: Duration?
    }

    /// What one snapshot gives.
    struct Result: Sendable {
        var snapshot: SpaceSnapshot?
        var status: ListsStatus
        /// What went wrong with this read itself (a result's type, by the name seen), for the log.
        var tagsNote: String?
        /// What this ⌘⇥'s tags read gave, when it came back in time; for the log.
        var tagsCounts: WindowTags.Counts?
        /// The stages' times, for the "Show stages:" line (`ShowStages`).
        var times = StageTimes()
    }

    private let readLists: @Sendable () -> SpaceSnapshot?
    private let tagsReading: TagsReading?
    private let measure: @Sendable (Stage, () -> Void) -> Void
    /// The lists' reads, one at a time.
    private let queue: DispatchQueue
    /// A lists read is running on `queue`.
    private let inFlight = Mutex(false)
    /// A tags stage is running on `tagsReading.queue`.
    private let tagsInFlight = Mutex(false)
    /// Set when the tags are off for the rest of the run (filtered, or a failed sanity check).
    private let tagsOff = Mutex<WindowTags.Status?>(nil)
    /// Set once a read's sampled shown window of another app reads bits 32 and 13: the window server
    /// isn't filtering this process's tags (`SpaceSnapshot.tagsVerified`).
    private let verified = Mutex(false)
    /// The last good lists and when they came back, aged on the suspending clock: time asleep
    /// doesn't count. Never with tags.
    private let lastGood = Mutex<(snapshot: SpaceSnapshot, at: SuspendingClock.Instant)?>(nil)
    /// How long good lists stand in for late ones, so one slow read (after wake, say)
    /// doesn't change what's listed from one ⌘⇥ to the next.
    let lastGoodLifetime: Duration

    init(queue: DispatchQueue, lastGoodLifetime: Duration, readLists: @escaping @Sendable () -> SpaceSnapshot?,
         tags: TagsReading? = nil, measure: @escaping @Sendable (Stage, () -> Void) -> Void = { $1() }) {
        self.queue = queue
        self.lastGoodLifetime = lastGoodLifetime
        self.readLists = readLists
        self.tagsReading = tags
        self.measure = measure
    }

    /// Call when the active desktop changes: the last read no longer says which is current.
    func forgetLastGood() {
        lastGood.withLock { $0 = nil }
    }

    /// How long ago the last good lists came back, on the suspending clock (time asleep doesn't
    /// count); nil with none yet, after `forgetLastGood` (a desktop change since) or once one too old
    /// to stand in was dropped. Used by read-ahead to decide whether to skip a read just made.
    var lastGoodAge: Duration? {
        lastGood.withLock { stored in stored.map { SuspendingClock.now - $0.at } }
    }

    /// Turns the tags off for the rest of the run (filtered, or a failed sanity check, `WindowTagsCheck`).
    func turnTagsOff(_ reason: WindowTags.Status) {
        tagsOff.withLock { $0 = $0 ?? reason }
    }

    /// Why the tags are off for the run, if they are.
    var tagsOffReason: WindowTags.Status? { tagsOff.withLock { $0 } }

    /// The last good read, marked stale, if it's recent enough to stand in. One too
    /// old is dropped, so it isn't held until the next desktop change.
    private func recentLastGood() -> SpaceSnapshot? {
        lastGood.withLock { stored in
            guard let last = stored else { return nil }
            guard SuspendingClock.now - last.at < lastGoodLifetime else {
                stored = nil
                return nil
            }
            var snapshot = last.snapshot
            snapshot.isStale = true
            return snapshot
        }
    }

    /// One snapshot's shared state between the caller and the stages.
    private final class Call: Sendable {
        let lists = Mutex<SpaceSnapshot?>(nil)
        let listsAt = Mutex<ContinuousClock.Instant?>(nil)
        let listsTime = Mutex<Duration?>(nil)
        let tags = Mutex<TagsOutcome?>(nil)
        /// The caller stopped waiting: nothing more is started for it, and what comes back is dropped.
        let abandoned = Mutex(false)
        let listsDone = DispatchSemaphore(value: 0)
        let tagsDone = DispatchSemaphore(value: 0)
    }

    /// What stage 2 found.
    private struct TagsOutcome: Sendable {
        var status: WindowTags.Status
        var tags: [CGWindowID: UInt64] = [:]
        var reread: [CGWindowID: UInt64] = [:]
        var note: String?
        var counts: WindowTags.Counts?
        var verified = false
        /// How long the stage ran; nil when it was never started.
        var time: Duration?
    }

    /// The spaces now; the caller waits at most `budget`. `tagCandidates` are the windows whose
    /// tags may be wanted (user windows, front to back); nil reads none. The snapshot is nil
    /// with `.failedRead`, or when nothing recent stands in for a late or stuck read.
    func snapshot(budget: Duration, tagCandidates: [CGWindowID]? = nil,
                  smallShownCandidates: [CGWindowID] = []) -> Result {
        let deadline = ContinuousClock.now + budget
        // One read at a time: a stuck one isn't piled on.
        guard inFlight.withLock({ busy in
            if busy { return false }
            busy = true
            return true
        }) else { return Result(snapshot: recentLastGood(), status: .stuck) }

        let call = Call()
        queue.async { [self] in
            var read: SpaceSnapshot?
            let began = ContinuousClock.now
            measure(.lists) { read = readLists() }
            let done = ContinuousClock.now
            call.lists.withLock { $0 = read }
            if let read { lastGood.withLock { $0 = (read, SuspendingClock.now) } }
            inFlight.withLock { $0 = false }
            call.listsTime.withLock { $0 = done - began }
            call.listsAt.withLock { $0 = done }
            call.listsDone.signal()
            guard let read, let tagCandidates, !call.abandoned.withLock({ $0 }) else { return }
            startTags(read, candidates: tagCandidates, smallShownCandidates: smallShownCandidates, deadline: deadline,
                      call: call)
        }
        guard call.listsDone.wait(timeout: .now() + budget.dispatchInterval) == .success else {
            call.abandoned.withLock { $0 = true }
            return Result(snapshot: recentLastGood(), status: .overBudget)
        }
        guard var snapshot = call.lists.withLock({ $0 }) else { return Result(snapshot: nil, status: .failedRead) }
        let listsTime = call.listsTime.withLock { $0 }
        guard tagCandidates != nil, let tagsReading else {
            return Result(snapshot: snapshot, status: .available, times: StageTimes(lists: listsTime))
        }
        let listsAt = call.listsAt.withLock { $0 } ?? .now
        let tagsDeadline = min(deadline, listsAt + tagsReading.wait)
        let left = max(tagsDeadline - .now, .zero)
        guard call.tagsDone.wait(timeout: .now() + left.dispatchInterval) == .success,
              let outcome = call.tags.withLock({ $0 })
        else {
            // Thrown away when it comes back: never cached.
            call.abandoned.withLock { $0 = true }
            snapshot.tagsStatus = .late
            return Result(snapshot: snapshot, status: .available, times: StageTimes(lists: listsTime))
        }
        snapshot.tagsStatus = outcome.status
        if outcome.status == .usable {
            snapshot.tags = outcome.tags
            snapshot.tagsReread = outcome.reread
            snapshot.tagsVerified = outcome.verified
        }
        return Result(snapshot: snapshot, status: .available, tagsNote: outcome.note, tagsCounts: outcome.counts,
                      times: StageTimes(lists: listsTime, tags: outcome.time))
    }

    /// Stage 1's hand-over: queues stage 2 unless the gate, a run-long failure or a stuck
    /// earlier call says no, in which case the caller hears so at once.
    private func startTags(_ lists: SpaceSnapshot, candidates: [CGWindowID], smallShownCandidates: [CGWindowID],
                           deadline: ContinuousClock.Instant, call: Call) {
        guard let tagsReading else { return }
        @Sendable func finish(_ outcome: TagsOutcome) {
            call.tags.withLock { $0 = outcome }
            call.tagsDone.signal()
        }
        guard tagsReading.gate() == .available else { return finish(TagsOutcome(status: .gate)) }
        if let off = tagsOff.withLock({ $0 }) { return finish(TagsOutcome(status: off)) }
        guard tagsInFlight.withLock({ busy in
            if busy { return false }
            busy = true
            return true
        }) else { return finish(TagsOutcome(status: .stuck)) }
        let listsAt = call.listsAt.withLock { $0 } ?? .now
        let stageDeadline = min(deadline, listsAt + tagsReading.wait)
        tagsReading.queue.async { [self] in
            var outcome = TagsOutcome(status: .late)
            let began = ContinuousClock.now
            measure(.tags) {
                outcome = readTags(lists, candidates: candidates, smallShownCandidates: smallShownCandidates,
                                   deadline: stageDeadline, call: call)
            }
            outcome.time = .now - began
            tagsInFlight.withLock { $0 = false }
            finish(outcome)
        }
    }

    /// Stage 2: the candidates' tags in one query, then a second query for the ones the tags alone
    /// would drop. Two queries, not one result iterated twice: the result is a copy taken at the
    /// query (a second iterator over it gives the same values), so only a second query is a second
    /// read of the window server.
    private func readTags(_ lists: SpaceSnapshot, candidates: [CGWindowID], smallShownCandidates: [CGWindowID],
                          deadline: ContinuousClock.Instant, call: Call) -> TagsOutcome {
        guard let tagsReading else { return TagsOutcome(status: .gate) }
        let shown = lists.shown.values.reduce(into: Set<CGWindowID>()) { $0.formUnion($1) }
        let listed = lists.all.values.reduce(into: Set<CGWindowID>()) { $0.formUnion($1) }
        var seen = Set<CGWindowID>()
        let unique = candidates.filter { $0 != 0 && seen.insert($0).inserted }
        let fullListOnly = unique.filter { listed.contains($0) && !shown.contains($0) }
        guard fullListOnly.count <= tagsReading.cap - tagsReading.minimumSample else {
            return TagsOutcome(status: .capped)
        }
        // The windows shown on a full-screen space are always read (a full-screen app's title-bar strip
        // has bit 7, `WindowClassifier`), beyond the sample, as far as the cap allows.
        let onFullScreen = lists.shown.filter { lists.fullScreen.contains($0.key) }.values
            .reduce(into: Set<CGWindowID>()) { $0.formUnion($1) }
        let fullScreenShown = Array(unique.filter { onFullScreen.contains($0) }.prefix(tagsReading.cap - fullListOnly.count))
        let onCurrent = lists.shown.filter { lists.current.contains($0.key) }.values
            .reduce(into: Set<CGWindowID>()) { $0.formUnion($1) }
        var seenSmall = Set(fullListOnly + fullScreenShown)
        let smallRoom = max(tagsReading.cap - fullListOnly.count - fullScreenShown.count, 0)
        let smallShown = Array(smallShownCandidates.filter {
            $0 != 0 && onCurrent.contains($0) && seenSmall.insert($0).inserted
        }.prefix(smallRoom))
        let alwaysRead = Set(fullScreenShown).union(smallShown)
        // The sample gives way to the full-list-only windows, down to `minimumSample`.
        let room = max(min(tagsReading.shownSample, tagsReading.cap - fullListOnly.count - alwaysRead.count), 0)
        let sample = Array(unique.filter { shown.contains($0) && !alwaysRead.contains($0) }.prefix(room))
            + fullScreenShown + smallShown
        let ids = fullListOnly + sample
        // Nothing to read: nothing is vouched for.
        guard !ids.isEmpty else { return TagsOutcome(status: .notRead) }
        func isLate() -> Bool { ContinuousClock.now >= deadline || call.abandoned.withLock { $0 } }
        guard !isLate() else { return TagsOutcome(status: .late) }
        let first = tagsReading.read(ids, deadline)
        if let failure = Self.status(of: first.status) { return TagsOutcome(status: failure, note: first.note) }
        let asked = Set(ids)
        let tags = first.tags.filter { asked.contains($0.key) }
        guard !tags.isEmpty else { return TagsOutcome(status: .failed) }
        let shownRead = sample.compactMap { tags[$0] }
        let counts = WindowTags.Counts(read: tags.count, readable: tags.values.count(where: WindowTags.isReadable),
                                       shownOrderedIn: shownRead.count(where: WindowTags.readsOrderedIn))
        // The sample is other apps' shown windows (never Tabber's own): one at least reads as ordered
        // in, or the window server is filtering the tags. A window gone since the lists isn't given
        // at all, so it can't make this happen alone. With no shown window read, there's no verdict.
        // Filtered goes without tags this ⌘⇥; the caller counts it (`WindowTagsCheck.Tally`): two in a
        // row turn the tags off for the run, as a ⌘W between the lists and the tags can trip it once.
        if !shownRead.isEmpty, counts.shownOrderedIn == 0 { return TagsOutcome(status: .filtered, counts: counts) }
        // One shown window reading as ordered in verifies the run's tags: filtering is per process.
        let isVerified = verified.withLock { verified in
            if counts.shownOrderedIn > 0 { verified = true }
            return verified
        }
        guard counts.readable > 0 else { return TagsOutcome(status: .unreadable, counts: counts) }
        var outcome = TagsOutcome(status: .usable, tags: tags, counts: counts, verified: isVerified)
        // Unverified tags never drop a window, so nothing is read again.
        guard isVerified else { return outcome }
        // A window the tags alone would call closed is read again: one mid-transition may differ.
        // An unreadable value (no bit 32) is never a drop candidate.
        let drops = fullListOnly.filter { id in
            guard let tags = tags[id], WindowTags.isReadable(tags) else { return false }
            return !WindowTags.has(WindowTags.minimized, in: tags) && !WindowTags.has(WindowTags.hiddenApp, in: tags)
        }
        // Past the deadline, or with the second query failing, nothing is re-read, so nothing is dropped.
        guard !drops.isEmpty, !isLate() else { return outcome }
        let second = tagsReading.read(drops, deadline)
        if second.status == .read {
            let dropSet = Set(drops)
            outcome.reread = second.tags.filter { dropSet.contains($0.key) }
        }
        return outcome
    }

    /// The stage's status for a batched read that didn't run to its end; nil for one that did.
    private static func status(of batch: WindowTags.Batch.Status) -> WindowTags.Status? {
        switch batch {
        case .read: nil
        case .late: .late
        case .failed: .failed
        case .missingSymbol: .gate
        }
    }
}
