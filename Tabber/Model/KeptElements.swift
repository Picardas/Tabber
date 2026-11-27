import CoreGraphics
import Foundation

/// An Accessibility element kept by `KeptElements`, type-erased so this file stays free of
/// ApplicationServices (the harness tests it with stand-in objects; `WindowDetails` keeps
/// `AXUIElement`s). The object is never mutated here; AX calls on it are made outside any lock.
nonisolated struct KeptHandle: @unchecked Sendable {
    let object: AnyObject
}

/// Retains `AXUIElement`s of seen windows (never titles) keyed by PID, launch date, and window ID
/// so windows moving to another space or full screen can be re-read live at `⌘⇥` without waiting for a sweep.
///
/// Bounded by `perAppLimit` and `totalLimit` (LRU eviction). Each use re-verifies window ID, role, and PID;
/// invalid, mismatched, missing, or quit entries are dropped, and non-shown/non-listed entries go dormant.
nonisolated struct KeptElements: Sendable {
    static let perAppLimit = 64
    static let totalLimit = 256
    /// Kept elements re-read per app at ⌘⇥ at most (in `RemoteWindowScan.quickSlice`).
    static let quickLimit = 16

    struct Key: Hashable, Sendable {
        var pid: pid_t
        var window: CGWindowID
    }

    struct Entry: Sendable {
        var handle: KeptHandle
        var launchDate: Date?
        /// For least-recently-used eviction and ⌘⇥'s order: higher is more recent.
        var lastUse: UInt64
        var dormant = false
        /// The read (`beginRead`) it was kept in: only one kept before a ⌘⇥ may stand in for a
        /// contradicted AXWindows element in that ⌘⇥'s read (`rereads`).
        var keptIn: UInt64 = 0
    }

    /// Why an element was dropped, for the debug counts.
    enum DropReason: String, Sendable, CaseIterable {
        /// `kAXErrorInvalidUIElement`: the window's object is gone.
        case invalid
        /// It reports another window ID (an ID reused), or isn't a window of the app any more.
        case mismatch
        /// Its window isn't in the raw window list any more.
        case gone
    }

    private(set) var entries: [Key: Entry] = [:]
    /// Pids whose re-reads stalled: none are re-read until the next read-ahead (`resumeAll`).
    private(set) var paused: Set<pid_t> = []
    private var clock: UInt64 = 0
    /// Bumped by each ⌘⇥ read (`beginRead`); each entry records the one it was kept in.
    private(set) var generation: UInt64 = 0
    /// A ⌘⇥ read's AXWindows elements, waiting for its snapshot to accept their IDs
    /// (`commitPending`): an element `AXWindowIDCheck` contradicts is never kept.
    private(set) var pending: [pid_t: (launchDate: Date?, handles: [CGWindowID: KeptHandle])] = [:]

    /// A ⌘⇥ read begins: what's kept from now on is this read's, and what's pending from an earlier
    /// read that no snapshot accepted is dropped. Returns the read's generation.
    mutating func beginRead() -> UInt64 {
        generation += 1
        pending = [:]
        return generation
    }

    /// A ⌘⇥ read's AXWindows elements for `pid`, kept only once its snapshot accepts them.
    mutating func stage(_ handles: [CGWindowID: KeptHandle], pid: pid_t, launchDate: Date?) {
        guard !handles.isEmpty else { return }
        pending[pid] = (launchDate, handles)
    }

    /// The snapshot's verdict: of the pending elements, those whose window an AXWindows element maps
    /// to by an accepted ID (`accepted`, per pid) are kept; the rest (contradicted, or unmapped for
    /// any reason) are dropped. Returns how many were kept.
    @discardableResult
    mutating func commitPending(accepted: [pid_t: Set<CGWindowID>]) -> Int {
        var kept = 0
        for (pid, staged) in pending {
            let ok = accepted[pid] ?? []
            for (window, handle) in staged.handles where ok.contains(window) {
                keep(handle, pid: pid, launchDate: staged.launchDate, window: window)
                kept += 1
            }
        }
        pending = [:]
        return kept
    }

    /// Keeps `handle` as `window`'s element (of that launch of `pid`), awake and most recently used.
    /// Another launch's elements for the pid go first.
    mutating func keep(_ handle: KeptHandle, pid: pid_t, launchDate: Date?, window: CGWindowID) {
        guard window != 0 else { return }
        if entries.contains(where: { $0.key.pid == pid && $0.value.launchDate != launchDate }) {
            entries = entries.filter { $0.key.pid != pid || $0.value.launchDate == launchDate }
        }
        clock += 1
        entries[Key(pid: pid, window: window)] = Entry(handle: handle, launchDate: launchDate, lastUse: clock,
                                                       keptIn: generation)
        evict(pid: pid)
    }

    /// The least recently used out, past the per-app limit, then past the total.
    private mutating func evict(pid: pid_t) {
        let own = entries.filter { $0.key.pid == pid }
        if own.count > Self.perAppLimit {
            for key in own.sorted(by: { $0.value.lastUse < $1.value.lastUse }).prefix(own.count - Self.perAppLimit).map(\.key) {
                entries[key] = nil
            }
        }
        if entries.count > Self.totalLimit {
            for key in entries.sorted(by: { $0.value.lastUse < $1.value.lastUse }).prefix(entries.count - Self.totalLimit).map(\.key) {
                entries[key] = nil
            }
        }
    }

    /// The element kept for that launch's window, if any.
    func handle(pid: pid_t, launchDate: Date?, window: CGWindowID) -> KeptHandle? {
        guard let entry = entries[Key(pid: pid, window: window)], entry.launchDate == launchDate else { return nil }
        return entry.handle
    }

    /// The windows kept for that launch of `pid`.
    func windows(pid: pid_t, launchDate: Date?) -> Set<CGWindowID> {
        Set(entries.filter { $0.key.pid == pid && $0.value.launchDate == launchDate }.map(\.key.window))
    }

    /// What ⌘⇥ re-reads for that launch of `pid`: the awake elements of windows AXWindows didn't
    /// `report` this read, most recently used first, at most `quickLimit`; none while paused. First,
    /// the stand-ins: for each window in `contradicted` (an AXWindows element reported it, but its
    /// frame contradicted the ID, `AXWindowIDCheck` rule 4), its element if it was kept in an earlier
    /// read than `before`, awake or not (a window just gone full screen can still be listed with the
    /// frame of another of its app's windows).
    func rereads(pid: pid_t, launchDate: Date?, reported: Set<CGWindowID>, contradicted: Set<CGWindowID> = [],
                 before: UInt64 = .max) -> [(window: CGWindowID, handle: KeptHandle)] {
        guard !paused.contains(pid) else { return [] }
        let own = entries.filter { $0.key.pid == pid && $0.value.launchDate == launchDate }
        let standIns = own.filter { contradicted.contains($0.key.window) && $0.value.keptIn < before }
        let rest = own.filter { key, entry in
            !entry.dormant && !reported.contains(key.window) && !contradicted.contains(key.window)
        }
        let ordered = standIns.sorted { $0.value.lastUse > $1.value.lastUse }
            + rest.sorted { $0.value.lastUse > $1.value.lastUse }
        return ordered.prefix(Self.quickLimit).map { ($0.key.window, $0.value.handle) }
    }

    /// A use: most recently used now.
    mutating func touch(pid: pid_t, window: CGWindowID) {
        guard entries[Key(pid: pid, window: window)] != nil else { return }
        clock += 1
        entries[Key(pid: pid, window: window)]?.lastUse = clock
    }

    mutating func drop(pid: pid_t, window: CGWindowID) {
        entries[Key(pid: pid, window: window)] = nil
    }

    /// A ⌘⇥'s re-reads, applied: the ones used are touched, the dropped ones go, and a stall pauses
    /// the pid's re-reads.
    /// The `standIns` (windows whose AXWindows element was contradicted) aren't touched: a contradicted
    /// read never refreshes a kept entry, so it ages out unless a read accepts the window again.
    mutating func apply(_ result: RereadResult, pid: pid_t, standIns: Set<CGWindowID> = []) {
        for window in result.used where !standIns.contains(window) { touch(pid: pid, window: window) }
        for window in result.dropped.keys { drop(pid: pid, window: window) }
        if result.stalled { paused.insert(pid) }
    }

    /// A new read-ahead: stalled pids are re-read again.
    mutating func resumeAll() {
        paused = []
    }

    /// After a ⌘⇥: drops the elements of windows not in `windowNumbers` (the raw window list, by
    /// pid: a pid missing from it has no windows left), and, when the spaces were read (`shown`, every
    /// window in any space's shown list), puts to sleep those whose window is neither `listed` by
    /// AXWindows nor shown, and wakes the rest. Returns how many were dropped.
    @discardableResult
    mutating func prune(windowNumbers: [pid_t: Set<CGWindowID>], shown: Set<CGWindowID>?,
                        listed: [pid_t: Set<CGWindowID>]) -> Int {
        var dropped = 0
        for key in Array(entries.keys) {
            guard windowNumbers[key.pid]?.contains(key.window) == true else {
                entries[key] = nil
                dropped += 1
                continue
            }
            guard let shown else { continue }
            entries[key]?.dormant = !(shown.contains(key.window) || listed[key.pid]?.contains(key.window) == true)
        }
        return dropped
    }

    /// How many are kept, and how many of them are dormant.
    var counts: (kept: Int, dormant: Int) { (entries.count, entries.values.count(where: \.dormant)) }

    mutating func remove(pid: pid_t) {
        entries = entries.filter { $0.key.pid != pid }
        paused.remove(pid)
        pending[pid] = nil
    }

    mutating func reset() {
        entries = [:]
        paused = []
        pending = [:]
    }

    // MARK: - Re-reading

    /// What one kept element said when re-read: the window ID first (it must be the window's), then
    /// its role and pid, then its title.
    enum RereadAnswer: Sendable, Equatable {
        /// Still that window's element: its title, read now (empty when it has none).
        case window(title: String)
        /// `kAXErrorInvalidUIElement`: dropped.
        case invalid
        /// Another window's ID, no window role, or another pid: dropped.
        case mismatch
        /// The ID call failed otherwise: not shown this time, kept.
        case unverified
        /// The app didn't answer in time (`.cannotComplete`).
        case stalled
        /// The slice ran out during it.
        case late
    }

    /// What a read's re-reads gave.
    struct RereadResult: Sendable, Equatable {
        /// The windows read, marked `isRemote`: AXWindows didn't list them, so `AXWindowIDCheck` maps
        /// one only to a window in a shown list (rule 5), and none feeds `refine`, the veto or the
        /// AXMinimized check. Not minimized (a minimized window is in AXWindows), and without a frame.
        var windows: [AccessibilityWindow] = []
        var used: [CGWindowID] = []
        var dropped: [CGWindowID: DropReason] = [:]
        /// Elements asked about, verified, and left unverified.
        var tried = 0
        var valid = 0
        var unverified = 0
        /// A re-read stalled: they stopped there, and the app's read stands with what it has; the
        /// pid's re-reads pause until the next read-ahead.
        var stalled = false
    }

    /// A read's windows once its kept elements were re-read: AXWindows' elements, then the re-read
    /// ones. A stand-in that came back valid replaces its contradicted AXWindows element, whose reported
    /// ID is cleared, so only the kept element reports that window (rule 3) and it maps as a remote one
    /// (rule 5; never `refine`, the veto or the AXMinimized check). A contradicted element without a
    /// valid stand-in stays as it was; the snapshot contradicts it again, so the window is untitled.
    static func merge(_ axWindows: [AccessibilityWindow], _ result: RereadResult,
                      contradicted: Set<CGWindowID>) -> [AccessibilityWindow] {
        let replaced = contradicted.intersection(result.used)
        let own = axWindows.map { window in
            guard let id = window.reportedWindowID, replaced.contains(id) else { return window }
            var cleared = window
            cleared.reportedWindowID = nil
            return cleared
        }
        return own + result.windows
    }

    /// Which element an action (raise, unminimize, W) uses for `window`: the AXWindows element whose
    /// ID the check accepted (`accepted`, in the elements' order), or else the kept element, re-verified
    /// by the caller. Never an AXWindows element whose ID wasn't accepted (a contradicted one).
    enum ActionSource: Equatable {
        case axWindows(Int)
        case kept
    }

    static func actionSource(accepted: [CGWindowID?], window: CGWindowID) -> ActionSource {
        accepted.firstIndex(of: window).map(ActionSource.axWindows) ?? .kept
    }

    /// Re-reads `kept` (`rereads`) one at a time until `isPast` says the slice is spent. Stops at the
    /// first stall or late answer; what was read until then is kept.
    static func reread(_ kept: [(window: CGWindowID, handle: KeptHandle)], isPast: () -> Bool,
                       read: (KeptHandle, CGWindowID) -> RereadAnswer) -> RereadResult {
        var result = RereadResult()
        rereads: for (window, handle) in kept {
            guard !isPast() else { break rereads }
            result.tried += 1
            switch read(handle, window) {
            case let .window(title):
                result.valid += 1
                result.used.append(window)
                var element = AccessibilityWindow(frame: .null, isMinimized: false, title: title,
                                                  reportedWindowID: window)
                element.isRemote = true
                result.windows.append(element)
            case .invalid: result.dropped[window] = .invalid
            case .mismatch: result.dropped[window] = .mismatch
            case .unverified: result.unverified += 1
            case .stalled:
                result.stalled = true
                break rereads
            case .late: break rereads
            }
        }
        return result
    }
}

/// One ⌘⇥'s kept-element counts, for its debug line (never a window or an app).
nonisolated struct KeptCounts: Sendable, Equatable {
    var read = 0
    var valid = 0
    var invalid = 0
    var mismatch = 0
    var unverified = 0
    var stalled = 0

    mutating func add(_ result: KeptElements.RereadResult) {
        read += result.tried
        valid += result.valid
        invalid += result.dropped.values.count { $0 == .invalid }
        mismatch += result.dropped.values.count { $0 == .mismatch }
        unverified += result.unverified
        if result.stalled { stalled += 1 }
    }

    /// Another app's counts, added.
    mutating func add(_ other: KeptCounts) {
        read += other.read
        valid += other.valid
        invalid += other.invalid
        mismatch += other.mismatch
        unverified += other.unverified
        stalled += other.stalled
    }

    /// "Kept elements: R read, V valid; dropped I invalid, M mismatched; U unverified; S stalled".
    var line: String {
        "Kept elements: \(read) read, \(valid) valid; dropped \(invalid) invalid, \(mismatch) mismatched; "
            + "\(unverified) unverified; \(stalled) stalled"
    }
}

/// Whether Windows mode keeps AXWindows' elements to re-read windows that left this desktop
/// (`KeptElements`). Not a private API of its own, but gated like them: macOS 27, and the window IDs
/// (`AXWindowIDGate`), as every kept element is used by its ID alone. Off, AXWindows' elements aren't kept:
/// a window that leaves this desktop is untitled until a sweep finds it.
nonisolated enum KeptElementsGate {
    static let supportedMajors = 27...27

    enum Status: String, Sendable {
        case available, untestedMacOS, noWindowIDs
    }

    /// The gate (`PrivateAPIGate.order`; no kill switch or symbol of its own), then the window IDs.
    static func status(osMajor: Int, windowIDs: Bool) -> Status {
        // Only the version can block here; the other two cases are mapped fail-closed, never trapped.
        guard PrivateAPIGate.order(killSwitch: false, osSupported: supportedMajors.contains(osMajor)) == nil
        else { return .untestedMacOS }
        return windowIDs ? .available : .noWindowIDs
    }
}
