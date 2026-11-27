import CoreGraphics
import Foundation

/// Which apps and windows the switcher lists, and in what order.
nonisolated enum AppFilter {
    /// Apps with a window `policy` lists, in front-to-back order of their
    /// frontmost such window. `spaces` nil (the window server's lists
    /// unavailable or turned off) makes minimized and other-desktop windows
    /// one case, listed when either setting is on.
    static func eligible(
        windows: [WindowInfo],
        apps: [AppInfo],
        screens: [CGRect],
        policy: VisibilityPolicy,
        spaces: SpaceSnapshot?,
        ownPID: pid_t
    ) -> [pid_t] {
        var seen = Set<pid_t>()
        return classify(windows: windows, apps: apps, screens: screens, spaces: spaces, ownPID: ownPID)
            .compactMap { classified in
                let pid = classified.window.ownerPID
                return policy.includes(classified.state) && seen.insert(pid).inserted ? pid : nil
            }
    }

    /// Every user window of a switchable app with its state, front to back;
    /// helper windows are left out. `evidence` (the tags, and the veto of a read made anyway) decides the
    /// windows in a full list only (`WindowClassifier`).
    static func classify(
        windows: [WindowInfo],
        apps: [AppInfo],
        screens: [CGRect],
        spaces: SpaceSnapshot?,
        ownPID: pid_t,
        evidence: WindowClassifier.Evidence = WindowClassifier.Evidence()
    ) -> [ClassifiedWindow] {
        classifyReporting(windows: windows, apps: apps, screens: screens, spaces: spaces, ownPID: ownPID,
                          evidence: evidence).windows
    }

    /// `classify`, with how the windows in a full list only were decided (`PhantomReport`).
    static func classifyReporting(
        windows: [WindowInfo],
        apps: [AppInfo],
        screens: [CGRect],
        spaces: SpaceSnapshot?,
        ownPID: pid_t,
        evidence: WindowClassifier.Evidence = WindowClassifier.Evidence()
    ) -> (windows: [ClassifiedWindow], report: PhantomReport) {
        let appsByPID = Dictionary(apps.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let classifier = WindowClassifier(spaces: spaces, screens: screens, evidence: evidence)
        var report = PhantomReport()
        let all: [ClassifiedWindow] = windows.compactMap { window in
            guard classifier.isCandidate(window), let app = appsByPID[window.ownerPID],
                  isSwitchable(app, ownPID: ownPID)
            else { return nil }
            let verdict = classifier.verdict(of: window, appIsHidden: app.isHidden)
            if let note = verdict.note { report.record(note) }
            return verdict.state == .helper ? nil : ClassifiedWindow(window: window, state: verdict.state)
        }
        // A window shaped like a sheet stays if an Accessibility read made anyway maps it as one of the
        // app's AXWindows (`mappedByAX`): a real window centered over a bigger one (TB3). A sheet never is:
        // its role is AXSheet, and the read keeps AXWindow elements only. Without that read, geometry decides.
        let kept = all.indices.compactMap { index -> ClassifiedWindow? in
            let window = all[index].window
            let parent = all[(index + 1)...].first { $0.window.ownerPID == window.ownerPID }
            let looksLikeSheet = parent.map { isSheet(window, over: $0.window) } == true
            return looksLikeSheet && !evidence.mappedByAX.contains(window.number) ? nil : all[index]
        }
        return (kept, report)
    }

    /// The windows whose tags the spaces read may want (`SpacesReader`): the switchable apps'
    /// layer-0 user windows, front to back. The read keeps those in a full list only, and a
    /// sample of shown ones for the sanity checks.
    static func tagCandidates(windows: [WindowInfo], apps: [AppInfo], ownPID: pid_t) -> [CGWindowID] {
        let switchable = Set(apps.filter { isSwitchable($0, ownPID: ownPID) }.map(\.pid))
        return windows.filter { $0.isUserWindow && $0.layer == 0 && $0.number != 0 && switchable.contains($0.ownerPID) }
            .map(\.number)
    }

    /// Small layer-0 windows (`< WindowInfo.minimumSize`, `>= WindowClassifier.minimumShownSize`) of
    /// switchable apps, front to back. Only queried when Stage Manager isn't ruled out so bit 7 can
    /// tell status/overlay bars (such as Safari's 20 pt link-hover bar) from strip thumbnails.
    static func smallShownTagCandidates(windows: [WindowInfo], apps: [AppInfo], ownPID: pid_t) -> [CGWindowID] {
        let switchable = Set(apps.filter { isSwitchable($0, ownPID: ownPID) }.map(\.pid))
        return windows.filter {
            !$0.isUserWindow && $0.layer == 0 && $0.alpha > 0 && $0.number != 0
                && $0.bounds.width >= WindowClassifier.minimumShownSize
                && $0.bounds.height >= WindowClassifier.minimumShownSize
                && switchable.contains($0.ownerPID)
        }.map(\.number)
    }

    /// How far off center a sheet may be over its parent, for rounding.
    static let sheetCenterTolerance: CGFloat = 1

    /// A sheet (a Save dialog) is its own window to the window server, drawn just in front
    /// of its parent and centered on it (27.2: 390×218 centered on a 586×488 TextEdit
    /// window). It's part of that window, not one to switch to. `parent` is the app's
    /// next window behind it. Geometry alone can't tell a sheet from a real window placed
    /// centered over a bigger one, so `classifyReporting` keeps one Accessibility maps as a window.
    static func isSheet(_ window: WindowInfo, over parent: WindowInfo) -> Bool {
        let inner = window.bounds, outer = parent.bounds
        return window.ownerPID == parent.ownerPID && window.layer == 0 && parent.layer == 0
            && outer.contains(inner) && inner.width < outer.width && inner.height < outer.height
            && abs(inner.midX - outer.midX) <= sheetCenterTolerance
    }

    /// Apps mode's apps, as the native switcher lists them (measured on macOS 27.2): every
    /// switchable app, with or without windows (Finder showing only the desktop, Preview
    /// with none open), less what the settings leave out:
    /// - a hidden app without *Hidden apps*, whatever windows it has;
    /// - an app whose windows are all left out (all minimized without *Minimized windows*,
    ///   say), unless it's still launching (`isLaunching`): more may be on the way.
    ///
    /// An app with no windows is never left out by the window settings, only by
    /// `hideAppsWithoutWindows` (*Apps with no open windows* unchecked, Plan 2b): then an app
    /// with no window at all (none `classify` keeps, so a closed window it keeps doesn't count,
    /// while a minimized, hidden, other-desktop or full-screen one does, whatever the toggles)
    /// is left out, unless it's still launching or it's `frontmost`. Finder is no exception (the
    /// owner, 23 Nov 2026). `windows` are every user window (`classify`), front to back; apps
    /// with a listed one come first, in that order, then the rest in `apps` order.
    static func listedApps(apps: [AppInfo], windows: [ClassifiedWindow], policy: VisibilityPolicy, ownPID: pid_t,
                           frontmost: pid_t? = nil, isLaunching: (AppInfo) -> Bool) -> [pid_t] {
        // Only switchable apps get an entry, so neither loop lists an accessory app, a quit
        // one or Tabber, even from windows that didn't come through `classify` (which drops them too).
        let shown = Dictionary(apps.filter { isSwitchable($0, ownPID: ownPID) }
                                   .map { ($0.pid, policy.showHidden || !$0.isHidden) },
                               uniquingKeysWith: { first, _ in first })
        var hasWindows = Set<pid_t>(), seen = Set<pid_t>(), listed: [pid_t] = []
        for classified in windows {
            let pid = classified.window.ownerPID
            hasWindows.insert(pid)
            if policy.includes(classified.state), shown[pid] == true, seen.insert(pid).inserted { listed.append(pid) }
        }
        // As `classify` does, an app listed twice is taken as its first entry.
        var firsts = Set<pid_t>()
        func keptWithoutWindows(_ app: AppInfo) -> Bool {
            !policy.hideAppsWithoutWindows || app.pid == frontmost || isLaunching(app)
        }
        for app in apps where firsts.insert(app.pid).inserted && isSwitchable(app, ownPID: ownPID)
            && shown[app.pid] == true
            && (hasWindows.contains(app.pid) ? isLaunching(app) : keptWithoutWindows(app))
            && seen.insert(app.pid).inserted {
            listed.append(app.pid)
        }
        return listed
    }

    /// The listed apps by most recent use, with the frontmost app first when
    /// it's one of them.
    static func switcherItems(eligible: [pid_t], frontmost: AppInfo?, mru: MRUList, ownPID: pid_t) -> [pid_t] {
        guard let frontmost, isSwitchable(frontmost, ownPID: ownPID), eligible.contains(frontmost.pid) else {
            return mru.ordered(eligible)
        }
        return [frontmost.pid] + mru.ordered(eligible.filter { $0 != frontmost.pid })
    }

    /// The app the switcher treats as frontmost: the frontmost app, or when
    /// that's not one it lists (an accessory app or overlay, or Tabber itself),
    /// the most recently active app that is, as the Dock still treats that one
    /// as active. Nil when there's none.
    static func effectiveFrontmost(_ frontmost: AppInfo?, apps: [AppInfo], mru: MRUList, ownPID: pid_t) -> AppInfo? {
        if let frontmost, isSwitchable(frontmost, ownPID: ownPID) { return frontmost }
        let byPID = Dictionary(apps.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        return mru.pids.lazy.compactMap { byPID[$0] }.first { isSwitchable($0, ownPID: ownPID) && !$0.isHidden }
    }

    /// A regular app (one with a Dock icon) that's still running and isn't Tabber.
    static func isSwitchable(_ app: AppInfo, ownPID: pid_t) -> Bool {
        app.isRegular && !app.isTerminated && app.pid != ownPID
    }
}
