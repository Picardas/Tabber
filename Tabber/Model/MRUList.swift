import Foundation

/// Apps by most recent activation, most recent first.
nonisolated struct MRUList: Sendable, Equatable {
    private(set) var pids: [pid_t] = []

    /// `seed` is most recent first; duplicates keep their first position.
    init(seed: [pid_t] = []) {
        var seen = Set<pid_t>()
        pids = seed.filter { seen.insert($0).inserted }
    }

    mutating func activated(_ pid: pid_t) {
        pids.removeAll { $0 == pid }
        pids.insert(pid, at: 0)
    }

    /// Adds the apps not yet listed at the end, so apps never seen activating
    /// keep a stable place instead of following the window stacking. With
    /// launch dates they go oldest first, as natively: apps opened in the
    /// background line up in the order they were opened. Apps without a date
    /// follow, in the given order.
    mutating func appendNew(_ candidates: [pid_t], launchDates: [pid_t: Date] = [:]) {
        var known = Set(pids)
        let new = candidates.filter { known.insert($0).inserted }
        pids += new.enumerated()
            .sorted { lhs, rhs in
                switch (launchDates[lhs.element], launchDates[rhs.element]) {
                case let (left?, right?) where left != right: left < right
                case (_?, nil): true
                case (nil, _?): false
                default: lhs.offset < rhs.offset
                }
            }
            .map(\.element)
    }

    mutating func removed(_ pid: pid_t) {
        pids.removeAll { $0 == pid }
    }

    /// `candidates` sorted by recency; ones never activated keep their
    /// relative order after the rest.
    func ordered(_ candidates: [pid_t]) -> [pid_t] {
        let rank = Dictionary(pids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return candidates.enumerated()
            .sorted { lhs, rhs in
                (rank[lhs.element] ?? Int.max, lhs.offset) < (rank[rhs.element] ?? Int.max, rhs.offset)
            }
            .map(\.element)
    }
}
