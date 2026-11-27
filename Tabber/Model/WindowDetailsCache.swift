import Foundation

/// Each app's last good Accessibility read, standing in for an app that's late.
/// Entries last `lifetime`; one read without titles doesn't serve a read that needs
/// them. Each is the read of one launch of the app (its pid and launch date), so a pid
/// reused by a new process never gets its predecessor's windows. `reset()` empties it and
/// starts a new epoch, so a read that began before can't refill it (titles leave memory when
/// Windows mode is turned off). It also keeps how far the remote sweeps got (`remote`) and the
/// kept elements (`kept`), per pid and launch: they outlive an entry's minute, go with `reset()`,
/// and are forgotten for a pid that quit (`forgetRemote`).
nonisolated struct WindowDetailsCache: Sendable {
    /// One app's read and when it was made.
    struct Entry: Sendable, Equatable {
        var windows: [AccessibilityWindow]
        var at: Date
        var hasTitles: Bool
        /// The launch date of the app read; nil when it wasn't known.
        var launchDate: Date? = nil
    }

    /// How long an entry stands in, in seconds.
    static let lifetime: TimeInterval = 60
    private(set) var entries: [pid_t: Entry] = [:]
    private(set) var epoch = 0
    /// How far the remote sweeps got (`RemoteWindowScan`).
    private(set) var remote = RemoteScanCache()
    /// The windows' elements kept for re-reading (`KeptElements`). Handles only, never a title.
    private(set) var kept = KeptElements()

    mutating func store(_ windows: [AccessibilityWindow], pid: pid_t, launchDate: Date? = nil, at date: Date,
                        hasTitles: Bool, epoch: Int) {
        guard epoch == self.epoch else { return }
        entries[pid] = Entry(windows: windows, at: date, hasTitles: hasTitles, launchDate: launchDate)
    }

    /// The pid's read, if it's recent, has titles when they're needed, and was of the launch
    /// `launchDate` names (an entry of another launch, or of an unknown one when a date is
    /// given, is another process's).
    func lookup(_ pid: pid_t, launchDate: Date? = nil, now: Date, needTitles: Bool) -> [AccessibilityWindow]? {
        guard let entry = entries[pid], entry.launchDate == launchDate,
              now.timeIntervalSince(entry.at) < Self.lifetime, entry.hasTitles || !needTitles
        else { return nil }
        return entry.windows
    }

    /// Of `pids`, the ones with no usable entry younger than `olderThan`, in order. `launchDates`
    /// are the apps' now: an entry of another launch is no use.
    func needsReading(_ pids: [pid_t], launchDates: [pid_t: Date] = [:], now: Date, olderThan age: TimeInterval,
                      needTitles: Bool) -> [pid_t] {
        pids.filter { pid in
            guard let entry = entries[pid], entry.launchDate == launchDates[pid] else { return true }
            return now.timeIntervalSince(entry.at) >= age || (needTitles && !entry.hasTitles)
        }
    }

    /// When the oldest entry expires, the time for the next purge; nil when empty, so
    /// nothing has to run while there's nothing to forget.
    var nextExpiry: Date? {
        entries.values.lazy.map(\.at).min()?.addingTimeInterval(Self.lifetime)
    }

    mutating func purge(now: Date) {
        entries = entries.filter { now.timeIntervalSince($0.value.at) < Self.lifetime }
    }

    mutating func remove(_ pid: pid_t) {
        entries[pid] = nil
    }

    mutating func reset() {
        entries = [:]
        remote.reset()
        kept.reset()
        epoch += 1
    }

    /// Runs `body` on the kept elements; nothing (nil) when `epoch` is stale: a read or sweep begun
    /// before a reset can't refill them.
    mutating func updateKept<Result>(epoch: Int, _ body: (inout KeptElements) -> Result) -> Result? {
        guard epoch == self.epoch else { return nil }
        return body(&kept)
    }

    /// The pid's sweep state for that launch, if any.
    func remoteState(_ pid: pid_t, launchDate: Date?) -> RemoteWindowScan.State? {
        remote.state(pid, launchDate: launchDate)
    }

    /// Runs `body` on the pid's sweep state for that launch (`RemoteScanCache.update`); nothing
    /// (nil) when `epoch` is stale: a sweep or read begun before a reset can't refill it.
    mutating func updateRemote<Result>(_ pid: pid_t, launchDate: Date?, epoch: Int,
                                       _ body: (inout RemoteWindowScan.State) -> Result) -> Result? {
        guard epoch == self.epoch else { return nil }
        return remote.update(pid, launchDate: launchDate, epoch: remote.epoch, body)
    }

    /// A pid that quit: its sweep state and kept elements go too (a failed read keeps them, as
    /// `remove` does).
    mutating func forgetRemote(_ pid: pid_t) {
        remote.remove(pid)
        kept.remove(pid: pid)
    }
}
