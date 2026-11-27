import CoreGraphics
import Foundation

/// The apps one switcher session lists, from one snapshot of the system.
nonisolated enum SwitcherSnapshot {
    /// How long after launch an app counts as launching once it has finished: the window
    /// settings don't leave it out yet, as its windows may still be on their way.
    static let launchGrace: TimeInterval = 3

    /// What one snapshot gives a session.
    struct Result: Sendable, Equatable {
        var items: [pid_t]
        /// The MRU list with the apps seen for the first time added at its end.
        var mru: MRUList
        /// The listed apps' windows that `policy` includes, front to back, with
        /// their states (for restoring on switch, and the all-windows mode).
        var windows: [ClassifiedWindow]
        /// The listed windows' titles, from Accessibility when it was read.
        var titles: [CGWindowID: String] = [:]
        /// What counts how many of the listed windows got titles and why the rest
        /// didn't (Windows mode with a read), counted only when asked (`TitleMatchReport`).
        var titleMatch: TitleMatchReport.Inputs?
        /// Accessibility windows whose reported ID contradicted the rest (`AXWindowIDCheck`).
        var idContradictions = 0
        /// What each contradiction was, and which space its window is on, for the debug log.
        var contradictionNotes: [ContradictionNote] = []
        /// Per app read, the windows an AXWindows element (not a kept or remote one) maps to by an
        /// accepted ID: the only ones whose elements this ⌘⇥ may keep (`WindowDetails.noteSession`), so
        /// a contradicted element is never kept.
        var acceptedAX: [pid_t: Set<CGWindowID>] = [:]
        /// Per app read, its listed windows in a shown list of a space that isn't current (another
        /// desktop, or full screen) that AXWindows doesn't map, empty when there are none: what a
        /// remote sweep looks for and ⌘⇥ re-reads (`RemoteWindowScan.plan`). Windows mode with a
        /// fresh spaces read only.
        var unexplained: [pid_t: Set<CGWindowID>] = [:]
        /// How the windows in a full list only were decided, for the "Phantoms" log line.
        var phantoms = PhantomReport()
        /// Whether the tags' sanity checks ran (tags read in time, or found filtered, lists fresh).
        var tagsChecked = false
        /// The tags' failed sanity check, if one failed: this ⌘⇥ went without tags, and the caller
        /// counts it (`WindowTagsCheck.Tally`).
        var tagsFailure: WindowTagsCheck.Failure?
    }

    /// The session's items, and the MRU list with apps seen for the first time
    /// added at its end, in launch order (`byLaunch`; seeding at Tabber's start
    /// passes false: see `mruOrder`). Apps mode lists every app, as natively, less what
    /// the settings leave out (`AppFilter.listedApps`); Windows mode lists windows only,
    /// so its items are the apps with a listed window. `policy` chooses which windows
    /// count. `spaces` nil means the window server's lists aren't available: minimized
    /// and other-desktop windows then count as one, unless `details` (an Accessibility
    /// read) tells them apart. `details` also gives the titles. The spaces' tags decide the windows
    /// in a full list only (`WindowClassifier`), `stageManager` says whether they may drop one, and
    /// a window `details` maps is never dropped (the veto).
    static func take(
        windows: [WindowInfo],
        apps: [AppInfo],
        frontmost: AppInfo?,
        mru: MRUList,
        screens: [CGRect],
        policy: VisibilityPolicy,
        spaces: SpaceSnapshot?,
        ownPID: pid_t,
        now: Date,
        byLaunch: Bool = true,
        details: WindowDetailsSnapshot? = nil,
        stageManager: StageManagerState = .off,
        includeWindowlessApps: Bool = false
    ) -> Result {
        // The frontmost app is read just after the running ones, so it may have only just launched.
        let apps = frontmost.map { front in apps.contains { $0.pid == front.pid } ? apps : apps + [front] } ?? apps
        // Accessibility's window IDs are used only once checked against this list (`AXWindowIDCheck`).
        // Tags as read; whether they're usable waits for the sanity checks below.
        let tagsRead = spaces.map { $0.tagsStatus == .usable && !$0.isStale } ?? false
        // A read found filtered this ⌘⇥ counts as a structural failure (`WindowTagsCheck.Tally`).
        let tagsFiltered = spaces.map { $0.tagsStatus == .filtered && !$0.isStale } ?? false
        let checked = details.map { validated($0, windows: windows, apps: apps, spaces: spaces, tagsRead: tagsRead) }
        let validDetails = checked?.details
        // What a read made anyway maps by ID (Windows mode's titles): for the sanity check against
        // `AXMinimized`, and the veto. Nothing is read for either, and AXWindows' elements only: a
        // remote element never decides whether a window is real.
        var axMinimized: [CGWindowID: Bool] = [:]
        for (pid, elements) in validDetails?.windows ?? [:] {
            let pairs = WindowMatcher.match(windows.filter { $0.ownerPID == pid }, elements, includeRemote: false)
            for (number, index) in pairs { axMinimized[number] = elements[index].isMinimized }
        }
        var tagsFailure: WindowTagsCheck.Failure? = tagsFiltered ? .filtered : nil
        if tagsRead, let spaces {
            // Only the windows that could be listed, as the classifier sees them: never Tabber's own,
            // an accessory app's (WindowManager's), or one that isn't a candidate.
            let candidates = WindowClassifier(spaces: spaces, screens: screens,
                                              evidence: WindowClassifier.Evidence(stageManager: stageManager))
            let switchable = Set(apps.filter { AppFilter.isSwitchable($0, ownPID: ownPID) }.map(\.pid))
            let checked = Set(windows.filter { window in
                window.number != 0 && window.layer == 0 && switchable.contains(window.ownerPID)
                    && candidates.isCandidate(window)
            }.map(\.number))
            let hidden = Dictionary(apps.map { ($0.pid, $0.isHidden) }, uniquingKeysWith: { first, _ in first })
            let ownerIsHidden = Dictionary(
                windows.compactMap { window in hidden[window.ownerPID].map { (window.number, $0) } },
                uniquingKeysWith: { first, _ in first })
            tagsFailure = WindowTagsCheck.check(spaces, checked: checked, ownerIsHidden: ownerIsHidden,
                                                axMinimized: axMinimized)
        }
        let tagsReason = tagsFiltered ? WindowTags.Status.filtered.rawValue
            : tagsFailure != nil ? WindowTags.Status.sanity.rawValue
            : spaces.map { $0.isStale ? "stale lists" : $0.tagsStatus.rawValue } ?? "no lists"
        let evidence = WindowClassifier.Evidence(tagsUsable: tagsRead && tagsFailure == nil, tagsReason: tagsReason,
                                                 stageManager: stageManager, mappedByAX: Set(axMinimized.keys))
        let classification = AppFilter.classifyReporting(windows: windows, apps: apps, screens: screens, spaces: spaces,
                                                         ownPID: ownPID, evidence: evidence)
        var all = classification.windows
        if spaces == nil, let validDetails { all = WindowMatcher.refine(all, details: validDetails) }
        // Titles only for Windows mode, the only one that shows them.
        let titles = policy.allWindows ? validDetails.map { WindowMatcher.titles(for: all, details: $0) } ?? [:] : [:]
        let classified = all.filter { policy.includes($0.state) }
        var mru = mru
        let launchDates = byLaunch
            ? Dictionary(apps.compactMap { app in app.launchDate.map { (app.pid, $0) } },
                         uniquingKeysWith: { first, _ in first })
            : [:]
        mru.appendNew(mruOrder(apps: apps, windows: all, ownPID: ownPID, now: now, byLaunch: byLaunch),
                      launchDates: launchDates)
        let leader = AppFilter.effectiveFrontmost(frontmost, apps: apps, mru: mru, ownPID: ownPID)
        // Windows mode normally lists windows only; when `includeWindowlessApps` is on, running apps
        // with no user window stay reachable too (respecting hidden/minimized visibility).
        let eligible: [pid_t]
        if policy.allWindows {
            if includeWindowlessApps {
                var listPolicy = policy
                listPolicy.hideAppsWithoutWindows = false
                eligible = AppFilter.listedApps(apps: apps, windows: all, policy: listPolicy, ownPID: ownPID,
                                                frontmost: leader?.pid, isLaunching: { isLaunching($0, now: now) })
            } else {
                eligible = unique(classified.map(\.window.ownerPID))
            }
        } else {
            eligible = AppFilter.listedApps(apps: apps, windows: all, policy: policy, ownPID: ownPID,
                                            frontmost: leader?.pid, isLaunching: { isLaunching($0, now: now) })
        }
        let items = AppFilter.switcherItems(eligible: eligible, frontmost: leader, mru: mru, ownPID: ownPID)
        let listed = Set(classified.map(\.window.number))
        let titleMatch = policy.allWindows
            ? validDetails.map { TitleMatchReport.Inputs(all: all, listed: listed, details: $0) } : nil
        let notes = (checked?.notes ?? []).map { ContradictionNote(detail: $0, space: WindowSpace.of($0.reported, in: spaces)) }
        let acceptedAX = (validDetails?.windows ?? [:]).mapValues { Set($0.filter { !$0.isRemote }.compactMap(\.windowID)) }
        var unexplained: [pid_t: Set<CGWindowID>] = [:]
        if policy.allWindows, let spaces, !spaces.isStale, let validDetails {
            unexplained = Self.unexplained(classified, details: validDetails)
        }
        return Result(items: items, mru: mru, windows: classified, titles: titles.filter { listed.contains($0.key) },
                      titleMatch: titleMatch, idContradictions: checked?.contradictions ?? 0, contradictionNotes: notes,
                      acceptedAX: acceptedAX, unexplained: unexplained,
                      phantoms: classification.report, tagsChecked: tagsRead || tagsFiltered, tagsFailure: tagsFailure)
    }

    /// Of `windows` (the listed ones), per app read, those on another desktop or a full-screen
    /// space that isn't shown, with no AXWindows element mapped to them.
    static func unexplained(_ windows: [ClassifiedWindow], details: WindowDetailsSnapshot) -> [pid_t: Set<CGWindowID>] {
        var result: [pid_t: Set<CGWindowID>] = [:]
        for (pid, elements) in details.windows {
            let own = windows.filter { $0.window.ownerPID == pid }
            let mapped = WindowMatcher.match(own.map(\.window), elements, includeRemote: false)
            let elsewhere = own.filter { ($0.state == .otherDesktop || $0.state == .fullScreen) && mapped[$0.window.number] == nil }
                .map(\.window.number)
            result[pid] = Set(elsewhere)
        }
        return result
    }

    /// `details` with its window IDs checked against the window list, the lists and, when they
    /// were read in time (`tagsRead`), the tags.
    static func validated(_ details: WindowDetailsSnapshot, windows: [WindowInfo], apps: [AppInfo],
                          spaces: SpaceSnapshot?, tagsRead: Bool = false)
        -> (details: WindowDetailsSnapshot, contradictions: Int, notes: [AXWindowIDCheck.Contradiction]) {
        let launchDates = Dictionary(apps.compactMap { app in app.launchDate.map { (app.pid, $0) } },
                                     uniquingKeysWith: { first, _ in first })
        let shown = spaces.map { $0.shown.values.reduce(into: Set<CGWindowID>()) { $0.formUnion($1) } }
        // A window with unreadable tags (no bit 32) says nothing either way.
        let minimizedTags = tagsRead
            ? spaces?.tags.filter { WindowTags.isReadable($0.value) }.mapValues { WindowTags.has(WindowTags.minimized, in: $0) }
            : nil
        let context = AXWindowIDCheck.Context(numbers: details.windowNumbers, windows: windows, shown: shown,
                                              minimizedTags: minimizedTags)
        return AXWindowIDCheck.validate(details, launchDates: launchDates, context: context)
    }

    /// Every switchable app, in the order it joins the MRU list when first seen, whether or
    /// not the settings list it, so its place doesn't depend on them: apps with a window
    /// front to back, then the rest. At a session (`byLaunch`) `appendNew` lines new ones up
    /// by launch date, so an app opened in the background, or still launching, joins at the
    /// end, as natively. Seeding at Tabber's start (`byLaunch` false) has only the window
    /// stacking to go on, and nothing for apps without a window on screen: the more recently
    /// launched of those is taken as the more recently used, so Finder, open since login,
    /// goes last, as natively when it's the least recently used. Apps still launching go
    /// after them, in launch order.
    static func mruOrder(apps: [AppInfo], windows: [ClassifiedWindow], ownPID: pid_t, now: Date,
                         byLaunch: Bool) -> [pid_t] {
        let withWindows = unique(windows.map(\.window.ownerPID))
        var seen = Set(withWindows), firsts = Set<pid_t>()
        let rest = apps.filter { app in
            firsts.insert(app.pid).inserted && AppFilter.isSwitchable(app, ownPID: ownPID) && seen.insert(app.pid).inserted
        }
        guard !byLaunch else { return withWindows + rest.map(\.pid) }
        let launching = rest.filter { isLaunching($0, now: now) }
        let settled = rest.filter { !isLaunching($0, now: now) }
        return withWindows + byDate(settled, newestFirst: true) + byDate(launching, newestFirst: false)
    }

    /// `apps` by launch date, those without one after, each keeping its order among equals.
    private static func byDate(_ apps: [AppInfo], newestFirst: Bool) -> [pid_t] {
        apps.enumerated()
            .sorted { lhs, rhs in
                switch (lhs.element.launchDate, rhs.element.launchDate) {
                case let (left?, right?) where left != right: newestFirst ? left > right : left < right
                case (_?, nil): true
                case (nil, _?): false
                default: lhs.offset < rhs.offset
                }
            }
            .map(\.element.pid)
    }

    private static func unique(_ pids: [pid_t]) -> [pid_t] {
        var seen = Set<pid_t>()
        return pids.filter { seen.insert($0).inserted }
    }

    static func isLaunching(_ app: AppInfo, now: Date) -> Bool {
        guard app.isFinishedLaunching else { return true }
        guard let launchDate = app.launchDate else { return false }
        let age = now.timeIntervalSince(launchDate)
        return age >= 0 && age < launchGrace
    }
}

/// Where a window is, by the spaces read, for the debug log.
nonisolated enum WindowSpace: String, Sendable, Equatable {
    case current, otherDesktop = "other desktop", fullScreen = "full-screen space", none = "no shown list",
         unknown = "no spaces read"

    static func of(_ window: CGWindowID, in spaces: SpaceSnapshot?) -> WindowSpace {
        guard let spaces, !spaces.isStale else { return .unknown }
        let on = spaces.shown.filter { $0.value.contains(window) }.map(\.key)
        if on.contains(where: spaces.current.contains) { return .current }
        if on.contains(where: spaces.fullScreen.contains) { return .fullScreen }
        return on.isEmpty ? .none : .otherDesktop
    }
}

/// One contradiction (`AXWindowIDCheck.Contradiction`) with where its window is.
nonisolated struct ContradictionNote: Sendable, Equatable {
    var detail: AXWindowIDCheck.Contradiction
    var space: WindowSpace

    /// "Window IDs: contradicted: element reports W (…); its frame matches window X (…); W is on …".
    var line: String { "Window IDs: contradicted: \(detail.description); \(detail.reported) is on: \(space.rawValue)" }
}
