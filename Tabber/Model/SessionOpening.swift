import CoreGraphics
import Foundation

/// The decisions of a session's read at ⌘⇥ (`SwitcherController.readSession`), pure, so they're tested:
/// which apps the Accessibility read asks, the launch dates it's recorded against, what the session opens
/// on once the snapshot is taken, and what the kept elements are checked against. The controller keeps
/// the system reads, the waits and the signposts.
nonisolated enum SessionOpening {
    /// The apps an Accessibility read asks (`VisibilityPolicy.detailsRead` says whether there is one:
    /// titles for Windows mode, and minimized windows told from other desktops' when the window server's
    /// spaces aren't there and either can be listed): switchable apps with a user window, most recently
    /// used first. The read checks the permission itself.
    static func detailsPIDs(windows: [WindowInfo], apps: [AppInfo], mru: MRUList, ownPID: pid_t) -> [pid_t] {
        let switchable = Set(apps.filter { AppFilter.isSwitchable($0, ownPID: ownPID) }.map(\.pid))
        let pids = Set(windows.filter(\.isUserWindow).map(\.ownerPID)).intersection(switchable)
        return mru.ordered(Array(pids))
    }

    /// The session's apps' launch dates, which a read is recorded against (`WindowDetailsSnapshot.launchDates`):
    /// an app without one is left out, and a pid listed twice keeps its first.
    static func launchDates(_ apps: [AppInfo]) -> [pid_t: Date] {
        Dictionary(apps.compactMap { app in app.launchDate.map { (app.pid, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    /// What a session opens on.
    struct Listing: Sendable, Equatable {
        var items: [SwitcherItemID]
        /// The item standing for the app in front, when it's listed first (its frontmost window in the
        /// all-windows mode): `SwitcherState` then selects the next item.
        var frontmost: SwitcherItemID?
        /// The listed windows' titles only: the caps can leave some of the snapshot's out.
        var titles: [CGWindowID: String]
        /// The listed apps, whose running applications the session keeps.
        var apps: Set<pid_t>
    }

    /// The listing from the snapshot. An overlay or accessory app in front doesn't count: the last
    /// regular app does, found the same way the snapshot ordered its items (`AppFilter.effectiveFrontmost`).
    static func listing(_ snapshot: SwitcherSnapshot.Result, allWindows: Bool, frontmost: AppInfo?, apps: [AppInfo],
                        ownPID: pid_t, includeWindowlessApps: Bool = false) -> Listing {
        let leader = AppFilter.effectiveFrontmost(frontmost, apps: apps, mru: snapshot.mru, ownPID: ownPID)
        let windowedPIDs = Set(snapshot.windows.map(\.window.ownerPID))
        let windowlessApps = includeWindowlessApps ? snapshot.items.filter { !windowedPIDs.contains($0) } : []
        let items: [SwitcherItemID] = allWindows
            ? WindowItems.order(windows: snapshot.windows, mru: snapshot.mru, leader: leader?.pid,
                                windowlessApps: windowlessApps)
            : snapshot.items.map(SwitcherItemID.app)
        let listedWindows = Set(items.compactMap(\.windowID))
        let leading = items.first.flatMap { $0.pid == leader?.pid ? $0 : nil }
        return Listing(items: items, frontmost: leading, titles: snapshot.titles.filter { listedWindows.contains($0.key) },
                       apps: Set(snapshot.items))
    }

    /// What the kept elements are checked against after the snapshot (`WindowDetails.noteSession`).
    struct KeptCheck: Sendable, Equatable {
        /// This ⌘⇥'s raw window list, by owner.
        var numbers: [pid_t: Set<CGWindowID>]
        /// Every window in a shown list of any space; nil without a fresh spaces read.
        var shown: Set<CGWindowID>?
        /// Per app read, the window IDs its AXWindows elements reported (remote ones left out).
        var listed: [pid_t: Set<CGWindowID>]
    }

    /// The check, in the all-windows mode with a read; nil otherwise.
    static func keptCheck(allWindows: Bool, numbers: [pid_t: Set<CGWindowID>], spaces: SpaceSnapshot?,
                          details: WindowDetailsSnapshot?) -> KeptCheck? {
        guard allWindows, let details else { return nil }
        let shown = spaces.flatMap { spaces in
            spaces.isStale ? nil : spaces.shown.values.reduce(into: Set<CGWindowID>()) { $0.formUnion($1) }
        }
        return KeptCheck(numbers: numbers, shown: shown,
                         listed: details.windows.mapValues { Set($0.filter { !$0.isRemote }.compactMap(\.reportedWindowID)) })
    }
}
