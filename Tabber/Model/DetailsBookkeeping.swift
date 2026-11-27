import Foundation

/// Which apps `WindowDetails` may ask now: an app is read by one reader at a time (`inFlight`), and
/// one that didn't answer even the relaxed timeouts (stopped or hung) is skipped until its time is
/// up. The clock is passed in, so the tests move it.
nonisolated struct DetailsClaims: Sendable {
    typealias Instant = ContinuousClock.Instant

    /// Apps skipped, until when.
    private(set) var skipped: [pid_t: Instant] = [:]
    /// Apps being read now.
    private(set) var inFlight: Set<pid_t> = []

    /// Of `pids`, in order, the apps to read now: not skipped at `now` and not already being read.
    /// Marks them as being read, and forgets skips that are over.
    mutating func claim(_ pids: [pid_t], now: Instant) -> [pid_t] {
        skipped = skipped.filter { $0.value > now }
        var free: [pid_t] = []
        for pid in pids where skipped[pid] == nil && inFlight.insert(pid).inserted { free.append(pid) }
        return free
    }

    /// Read, or given up on: free for the next reader.
    mutating func release(_ pid: pid_t) {
        inFlight.remove(pid)
    }

    mutating func release(_ pids: some Sequence<pid_t>) {
        inFlight.subtract(pids)
    }

    /// Skips `pid` until `until`.
    mutating func skip(_ pid: pid_t, until: Instant) {
        skipped[pid] = until
    }

    /// Whether `pid` is skipped at `now`.
    func isSkipped(_ pid: pid_t, now: Instant) -> Bool {
        (skipped[pid] ?? now) > now
    }

    /// How many of `pids` have a skip recorded (over or not), for the read's log line.
    func skippedCount(of pids: some Sequence<pid_t>) -> Int {
        pids.filter { skipped[$0] != nil }.count
    }

    /// An app quit: a new process with its pid starts afresh.
    mutating func forgetSkip(_ pid: pid_t) {
        skipped[pid] = nil
    }

    /// Every app gets asked again (the permission changed, or Windows mode).
    mutating func clearSkips() {
        skipped = [:]
    }
}

/// A request to read ahead (`WindowDetails.warm`): one read and one sweep's pass per app wait at most.
nonisolated protocol WarmPoolRequest {
    var pid: pid_t { get }
    var isSweep: Bool { get }
}

/// Reading ahead, as `WindowDetails` runs it: requests wait here, and at most `maximumWorkers` run
/// at once, each taking the next until none is left; the last worker of a run reports its tally.
/// An app is claimed only when a worker takes it, so one still waiting can be read at ⌘⇥.
nonisolated struct WarmPool<Request: WarmPoolRequest> {
    /// A worker's next step.
    enum Step {
        case read(Request)
        /// Nothing left; the run's tally when this was the run's last worker.
        case done(AccessibilityHealth.Pass?)
    }

    let maximumWorkers: Int
    private(set) var pending: [Request] = []
    private(set) var running = 0
    /// How the reads went since the run started.
    var pass = AccessibilityHealth.Pass()

    init(maximumWorkers: Int) {
        self.maximumWorkers = maximumWorkers
    }

    private struct Key: Hashable {
        var pid: pid_t
        var isSweep: Bool
    }

    /// Queues `requests` (skipping one like a request already waiting) and returns how many new
    /// workers to start.
    mutating func enqueue(_ requests: [Request]) -> Int {
        var waiting = Set(pending.map { Key(pid: $0.pid, isSweep: $0.isSweep) })
        for request in requests where waiting.insert(Key(pid: request.pid, isSweep: request.isSweep)).inserted {
            pending.append(request)
        }
        let workers = max(min(maximumWorkers - running, pending.count), 0)
        // A new run of reading ahead: its reads are counted afresh.
        if running == 0, workers > 0 { pass = AccessibilityHealth.Pass() }
        running += workers
        return workers
    }

    /// A worker's next step; a worker told `.done` has stopped.
    mutating func next() -> Step {
        guard !pending.isEmpty else {
            running -= 1
            return .done(running == 0 ? pass : nil)
        }
        return .read(pending.removeFirst())
    }

    /// Memory pressure or a reset: what's waiting was asked for before; running workers find
    /// nothing more and stop.
    mutating func clearPending() {
        pending = []
    }
}

/// What `WindowDetails` keeps after reading one app (`readAndRecord`).
nonisolated enum DetailsOutcome: Sendable, Equatable {
    case read
    /// Out of time.
    case timedOut
    /// The app answered with an error.
    case failed
    /// macOS refused: the permission, not the app.
    case denied

    struct Record: Equatable, Sendable {
        /// Keep the windows read in the cache.
        var store = false
        /// Skip the app for `WindowDetails.skipInterval`: it missed even the relaxed timeouts.
        var skip = false
        /// Drop the app's cached read: it's no good.
        var dropCached = false
        /// Read it again ahead, with the relaxed timeouts: too slow for ⌘⇥'s.
        var retryRelaxed = false
    }

    /// For a `quick` read (⌘⇥'s) or a relaxed one (reading ahead). The app is released either way.
    func record(quick: Bool) -> Record {
        switch self {
        case .read: Record(store: true)
        case .timedOut: quick ? Record(retryRelaxed: true) : Record(skip: true)
        case .failed, .denied: Record(dropCached: true)
        }
    }
}
