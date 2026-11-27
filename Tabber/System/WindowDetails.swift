import AppKit
import ApplicationServices
import CoreGraphics
import Dispatch
import Foundation
import os
import Synchronization

/// Opt-in Accessibility window reader/actor: reads titles (Windows mode only), minimized state,
/// and frames, and raises, unminimizes, or closes (`W`) individual windows. Does nothing without permission.
///
/// Concurrent reads run up to `maximumConcurrentReads` (MRU first) within `perAppTimeout`/`budget`;
/// late apps fall back to `WindowDetailsCache` (<=60 s) and retry in background, while unresponsive apps
/// are skipped for `skipInterval` (permission refusals are never skipped). `warm(pids:titles:)` reads ahead
/// off the `⌘⇥` path, `KeptElements` retains `AXUIElement`s (never titles) for windows moving to other
/// spaces, and `RemoteWindowScan` sweeps for unseen windows under `scanAbandon`. Values are type-checked;
/// titles are never logged and `reset()` purges all cached data.
///
/// Concurrency invariant: a kept element can be used by a read and by `find` at once (`W`, raise, or
/// unminimize on another queue). Each sets the element's messaging timeout just before its calls, so
/// one may run with the other's timeout (benign: reads check their deadline before every call and callers
/// wait at most `budget`). AX calls are never made under the cache's lock.
nonisolated enum WindowDetails {
    /// Each Accessibility call's messaging timeout at ⌘⇥.
    static let perAppTimeout: Duration = .milliseconds(50)
    /// How long ⌘⇥ waits for the whole read.
    static let budget: Duration = .milliseconds(80)
    /// One app's read stops here even when it keeps answering, slowly.
    static let readDeadline: Duration = .milliseconds(80)
    /// How long an app that didn't answer even the relaxed read is left out.
    static let skipInterval: Duration = .seconds(30)
    /// Reading ahead and acting on a window: off the ⌘⇥ path, so they can wait longer.
    static let relaxedTimeout: Duration = .milliseconds(500)
    static let relaxedDeadline: Duration = .milliseconds(1500)
    /// At most this many apps read at once at ⌘⇥, and this many reading ahead: never a
    /// thread per app, nor every app woken together.
    static let maximumConcurrentReads = 6
    static let maximumConcurrentWarmReads = 2
    /// The most of a title kept, in Unicode scalars (`TextSanitizer.line`).
    static let titleLimit = 256
    /// More windows than an app sensibly has; the rest are ignored.
    static let maximumWindows = 128

    private static let log = Logger(category: "WindowDetails")
    /// ⌘⇥'s reads, several apps at once. Each work item drains its own autorelease pool:
    /// Accessibility's bridged values don't pile up in a worker thread's pool between reads.
    private static let queue = DispatchQueue(label: "com.picardas.Tabber.WindowDetails", qos: .userInteractive,
                                             attributes: .concurrent, autoreleaseFrequency: .workItem)
    /// Reading ahead isn't waited on, so it runs at a lower priority.
    private static let warmQueue = DispatchQueue(label: "com.picardas.Tabber.WindowDetails.warm", qos: .utility,
                                                 attributes: .concurrent, autoreleaseFrequency: .workItem)
    /// ⌘⇥'s reads started ahead of their caller's wait (`startRead`).
    private static let startQueue = DispatchQueue(label: "com.picardas.Tabber.WindowDetails.start",
                                                  qos: .userInteractive, autoreleaseFrequency: .workItem)
    /// W's presses, concurrent so a hung app doesn't block closing another app's window.
    private static let closeQueue = DispatchQueue(label: "com.picardas.Tabber.WindowDetails.close",
                                                  qos: .userInitiated, attributes: .concurrent,
                                                  autoreleaseFrequency: .workItem)
    /// Bumped when a session begins (`setCloseGeneration`): a close still queued from an earlier one is dropped.
    private static let closeGeneration = Atomic<Int>(0)
    /// Reading ahead skips apps read more recently than this. In seconds, as the cache's
    /// entries are dated (`WindowDetailsCache`).
    static let warmAfter: TimeInterval = 20
    /// Apps that timed out even with the relaxed timeouts, and until when they're left out; and apps
    /// whose last read is still running, which aren't asked again until it ends (`DetailsClaims`).
    private static let claims = Mutex(DetailsClaims())
    /// Apps a remote sweep's pass is running for (not in flight: ⌘⇥ reads them meanwhile).
    private static let scanning = Mutex<Set<pid_t>>([])
    /// Bumped by every ⌘⇥ read: a pass checks it before each call and stops when it changes,
    /// so sweeps never compete with ⌘⇥ for an app's attention.
    private static let scanAbandon = Atomic<Int>(0)
    /// Each app's last good read (`WindowDetailsCache`).
    private static let cache = Mutex(WindowDetailsCache())
    /// Apps waiting to be read ahead; how many read-ahead workers are running; and how the
    /// reads went since they started.
    private static let warmPool = Mutex(WarmPool<WarmRequest>(maximumWorkers: maximumConcurrentWarmReads))

    /// An app waiting to be read ahead: which launch of it, whether titles are wanted, and the
    /// cache epoch it was asked for in. With `sweepPasses` above 0 it's a remote sweep's pass
    /// instead, with that many passes left for this read-ahead.
    private struct WarmRequest: WarmPoolRequest {
        var pid: pid_t
        var launchDate: Date?
        var titles: Bool
        var epoch: Int
        var sweepPasses = 0

        var isSweep: Bool { sweepPasses > 0 }
    }
    /// Whether a purge of the cache is waiting on `warmQueue`; at most one is.
    private static let purgeArmed = Mutex(false)
    /// The purge runs this long after the oldest entry expires, so one run can take several.
    /// In seconds, for the wall-clock purge timer (`armPurge`).
    static let purgeLeeway: TimeInterval = 5
    /// Whether Accessibility is granted but not working (e.g. a stale TCC grant),
    /// logged once per launch and shown in Settings while it looks stale.
    private static let health = Mutex(AccessibilityHealth())
    /// Posted on the main thread when `isStale` changes.
    static let staleDidChange = Notification.Name("com.picardas.Tabber.WindowDetails.staleDidChange")

    /// How one app's read went, with the Accessibility error behind a miss when a call reported one.
    private enum Outcome {
        case read([AccessibilityWindow])
        /// It didn't answer in time (stopped or busy): skip it for a while.
        case timedOut(AXError?)
        /// The app answered with an error, or something wasn't as expected.
        case failed(AXError?)
        /// macOS refused the read (`AccessibilityHealth.Failure.denied`): the permission's
        /// doing, not the app's, so the app is never skipped for it.
        case denied(AXError)

        /// The Accessibility error behind a miss, if a call reported one.
        var error: AXError? {
            switch self {
            case .read: nil
            case let .timedOut(error), let .failed(error): error
            case let .denied(error): error
            }
        }

        var isRead: Bool {
            if case .read = self { true } else { false }
        }

        var isDenied: Bool {
            if case .denied = self { true } else { false }
        }

        /// What's kept after it (`DetailsOutcome.record`).
        var kind: DetailsOutcome {
            switch self {
            case .read: .read
            case .timedOut: .timedOut
            case .failed: .failed
            case .denied: .denied
            }
        }
    }

    /// Whether Tabber has the Accessibility permission now; never prompts. A change since
    /// the last look forgets the skips and the stale state (`AccessibilityHealth.noteTrust`).
    /// The first look and every change are logged at info, "Accessibility: trusted" or
    /// "Accessibility: not trusted", nothing more.
    static var isTrusted: Bool {
        let trusted = AXIsProcessTrusted()
        apply(health.withLock { $0.noteTrust(trusted) })
        let changed = loggedTrust.withLock { last in
            defer { last = trusted }
            return last != trusted
        }
        if changed { log.info("Accessibility: \(trusted ? "trusted" : "not trusted", privacy: .public)") }
        return trusted
    }
    /// The trust last logged, so only a change is.
    private static let loggedTrust = Mutex<Bool?>(nil)

    /// Whether AXWindows' elements are kept (`KeptElementsGate`: macOS 27, the window IDs). Logged
    /// once per launch and on a change, "Kept elements: available" or "Kept elements: unavailable (reason)".
    static var keepsElements: Bool {
        let status = KeptElementsGate.status(osMajor: MacOS.major, windowIDs: AXWindowID.isAvailable)
        let changed = loggedKeptStatus.withLock { last in
            defer { last = status }
            return last != status
        }
        if changed {
            if status == .available {
                log.notice("Kept elements: available")
            } else {
                log.notice("Kept elements: unavailable (\(status.rawValue, privacy: .public)); windows elsewhere wait for a sweep")
            }
        }
        return status == .available
    }
    private static let loggedKeptStatus = Mutex<KeptElementsGate.Status?>(nil)

    /// After a ⌘⇥'s snapshot: drops the kept elements of windows gone from the raw window list
    /// (`windowNumbers`), and, with the spaces read (`shown`), puts to sleep those whose window is
    /// neither `listed` by AXWindows nor shown anywhere (a closed window its app keeps), waking the
    /// rest (`KeptElements.prune`). Counts only at debug.
    ///
    /// First, this ⌘⇥ read's AXWindows elements are kept, but only those whose window an AXWindows
    /// element maps to by an ID the snapshot accepted (`accepted`, `SwitcherSnapshot.Result.acceptedAX`):
    /// a contradicted element is never kept (`KeptElements.commitPending`).
    static func noteSession(windowNumbers: [pid_t: Set<CGWindowID>], shown: Set<CGWindowID>?,
                            listed: [pid_t: Set<CGWindowID>], accepted: [pid_t: Set<CGWindowID>]) {
        let counts = cache.withLock { cache in
            let epoch = cache.epoch
            _ = cache.updateKept(epoch: epoch) { $0.commitPending(accepted: accepted) }
            guard !windowNumbers.isEmpty else { return (0, cache.kept.counts) }
            let dropped = cache.updateKept(epoch: epoch) {
                $0.prune(windowNumbers: windowNumbers, shown: shown, listed: listed)
            } ?? 0
            return (dropped, cache.kept.counts)
        }
        guard counts.0 > 0 || counts.1.kept > 0 else { return }
        log.debug("""
            Kept elements: \(counts.1.kept, privacy: .public) kept, \(counts.1.dormant, privacy: .public) dormant; \
            \(counts.0, privacy: .public) dropped, gone from the window list
            """)
    }

    /// Whether the permission is granted but macOS isn't letting Tabber use it, most likely
    /// a stale grant (`AccessibilityHealth.isStale`).
    static var isStale: Bool { health.withLock { $0.isStale } }

    /// An app answered a call (a read, or Q's): the grant works. Any thread.
    static func noteAnswered() {
        // Cheap check first: answers are the usual case.
        guard isStale else { return }
        apply(health.withLock { $0.answered() })
    }

    /// How the error line ends when Accessibility is granted but doesn't work.
    private static let staleAdvice =
        "the grant may be stale (remove Tabber from the Accessibility list and add it again)"

    /// Acts on a change in Accessibility's health, outside its lock.
    private static func apply(_ effects: AccessibilityHealth.Effects) {
        if effects.clearFailures {
            // What failed may have been the permission's doing: every app gets asked again,
            // and nothing read before the change stands in.
            claims.withLock { $0.clearSkips() }
            // The sweeps' state goes with it (`WindowDetailsCache.reset`).
            cache.withLock { $0.reset() }
        }
        if effects.staleChanged {
            let stale = isStale
            log.notice("Accessibility \(stale ? "looks stale" : "works again", privacy: .public)")
            DispatchQueue.main.async { NotificationCenter.default.post(name: staleDidChange, object: nil) }
        }
    }

    /// The windows of `pids` (most likely first) that answered within the budget,
    /// with their titles when `titles`; nil without the permission. Waits at most
    /// `budget`. At most `maximumConcurrentReads` apps are read at once. `launchDates` are
    /// the session's apps': a read made now is recorded as made for that app. `trusted` is
    /// `isTrusted` as the caller read it for this ⌘⇥ (once per ⌘⇥, passed down).
    /// `list` is the controller's window list for this ⌘⇥ (`WindowList.read`), which the read's IDs
    /// are checked against at once (`AXWindowIDCheck`), as the snapshot checks them again.
    static func read(pids: [pid_t], launchDates: [pid_t: Date] = [:], titles: Bool,
                     trusted: Bool, list: WindowListCheck = WindowListCheck(),
                     budget: Duration = WindowDetails.budget) -> WindowDetailsSnapshot? {
        guard trusted else {
            reset()
            return nil
        }
        // Sweeps under way stop at their next call.
        scanAbandon.add(1, ordering: .relaxed)
        let wanted = claim(pids)
        // What's kept from here on is this read's: only what was kept before may stand in for a
        // contradicted element (`KeptElements.rereads`).
        let (epoch, generation) = cache.withLock { cache in
            (cache.epoch, cache.updateKept(epoch: cache.epoch) { $0.beginRead() } ?? .max)
        }
        let check = ReadCheck(list: list, keptBefore: generation)
        let results = Mutex<[pid_t: [AccessibilityWindow]]>([:])
        let keptCounts = Mutex(KeptCounts())
        let pass = Mutex(AccessibilityHealth.Pass())
        let queued = Mutex(wanted[...])
        let group = DispatchGroup()
        let deadline = ContinuousClock.now + max(readDeadline, budget)
        for _ in 0..<min(maximumConcurrentReads, wanted.count) {
            group.enter()
            queue.async {
                defer { group.leave() }
                while ContinuousClock.now < deadline, let pid = queued.withLock({ $0.popFirst() }) {
                    autoreleasepool {
                        var counts = KeptCounts()
                        let outcome = readAndRecord(pid, launchDate: launchDates[pid], deadline: deadline,
                                                    timeout: perAppTimeout, quick: true, titles: titles, epoch: epoch,
                                                    check: check, counts: &counts)
                        keptCounts.withLock { $0.add(counts) }
                        if case let .read(windows) = outcome { results.withLock { $0[pid] = windows } }
                        pass.withLock { $0.record(read: outcome.isRead, error: outcome.error?.rawValue,
                                                  denied: outcome.isDenied) }
                    }
                }
            }
        }
        _ = group.wait(timeout: .now() + budget.dispatchInterval)
        // Checked for permission above.
        reportIfCutOff(pass.withLock { $0 }, trusted: true)
        // Apps not reached in time: free them, and read them ahead for next time.
        let unread = Array(queued.withLock { queue in defer { queue = [] }; return queue })
        claims.withLock { $0.release(unread) }
        enqueueWarm(unread.map { WarmRequest(pid: $0, launchDate: launchDates[$0], titles: titles, epoch: epoch) })
        var read = results.withLock { $0 }
        // Late apps (still being read) and ones not asked this time: the last read of the same launch,
        // if recent.
        let now = Date()
        let missing = Set(pids).subtracting(read.keys)
        var fromCache = 0
        cache.withLock { cache in
            cache.purge(now: now)
            for pid in missing {
                guard let windows = cache.lookup(pid, launchDate: launchDates[pid], now: now, needTitles: titles)
                else { continue }
                read[pid] = windows
                fromCache += 1
            }
        }
        // Every read, fresh or cached, is of the session's launch of its app.
        let readDates = launchDates.filter { read[$0.key] != nil }
        if !missing.isEmpty {
            let skippedNow = claims.withLock { $0.skippedCount(of: missing) }
            // Per ⌘⇥, so debug.
            log.debug("""
                Accessibility read: \(read.count - fromCache, privacy: .public) in time, \
                \(fromCache, privacy: .public) from the last read, \
                \(missing.count - fromCache, privacy: .public) without (\(skippedNow, privacy: .public) \
                not answering)
                """)
        }
        var snapshot = WindowDetailsSnapshot(windows: read, launchDates: readDates)
        let kept = keptCounts.withLock { $0 }
        snapshot.remoteRereads = kept.read
        // Per ⌘⇥, so debug: logs can confirm kept elements at work.
        if kept.read > 0 { log.debug("\(kept.line, privacy: .public)") }
        return snapshot
    }

    /// A ⌘⇥ read started with `startRead`, collected with `wait()`.
    nonisolated final class PendingRead: Sendable {
        fileprivate let result = Mutex<WindowDetailsSnapshot?>(nil)
        fileprivate let group = DispatchGroup()

        /// Waits for the read, which ends within `budget` as `read` does, and gives its result.
        /// Safe to call again.
        func wait() -> WindowDetailsSnapshot? {
            group.wait()
            return result.withLock { $0 }
        }
    }

    /// `read(pids:titles:)`, started on a background queue so the caller can wait for
    /// something else meanwhile (the spaces read, at ⌘⇥). A result nobody collects
    /// changes nothing but the cache, as any read does.
    static func startRead(pids: [pid_t], launchDates: [pid_t: Date] = [:], titles: Bool,
                          trusted: Bool, list: WindowListCheck = WindowListCheck(),
                          budget: Duration = WindowDetails.budget) -> PendingRead {
        let pending = PendingRead()
        pending.group.enter()
        startQueue.async {
            let snapshot = read(pids: pids, launchDates: launchDates, titles: titles, trusted: trusted, list: list,
                                budget: budget)
            pending.result.withLock { $0 = snapshot }
            pending.group.leave()
        }
        return pending
    }

    /// Reads `pids` ahead, in the background with longer timeouts, so the next
    /// ⌘⇥ finds them answered quickly or has their last read. Returns at once. `unexplained`
    /// (Windows mode: per app read at the last ⌘⇥, its windows elsewhere that AXWindows lacks,
    /// `SwitcherSnapshot.Result.unexplained`) says what ⌘⇥ should re-read, and starts a remote
    /// sweep where one is needed (`RemoteWindowScan.plan`).
    static func warm(pids: [pid_t], launchDates: [pid_t: Date] = [:], titles: Bool,
                     unexplained: [pid_t: Set<CGWindowID>] = [:]) {
        guard isTrusted else { return reset() }
        let now = Date()
        let (stale, epoch) = cache.withLock { cache in
            cache.purge(now: now)
            return (cache.needsReading(pids, launchDates: launchDates, now: now, olderThan: warmAfter,
                                       needTitles: titles), cache.epoch)
        }
        // A new read-ahead: kept elements whose re-read stalled are tried again at the next ⌘⇥.
        cache.withLock { _ = $0.updateKept(epoch: epoch) { $0.resumeAll() } }
        enqueueWarm(stale.map { WarmRequest(pid: $0, launchDate: launchDates[$0], titles: titles, epoch: epoch) })
        guard titles, !unexplained.isEmpty, AXRemoteElement.isAvailable else { return }
        let sweeps = cache.withLock { cache in
            unexplained.keys.sorted().filter { pid in
                // Only for windows without a kept element: never seen on this desktop.
                let kept = cache.kept.windows(pid: pid, launchDate: launchDates[pid])
                let windows = (unexplained[pid] ?? []).subtracting(kept)
                guard !windows.isEmpty else { return false }
                return cache.updateRemote(pid, launchDate: launchDates[pid], epoch: epoch) {
                    RemoteWindowScan.plan(&$0, unexplained: windows, kept: kept)
                } ?? false
            }
        }
        enqueueWarm(sweeps.map {
            WarmRequest(pid: $0, launchDate: launchDates[$0], titles: true, epoch: epoch,
                        sweepPasses: RemoteWindowScan.passesPerTrigger)
        })
    }

    /// Forgets every read (and every skip): when Windows mode is turned off, so titles
    /// leave memory, and when the permission is gone. Reads under way can't refill it.
    static func reset() {
        releaseMemory()
        claims.withLock { $0.clearSkips() }
    }

    /// Memory pressure: forgets every read, as `reset()` does, but keeps the skips, so
    /// a stopped or hung app isn't asked again any sooner. Reads under way can't refill it.
    static func releaseMemory() {
        cache.withLock { $0.reset() }
        // Queued reads were for before; running workers find the queue empty and stop.
        warmPool.withLock { $0.clearPending() }
    }

    /// Drops what's known about an app that has quit, so a new process given
    /// the same pid doesn't inherit its titles or its skip.
    static func forget(pid: pid_t) {
        cache.withLock { cache in
            cache.remove(pid)
            cache.forgetRemote(pid)
        }
        claims.withLock { $0.forgetSkip(pid) }
    }

    /// Of `pids`, in order, the apps to read now: not skipped and not already being
    /// read. Marks them as being read.
    private static func claim(_ pids: [pid_t]) -> [pid_t] {
        claims.withLock { $0.claim(pids, now: .now) }
    }

    /// Reading ahead: apps wait here and at most `maximumConcurrentWarmReads` are read
    /// at once. An app is claimed only when a worker takes it, so one still waiting can be
    /// read at ⌘⇥. Each read's deadline starts when it does.
    /// `epoch` is the cache's when the read was asked for: a reset since makes it stale.
    private static func enqueueWarm(_ requests: [WarmRequest]) {
        guard !requests.isEmpty else { return }
        // One read and one sweep's pass per app waiting at most (`WarmPool`).
        let start = warmPool.withLock { $0.enqueue(requests) }
        for _ in 0..<start {
            warmQueue.async {
                while true {
                    let step = warmPool.withLock { $0.next() }
                    guard case let .read(request) = step else {
                        // The last worker of the run says how it went.
                        if case let .done(pass?) = step { warmPassEnded(pass) }
                        return
                    }
                    // Asked for before a reset (another mode).
                    guard request.epoch == cache.withLock({ $0.epoch }) else { continue }
                    if request.isSweep {
                        autoreleasepool { sweepPass(request) }
                        continue
                    }
                    // Being read at ⌘⇥ already, or skipped meanwhile.
                    guard !claim([request.pid]).isEmpty else { continue }
                    autoreleasepool {
                        var counts = KeptCounts()
                        let outcome = readAndRecord(request.pid, launchDate: request.launchDate,
                                                    deadline: .now + relaxedDeadline, timeout: relaxedTimeout,
                                                    quick: false, titles: request.titles, epoch: request.epoch,
                                                    check: nil, counts: &counts)
                        warmPool.withLock { $0.pass.record(read: outcome.isRead, error: outcome.error?.rawValue,
                                                           denied: outcome.isDenied) }
                    }
                }
            }
        }
    }

    /// One pass of a remote sweep (`RemoteWindowScan.pass`), on a read-ahead worker: under the
    /// app's `scanning` flag, never for a skipped app, each call with `RemoteWindowScan.callTimeout`,
    /// stopping at the next call once ⌘⇥ comes, the pass's budget is spent or the kill switch is
    /// set. A stall skips the app as a hung one is. A pass that leaves more to do queues the next
    /// behind the other apps' work, up to the request's passes.
    private static func sweepPass(_ request: WarmRequest) {
        let pid = request.pid
        let now = ContinuousClock.now
        guard !claims.withLock({ $0.isSkipped(pid, now: now) }), AXRemoteElement.isAvailable,
              scanning.withLock({ $0.insert(pid).inserted })
        else { return }
        defer { scanning.withLock { _ = $0.remove(pid) } }
        guard let (state, known) = cache.withLock({ cache -> (RemoteWindowScan.State, Set<CGWindowID>)? in
            cache.remoteState(pid, launchDate: request.launchDate).map {
                ($0, cache.kept.windows(pid: pid, launchDate: request.launchDate))
            }
        }), !state.swept
        else { return }
        let generation = scanAbandon.load(ordering: .relaxed)
        let passEnd = ContinuousClock.now + RemoteWindowScan.passBudget
        // The kill switch is read every `killSwitchInterval` calls rather than before each.
        var calls = 0
        var killed = false
        let result = RemoteWindowScan.pass(
            from: state, known: known,
            probe: { AXRemoteElement.probe(pid: pid, id: $0, timeout: RemoteWindowScan.callTimeout) },
            shouldGoOn: {
                if calls % RemoteWindowScan.killSwitchInterval == 0 {
                    killed = UserDefaults.standard.bool(forKey: PrefKey.disableAXRemoteWindows)
                }
                calls += 1
                return !killed && scanAbandon.load(ordering: .relaxed) == generation && ContinuousClock.now < passEnd
            })
        // What the pass found is kept, as AXWindows' elements are (made from the token here: no call).
        let found = result.found.compactMap { element, window in
            AXRemoteElement.element(pid: pid, element: element).map { (window, KeptHandle(object: $0)) }
        }
        let (updated, hasAXWindows, learned) = cache.withLock { cache in
            let updated = cache.updateRemote(pid, launchDate: request.launchDate, epoch: request.epoch) { state in
                state.apply(result)
                return state
            }
            _ = cache.updateKept(epoch: request.epoch) { kept in
                for (window, handle) in found { kept.keep(handle, pid: pid, launchDate: request.launchDate, window: window) }
            }
            return (updated, cache.entries[pid]?.windows.contains { !$0.isRemote } ?? false,
                    cache.kept.windows(pid: pid, launchDate: request.launchDate).count)
        }
        guard let updated else { return }
        switch result.end {
        case .more:
            if request.sweepPasses > 1 {
                var next = request
                next.sweepPasses -= 1
                enqueueWarm([next])
            }
        case .stalled:
            claims.withLock { $0.skip(pid, until: .now + skipInterval) }
            log.notice("""
                Remote windows: sweep stopped, an app didn't answer (\(result.probed, privacy: .public) probed); \
                skipped for \(Int(skipInterval.inSeconds), privacy: .public) s
                """)
        case .swept:
            log.info("""
                Remote windows: sweep finished: \(learned, privacy: .public) windows learned, \
                \(updated.windowsFound, privacy: .public) window elements found, up to ID \(updated.next, privacy: .public)
                """)
            AXRemoteElement.sweepEnded(foundWindows: updated.windowsFound > 0, appHasAXWindows: hasAXWindows)
        case .stopped: break
        }
    }

    /// Logs once per launch when Accessibility is granted but no app answered
    /// (e.g. a stale TCC grant; `AccessibilityHealth`).
    private static func reportIfCutOff(_ pass: AccessibilityHealth.Pass, trusted: @autoclosure () -> Bool) {
        // Cheap checks first: a pass with any read is the usual case.
        guard pass.read == 0, pass.finished >= AccessibilityHealth.minimumApps,
              health.withLock({ $0.shouldReport(pass, trusted: trusted()) })
        else { return }
        let code = pass.lastError.map(String.init) ?? "none"
        let major = MacOS.major
        log.error("""
            Accessibility allowed but no app answered (\(pass.finished, privacy: .public) apps, \
            AXError \(code, privacy: .public), macOS \(major, privacy: .public)); \(staleAdvice, privacy: .public)
            """)
    }

    /// A run of reading ahead has ended: logged as any pass is (`reportIfCutOff`), and
    /// weighed for a stale grant (`AccessibilityHealth.warmPassEnded`). When every app was
    /// refused, the Dock, which always answers, is asked too, so a few odd apps can't pass
    /// for the permission.
    private static func warmPassEnded(_ pass: AccessibilityHealth.Pass) {
        let trusted = isTrusted
        reportIfCutOff(pass, trusted: trusted)
        let dock = AccessibilityHealth.looksRefused(pass, trusted: trusted) ? probeDock() : nil
        let effects = health.withLock { $0.warmPassEnded(pass, dock: dock, trusted: trusted, at: .now) }
        apply(effects)
        guard effects.report else { return }
        let code = pass.lastError.map(String.init) ?? "none"
        let major = MacOS.major
        log.error("""
            Accessibility allowed but refused (\(pass.finished, privacy: .public) apps and the Dock, \
            AXError \(code, privacy: .public), macOS \(major, privacy: .public)); \(staleAdvice, privacy: .public)
            """)
    }

    /// The Dock's answer to one call (its role), with the relaxed timeout; nil if it isn't running.
    private static func probeDock() -> AccessibilityHealth.Probe? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return nil }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, Float(relaxedTimeout.inSeconds))
        var value: CFTypeRef?
        let start = ContinuousClock.now
        let error = AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &value)
        guard error != .success else { return .answered }
        return .failed(AccessibilityHealth.failure(error, elapsed: .now - start))
    }

    /// After a store: makes sure a purge is waiting for when the oldest entry expires (plus
    /// `purgeLeeway`), so titles read ahead don't outlive their minute while no ⌘⇥ comes.
    /// The purge arms the next one while entries remain; once the cache is empty nothing waits.
    private static func armPurge() {
        guard let expiry = cache.withLock({ $0.nextExpiry }),
              purgeArmed.withLock({ armed in
                  defer { armed = true }
                  return !armed
              })
        else { return }
        // Wall time, as the entries are dated: a Mac asleep past the expiry purges on waking.
        warmQueue.asyncAfter(wallDeadline: .now() + max(expiry.timeIntervalSinceNow, 0) + purgeLeeway) {
            // Disarmed first, so a store meanwhile arms its own purge rather than being missed.
            purgeArmed.withLock { $0 = false }
            cache.withLock { $0.purge(now: Date()) }
            armPurge()
        }
    }

    /// One app's read, recorded: a good one goes in the cache, and the app is no
    /// longer in flight. An app too slow for a `quick` read (the ⌘⇥ one) is read
    /// again with the relaxed timeouts; one too slow even for those (stopped or
    /// hung) is skipped for a while. One macOS refused isn't: that's the permission.
    private static func readAndRecord(_ pid: pid_t, launchDate: Date?, deadline: ContinuousClock.Instant,
                                      timeout: Duration, quick: Bool, titles: Bool, epoch: Int,
                                      check: ReadCheck?, counts: inout KeptCounts) -> Outcome {
        let outcome = windows(of: pid, launchDate: launchDate, deadline: deadline, timeout: timeout, quick: quick,
                              titles: titles, epoch: epoch, check: check, counts: &counts)
        let record = outcome.kind.record(quick: quick)
        if record.store, case let .read(windows) = outcome {
            cache.withLock { cache in
                cache.store(windows, pid: pid, launchDate: launchDate, at: Date(), hasTitles: titles, epoch: epoch)
            }
            armPurge()
        }
        if record.dropCached { cache.withLock { $0.remove(pid) } }
        claims.withLock { claims in
            if record.skip { claims.skip(pid, until: .now + skipInterval) }
            claims.release(pid)
        }
        // Too slow for ⌘⇥: a retry with the relaxed timeouts, whatever the cache holds.
        if record.retryRelaxed {
            enqueueWarm([WarmRequest(pid: pid, launchDate: launchDate, titles: titles, epoch: epoch)])
        }
        return outcome
    }

    /// Un-minimizes `window` and raises it. False if it can't be found (by its window ID
    /// alone: `find`), can't be un-minimized, or the permission is missing. The raise is best
    /// effort: while the window comes back from the Dock the app may not answer it in time, and
    /// un-minimizing brings the window forward anyway; a late raise counted as a failure would
    /// make Tabber reopen the app too, which can open a stray window.
    static func unminimize(_ window: WindowInfo, trusted: Bool) -> Bool {
        act(on: window, trusted: trusted, "unminimize") { element in
            let unminimized = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString,
                                                           kCFBooleanFalse)
            guard unminimized == .success else { return unminimized }
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            return .success
        }
    }

    /// Brings `window` to the front of its app's windows and makes it the main one.
    static func raise(_ window: WindowInfo, trusted: Bool) -> Bool {
        act(on: window, trusted: trusted, "raise") { element in
            let raised = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            guard raised == .success else { return raised }
            // Best effort: the raise is what counts.
            AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
            return .success
        }
    }

    /// Brings `pid`'s application forward through Accessibility (`kAXFrontmostAttribute`).
    /// Used off the main thread as an activation retry for slow already-running apps.
    static func makeFrontmost(pid: pid_t, trusted: Bool) -> Bool {
        guard trusted, pid != getpid() else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Float(relaxedTimeout.inSeconds))
        let error = AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if error == .success { noteAnswered() }
        log.debug("Window action: makeFrontmost pid \(pid, privacy: .public), AXError \(error.rawValue, privacy: .public)")
        return error == .success
    }

    /// Sets the current session's close generation; closes asked under an earlier one become `.stale`.
    static func setCloseGeneration(_ generation: Int) {
        closeGeneration.store(generation, ordering: .sequentiallyConsistent)
    }

    /// W: presses `window`'s close button, as clicking it would, so a window with
    /// unsaved changes asks first. Only a button with the close-button subrole that's
    /// enabled; not pressed otherwise, or when the window can't be found by its ID, or
    /// when `generation` is no longer current or the app exited. Runs on `closeQueue`;
    /// `completion` gets how it went, on the main thread.
    static func close(_ window: WindowInfo, generation: Int, completion: @escaping @Sendable (CloseOutcome) -> Void) {
        closeQueue.async {
            let outcome = pressClose(window, generation: generation)
            log.info("Close by button: \(outcome.description, privacy: .public)")
            DispatchQueue.main.async { completion(outcome) }
        }
    }

    /// How W's press went.
    enum CloseOutcome: Sendable, Equatable, CustomStringConvertible {
        /// The close button was pressed (the window may still ask about saving).
        case pressed
        /// No element of the app's has the window's ID (`find`).
        case notFound
        /// The window has no enabled close button.
        case noButton
        /// No permission, the app didn't answer in time, or the press failed.
        case failed
        /// The app quit, or a newer session took over, before the press.
        case stale

        var description: String {
            switch self {
            case .pressed: "pressed"
            case .notFound: "window not found"
            case .noButton: "no close button"
            case .failed: "failed"
            case .stale: "stale"
            }
        }
    }

    private static func pressClose(_ window: WindowInfo, generation: Int) -> CloseOutcome {
        guard closeGeneration.load(ordering: .sequentiallyConsistent) == generation,
              let running = NSRunningApplication(processIdentifier: window.ownerPID), !running.isTerminated
        else { return .stale }
        guard isTrusted else { return .failed }
        let element: AXUIElement
        switch find(window) {
        case let .element(found, _): element = found
        case .notFound: return .notFound
        case .unreadable: return .failed
        }
        guard let value = attribute(element, kAXCloseButtonAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return .noButton }
        let button = value as! AXUIElement
        AXUIElementSetMessagingTimeout(button, Float(relaxedTimeout.inSeconds))
        var owner: pid_t = 0
        guard AXUIElementGetPid(button, &owner) == .success, owner == window.ownerPID,
              WindowLookup.isCloseButton(owner: owner,
                                         subrole: string(attribute(button, kAXSubroleAttribute)),
                                         enabled: bool(attribute(button, kAXEnabledAttribute)),
                                         of: window.ownerPID)
        else { return .noButton }
        // Re-check generation and running app just before pressing so a stale close never fires.
        guard closeGeneration.load(ordering: .sequentiallyConsistent) == generation,
              let running = NSRunningApplication(processIdentifier: window.ownerPID), !running.isTerminated,
              AXUIElementGetPid(button, &owner) == .success, owner == window.ownerPID
        else { return .stale }
        // Every read above succeeded: no reply now means the window's app is asking about saving.
        let press = AXPressOutcome.outcome(AXUIElementPerformAction(button, kAXPressAction as CFString))
        if press == .pressedNoReply { log.info("Close by button: \(press.description, privacy: .public)") }
        switch press.sessionOutcome {
        case .pressed: return .pressed
        case .notFound, .noButton, .failed, .stale: return .failed
        }
    }

    // MARK: - Reading

    /// The window list a ⌘⇥ read's IDs are checked against (`WindowList.read`'s), by value.
    struct WindowListCheck: Sendable {
        var windows: [WindowInfo] = []
        var numbers: [pid_t: Set<CGWindowID>] = [:]
    }

    /// What a read checks its IDs against: at ⌘⇥ the controller's list and the read's generation;
    /// reading ahead (nil), a list read then, and any kept element.
    struct ReadCheck: Sendable {
        var list: WindowListCheck
        var keptBefore: UInt64
    }

    /// One app's windows, with titles when `titles`; a read that stalls partway counts as timed out.
    ///
    /// In Windows mode the read's IDs are checked at once (`AXWindowIDCheck`: at ⌘⇥ against the
    /// controller's list, rule 4's frame half; reading ahead against a list read now, with the windows
    /// on screen for the shown ones). The accepted elements are kept (`KeptElements`): at ⌘⇥ once the
    /// snapshot accepts them too (`stage`, then `noteSession`), reading ahead at once. A contradicted
    /// one is never kept; if its window's element was kept before this ⌘⇥, that one stands in,
    /// re-read live and re-verified, as a remote element. Then the kept elements of windows
    /// AXWindows didn't list follow (`KeptElements.reread`, counted in `counts`): at most
    /// `KeptElements.quickLimit`, in a slice of the deadline (`RemoteWindowScan.quickSlice` at ⌘⇥).
    /// Running out, or a stall among them, keeps what's read so far: only a stall in AXWindows' part
    /// discards the read.
    private static func windows(of pid: pid_t, launchDate: Date?, deadline: ContinuousClock.Instant,
                                timeout: Duration, quick: Bool, titles: Bool, epoch: Int, check: ReadCheck?,
                                counts: inout KeptCounts) -> Outcome {
        let elements: [AXUIElement]
        switch self.elements(of: pid, deadline: deadline, timeout: timeout) {
        case let .read(found): elements = found
        case let .timedOut(error): return .timedOut(error)
        case let .failed(error): return .failed(error)
        case let .denied(error): return .denied(error)
        }
        var windows: [AccessibilityWindow] = []
        var read: [AXUIElement] = []
        let ids = AXWindowID.isAvailable
        for element in elements {
            // An app that stops answering partway gives a partial read: not one to keep.
            switch readWindow(element, titles: titles, ids: ids, deadline: deadline) {
            case let .window(window):
                windows.append(window)
                read.append(element)
            case .skip: continue
            case .stalled: return .timedOut(.cannotComplete)
            case .late: return .timedOut(nil)
            }
        }
        guard titles, ids else { return .read(windows) }
        let context: AXWindowIDCheck.Context
        if let check {
            context = AXWindowIDCheck.Context(numbers: check.list.numbers, windows: check.list.windows)
        } else {
            let list = WindowList.readAll()
            context = AXWindowIDCheck.Context(numbers: list.numbers, windows: list.windows, shown: list.onscreen)
        }
        let outcome = AXWindowIDCheck.check(windows, pid: pid, sameLaunch: true, in: context)
        let contradicted = Set(outcome.details.map(\.reported))
        if keepsElements {
            var accepted: [CGWindowID: KeptHandle] = [:]
            for (index, id) in outcome.ids.enumerated() {
                if let id { accepted[id] = KeptHandle(object: read[index]) }
            }
            cache.withLock { cache in
                _ = cache.updateKept(epoch: epoch) { kept in
                    if check != nil {
                        kept.stage(accepted, pid: pid, launchDate: launchDate)
                    } else {
                        for (window, handle) in accepted { kept.keep(handle, pid: pid, launchDate: launchDate, window: window) }
                    }
                }
            }
        }
        let reported = Set(windows.compactMap(\.reportedWindowID).filter { $0 != 0 })
        let kept = cache.withLock {
            $0.kept.rereads(pid: pid, launchDate: launchDate, reported: reported.subtracting(contradicted),
                            contradicted: contradicted, before: check?.keptBefore ?? .max)
        }
        let standIns = contradicted.intersection(kept.map(\.window))
        var result = KeptElements.RereadResult()
        if !kept.isEmpty {
            let slice = min(deadline, .now + (quick ? RemoteWindowScan.quickSlice : relaxedRemoteSlice))
            result = KeptElements.reread(kept, isPast: { ContinuousClock.now >= slice }) { handle, window in
                reread(handle, window: window, pid: pid, timeout: timeout, slice: slice)
            }
            counts.add(result)
            cache.withLock { cache in
                _ = cache.updateKept(epoch: epoch) { $0.apply(result, pid: pid, standIns: standIns) }
            }
            // A stall costs the kept windows only: AXWindows' read, and what was re-read, stand.
            if result.stalled {
                log.debug("Kept elements: a re-read stalled; re-reads paused for that app until its next read-ahead")
            }
        }
        // A stand-in that came back valid replaces its contradicted element: that one's ID is cleared, so
        // only the kept element reports the window (rule 3), as a remote one (rule 5, never `refine`, the
        // veto or the AXMinimized check). One that didn't leaves the contradicted element as it was, which
        // the snapshot contradicts again: the window is untitled.
        let used = contradicted.intersection(result.used)
        for detail in outcome.details {
            let how = WindowLookup.contradictionNote(detail.reported, used: used, standIns: standIns)
            log.debug("Window IDs: contradicted in the read: \(detail.description, privacy: .public); \(how, privacy: .public)")
        }
        return .read(KeptElements.merge(windows, result, contradicted: contradicted))
    }

    /// One kept element, re-read: its window ID must be `window`, its role a window's and its pid
    /// `pid` (three calls with the title; the pid is local). The messaging timeout is set just
    /// before, to what's left of the slice at most.
    private static func reread(_ handle: KeptHandle, window: CGWindowID, pid: pid_t, timeout: Duration,
                               slice: ContinuousClock.Instant) -> KeptElements.RereadAnswer {
        let element = handle.object as! AXUIElement
        let left = slice - ContinuousClock.now
        guard left > .zero else { return .late }
        AXUIElementSetMessagingTimeout(element, Float(min(timeout, left).inSeconds))
        switch AXWindowID.windowID(of: element) {
        case let .id(id): if id != window { return .mismatch }
        case .failed(.invalidUIElement): return .invalid
        case .failed: return .unverified
        case .stalled: return .stalled
        }
        guard ContinuousClock.now < slice else { return .late }
        let role = copy(element, kAXRoleAttribute)
        switch role.error {
        case .success: break
        case .cannotComplete: return .stalled
        case .invalidUIElement: return .invalid
        default: return .mismatch
        }
        var owner: pid_t = 0
        guard string(role.value) == kAXWindowRole as String, AXUIElementGetPid(element, &owner) == .success,
              owner == pid
        else { return .mismatch }
        guard ContinuousClock.now < slice else { return .late }
        let title = copy(element, kAXTitleAttribute)
        switch title.error {
        case .cannotComplete: return .stalled
        case .invalidUIElement: return .invalid
        default: break
        }
        return .window(title: string(title.value).map { TextSanitizer.line($0, limit: titleLimit) } ?? "")
    }

    /// The remote re-reads' slice when reading ahead.
    private static let relaxedRemoteSlice: Duration = .milliseconds(150)

    /// How reading one window element went (`readWindow`).
    private enum ElementRead {
        case window(AccessibilityWindow)
        /// Not a window with a frame: left out.
        case skip
        /// The app stopped answering (`.cannotComplete`).
        case stalled
        /// The deadline passed.
        case late
    }

    /// One window element's frame, minimized state, title (when `titles`) and, when `ids`, its
    /// window ID, the deadline checked before the ID call.
    private static func readWindow(_ element: AXUIElement, titles: Bool, ids: Bool,
                                   deadline: ContinuousClock.Instant) -> ElementRead {
        guard ContinuousClock.now < deadline else { return .late }
        let frame = self.frame(of: element)
        if frame.stalled { return .stalled }
        guard let rect = frame.rect else { return .skip }
        // Titles only for Windows mode; otherwise they're never asked for.
        let title = titles ? copy(element, kAXTitleAttribute) : (value: nil, error: .success)
        let minimized = copy(element, kAXMinimizedAttribute)
        if title.error == .cannotComplete || minimized.error == .cannotComplete { return .stalled }
        let cleanTitle = string(title.value).map { TextSanitizer.line($0, limit: titleLimit) } ?? ""
        var window = AccessibilityWindow(frame: rect, isMinimized: bool(minimized.value) ?? false, title: cleanTitle)
        if ids {
            guard ContinuousClock.now < deadline else { return .late }
            switch AXWindowID.windowID(of: element) {
            case let .id(id): window.reportedWindowID = id
            case .failed: break
            case .stalled: return .stalled
            }
        }
        return .window(window)
    }

    /// How reading an app's window elements went (`elements(of:deadline:timeout:)`).
    private enum ElementsOutcome {
        case read([AXUIElement])
        case timedOut(AXError?)
        case failed(AXError?)
        case denied(AXError)
    }

    /// The app's windows, in Accessibility's order (front to back), standard windows only.
    /// An answer, even an empty one, says Accessibility works (`noteAnswered`).
    private static func elements(of pid: pid_t, deadline: ContinuousClock.Instant,
                                 timeout: Duration) -> ElementsOutcome {
        let seconds = Float(timeout.inSeconds)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, seconds)
        var value: CFTypeRef?
        let start = ContinuousClock.now
        let error = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        guard error == .success else {
            // A refusal comes back at once; a hang only after the timeout.
            return switch AccessibilityHealth.failure(error, elapsed: .now - start) {
            case .noAnswer: .timedOut(error)
            case .denied: .denied(error)
            case .other: .failed(error)
            }
        }
        noteAnswered()
        guard let value, CFGetTypeID(value) == CFArrayGetTypeID() else { return .failed(nil) }
        let array = value as! CFArray
        var result: [AXUIElement] = []
        for index in 0..<min(CFArrayGetCount(array), maximumWindows) {
            guard ContinuousClock.now < deadline else { return .timedOut(nil) }
            guard let pointer = CFArrayGetValueAtIndex(array, index) else { continue }
            let object = Unmanaged<CFTypeRef>.fromOpaque(pointer).takeUnretainedValue()
            guard CFGetTypeID(object) == AXUIElementGetTypeID() else { continue }
            let element = object as! AXUIElement
            AXUIElementSetMessagingTimeout(element, seconds)
            guard isWindow(element, of: pid) else { continue }
            result.append(element)
        }
        return .read(result)
    }

    /// Whether the element is a window of `pid`'s: checked again before acting on it.
    private static func isWindow(_ element: AXUIElement, of pid: pid_t) -> Bool {
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return false }
        return WindowLookup.isWindow(owner: owner, role: string(attribute(element, kAXRoleAttribute)), of: pid)
    }

    /// The window's frame, and whether the app stopped answering while it was read.
    private static func frame(of element: AXUIElement) -> (rect: CGRect?, stalled: Bool) {
        var origin = CGPoint.zero
        var size = CGSize.zero
        let position = copy(element, kAXPositionAttribute)
        let extent = copy(element, kAXSizeAttribute)
        let stalled = position.error == .cannotComplete || extent.error == .cannotComplete
        guard let point = axValue(position.value, .cgPoint), AXValueGetValue(point, .cgPoint, &origin),
              let sized = axValue(extent.value, .cgSize), AXValueGetValue(sized, .cgSize, &size)
        else { return (nil, stalled) }
        return (CGRect(origin: origin, size: size), stalled)
    }

    // MARK: - Acting

    /// Finds `window` again and `body` acts on it (`find`). False without the permission, as the
    /// commit's ⌘⇥ read it (`trusted`).
    private static func act(on window: WindowInfo, trusted: Bool, _ name: String,
                            _ body: (AXUIElement) -> AXError) -> Bool {
        guard trusted else { return false }
        switch find(window) {
        case let .element(element, via):
            let error = body(element)
            log.debug("""
                Window action: \(name, privacy: .public) window \(window.number, privacy: .public) via \
                \(via.rawValue, privacy: .public), AXError \(error.rawValue, privacy: .public)
                """)
            return error == .success
        case .notFound:
            log.debug("Window action: \(name, privacy: .public) window \(window.number, privacy: .public) not found")
            return false
        case .unreadable:
            log.debug("Window action: \(name, privacy: .public) window \(window.number, privacy: .public) unreadable")
            return false
        }
    }

    /// How finding a window's element went (`find`).
    private enum Found {
        case element(AXUIElement, via: Via)
        case notFound
        /// Its app's windows couldn't be read.
        case unreadable

        enum Via: String {
            case axWindows = "AXWindows", kept = "a kept element"
        }
    }

    /// Finds `window` again, by its window ID alone: the element whose `_AXUIElementGetWindow`
    /// ID `AXWindowIDCheck` accepts as that window, re-checked as a window of that app. Without
    /// the ID call (`AXWindowIDGate`, `switcher.disableAXWindowID`) nothing is found, so no
    /// window is raised, un-minimized or closed.
    private static func find(_ window: WindowInfo) -> Found {
        guard WindowLookup.shouldLook(for: window.number, idsAvailable: AXWindowID.isAvailable) else { return .notFound }
        let elements: [AXUIElement]
        switch self.elements(of: window.ownerPID, deadline: .now + relaxedDeadline, timeout: relaxedTimeout) {
        case let .read(found): elements = found
        case .timedOut, .failed, .denied: return .unreadable
        }
        let deadline = ContinuousClock.now + relaxedDeadline
        var accessibility: [AccessibilityWindow] = []
        for element in elements {
            guard ContinuousClock.now < deadline else { return .unreadable }
            // Frame and minimized state for the check's rule 4.
            var found = AccessibilityWindow(frame: frame(of: element).rect ?? .null,
                                            isMinimized: bool(attribute(element, kAXMinimizedAttribute)) ?? false,
                                            title: "")
            guard ContinuousClock.now < deadline else { return .unreadable }
            if case let .id(id) = AXWindowID.windowID(of: element) { found.reportedWindowID = id }
            accessibility.append(found)
        }
        accessibility = checkedIDs(accessibility, pid: window.ownerPID)
        guard case let .axWindows(index) = KeptElements.actionSource(accepted: accessibility.map(\.windowID),
                                                                     window: window.number)
        else { return findKept(window) }
        let element = elements[index]
        guard isWindow(element, of: window.ownerPID) else { return .notFound }
        return .element(element, via: .axWindows)
    }

    /// A window AXWindows doesn't list (another desktop, full screen), or whose AXWindows element
    /// `AXWindowIDCheck` contradicted (never acted on): its kept element (`KeptElements`), accepted
    /// only if, read again now with the relaxed timeout (set just before), it's a window of that app
    /// whose `_AXUIElementGetWindow` ID is that window's. An invalid element, or one reporting another
    /// window, is dropped.
    private static func findKept(_ window: WindowInfo) -> Found {
        let pid = window.ownerPID
        let launchDate = NSRunningApplication(processIdentifier: pid)?.launchDate
        let (found, epoch) = cache.withLock { cache in
            (cache.kept.handle(pid: pid, launchDate: launchDate, window: window.number), cache.epoch)
        }
        guard let found else { return .notFound }
        let element = found.object as! AXUIElement
        AXUIElementSetMessagingTimeout(element, Float(relaxedTimeout.inSeconds))
        let answer: WindowLookup.IDAnswer = switch AXWindowID.windowID(of: element) {
        case let .id(id): .id(id)
        case .failed(.invalidUIElement): .invalidElement
        case .failed: .failed
        case .stalled: .stalled
        }
        let verified: Bool
        switch WindowLookup.verdict(for: answer, window: window.number, isWindow: { isWindow(element, of: pid) }) {
        case .verified: verified = true
        case .drop: verified = false
        case .unreadable: return .unreadable
        }
        cache.withLock { cache in
            _ = cache.updateKept(epoch: epoch) { kept in
                if verified {
                    kept.touch(pid: pid, window: window.number)
                } else {
                    kept.drop(pid: pid, window: window.number)
                }
            }
        }
        return verified ? .element(element, via: .kept) : .notFound
    }

    /// `find`'s fresh read with its IDs checked as at ⌘⇥ (`AXWindowIDCheck`), against the window
    /// list read now. The read and the list are both of the app running now, so the launch
    /// check holds; with no spaces read here, the windows on screen stand for the shown ones.
    private static func checkedIDs(_ accessibility: [AccessibilityWindow], pid: pid_t) -> [AccessibilityWindow] {
        let list = WindowList.readAll()
        let context = AXWindowIDCheck.Context(numbers: list.numbers, windows: list.windows, shown: list.onscreen)
        let outcome = AXWindowIDCheck.check(accessibility, pid: pid, sameLaunch: true, in: context)
        if !outcome.isConclusive {
            log.debug("Window IDs: \(outcome.contradictions.count, privacy: .public) contradicted on finding a window")
        }
        return WindowLookup.trusting(outcome.ids, in: accessibility)
    }

    // MARK: - Typed attributes

    /// The attribute's value, nil unless the call succeeded.
    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        copy(element, name).value
    }

    /// The attribute's value (nil unless the call succeeded), with the call's result.
    private static func copy(_ element: AXUIElement, _ name: String) -> (value: CFTypeRef?, error: AXError) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return (error == .success ? value : nil, error)
    }

    /// `value` if it's a CFString.
    private static func string(_ value: CFTypeRef?) -> String? {
        guard let value, CFGetTypeID(value) == CFStringGetTypeID() else { return nil }
        return value as? String
    }

    /// `value` if it's a CFBoolean.
    private static func bool(_ value: CFTypeRef?) -> Bool? {
        guard let value, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return CFBooleanGetValue((value as! CFBoolean))
    }

    /// `value` if it's an AXValue holding `type`.
    private static func axValue(_ value: CFTypeRef?, _ type: AXValueType) -> AXValue? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = value as! AXValue
        return AXValueGetType(axValue) == type ? axValue : nil
    }
}
