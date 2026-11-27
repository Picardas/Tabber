import CoreGraphics
import Foundation

/// The all-windows mode's items and labels.
nonisolated enum WindowItems {
    /// Caps for a runaway app: windows past them can't be reached from the switcher.
    /// Well under Accessibility's 128 windows read per app, and one layer per item.
    /// They count windows only: Windows mode has no app items, and Apps mode, which lists
    /// every app (those without windows too) by its one item, isn't capped.
    static let maximumPerApp = 64
    static let maximumItems = 256

    /// One item per listed window: recently used off-screen windows (full-screen,
    /// other desktops, minimized, hidden) interleave ahead of older current-space
    /// windows in MRU order, while preserving current-space front-to-back z-order
    /// and keeping same-app visible windows before off-screen ones. The leading
    /// app's frontmost window comes first, as the frontmost app does per app, so
    /// one ⌘⇥ means "the previous window". Windows only: an app with no window
    /// listed (one still opening its first, or with none) is left to Apps mode.
    /// Each app is cut to `maximumPerApp` windows first, so one
    /// runaway app can't crowd the others out, then the list to `maximumItems`;
    /// the leading item is always kept. When `windowlessApps` is given, running
    /// apps with no window in `all` follow as `.app` items in MRU order (with
    /// `leader` still first when it's one of them).
    static func order(windows all: [ClassifiedWindow], mru: MRUList, leader: pid_t?,
                      windowlessApps: [pid_t] = []) -> [SwitcherItemID] {
        // An app's floating panels (an inspector, a palette) aren't windows to switch to while it has a
        // normal one; only an app with nothing else (Phone's call panel) is listed by its panel.
        let normalApps = Set(all.filter { $0.window.layer == 0 }.map(\.window.ownerPID))
        let windows = all.filter { $0.window.layer == 0 || !normalApps.contains($0.window.ownerPID) }
        let onscreen = windows.filter { $0.state == .visible }
        let offscreen = windows.filter { $0.state != .visible }
        var firstSeen: [pid_t] = []
        var seen = Set<pid_t>()
        for window in onscreen + offscreen where seen.insert(window.window.ownerPID).inserted {
            firstSeen.append(window.window.ownerPID)
        }
        let rank = Dictionary(mru.ordered(firstSeen).enumerated().map { ($1, $0) },
                              uniquingKeysWith: { first, _ in first })
        var runningMax = 0
        var visibleRank: [pid_t: Int] = [:]
        var keyed: [(window: ClassifiedWindow, rank: Int, isOffscreen: Int, offset: Int)] = []
        keyed.reserveCapacity(onscreen.count + offscreen.count)
        for (offset, window) in onscreen.enumerated() {
            let pid = window.window.ownerPID
            runningMax = max(runningMax, rank[pid] ?? .max)
            visibleRank[pid] = runningMax
            keyed.append((window, runningMax, 0, offset))
        }
        for (offset, window) in offscreen.enumerated() {
            let pid = window.window.ownerPID
            let effectiveRank = max(rank[pid] ?? .max, visibleRank[pid] ?? 0)
            keyed.append((window, effectiveRank, 1, offset))
        }
        let ordered = keyed
            .sorted { ($0.rank, $0.isOffscreen, $0.offset) < ($1.rank, $1.isOffscreen, $1.offset) }
            .map(\.window)
        var perApp: [pid_t: Int] = [:]
        var items = ordered.compactMap { classified -> SwitcherItemID? in
            let pid = classified.window.ownerPID
            perApp[pid, default: 0] += 1
            // Each app's first windows in list order (its front one first).
            return perApp[pid]! <= maximumPerApp ? .window(pid, classified.window.number) : nil
        }
        if !windowlessApps.isEmpty {
            let windowedPIDs = Set(all.map(\.window.ownerPID))
            var seenWindowless = Set<pid_t>()
            let missing = windowlessApps.filter { !windowedPIDs.contains($0) && seenWindowless.insert($0).inserted }
            items.append(contentsOf: mru.ordered(missing).map(SwitcherItemID.app))
        }
        if let leader, let index = items.firstIndex(where: { $0.pid == leader }) {
            items.insert(items.remove(at: index), at: 0)
        }
        // The leader is first, so the cap never drops it.
        return Array(items.prefix(maximumItems))
    }

    /// The names shown: the window's title when there is one; else the app's
    /// name when it has one item, or the name and its window's place among the
    /// app's items ("Notes 2"), counted from 1 in the list's order, put together
    /// by `numbered` (the user's language by default; tests pass their own, so they
    /// don't depend on the language they run in).
    static func labels(for items: [SwitcherItemID], appNames: [pid_t: String], titles: [CGWindowID: String],
                       numbered: (String, Int) -> String = numberedName) -> [String] {
        var counts: [pid_t: Int] = [:]
        for item in items { counts[item.pid, default: 0] += 1 }
        var seen: [pid_t: Int] = [:]
        return items.map { item in
            let name = appNames[item.pid] ?? ""
            seen[item.pid, default: 0] += 1
            guard let id = item.windowID else { return name }
            if let title = titles[id], !title.isEmpty { return title }
            return counts[item.pid] == 1 ? name : numbered(name, seen[item.pid] ?? 1)
        }
    }

    /// An untitled window's label in the user's language: "Notes 2" in English.
    static func numberedName(_ name: String, _ number: Int) -> String {
        String(localized: "\(name) \(number)",
               comment: "Windows mode: an untitled window's label, the app's name and its window number among that app's windows, e.g. \"Notes 2\".")
    }
}
