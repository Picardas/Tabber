import CoreGraphics

/// Why Windows mode's windows did or didn't get titles, as counts only: never a
/// title or an app. Built from what `WindowMatcher` matches, without reading anything.
nonisolated struct TitleMatchReport: Sendable, Equatable {
    /// The listed windows (W).
    var windows: Int
    /// The AXWindows elements read (A), from `apps` apps (P).
    var accessibilityWindows: Int
    var apps: Int
    /// Listed windows of the apps read (R): the ones that could have been matched.
    var ofReadApps: Int
    /// Of those, the ones matched by an accepted window ID, titled or not (M). M of R is the
    /// rate at which IDs work on real apps.
    var matched: Int
    /// Listed windows labeled with a title (T).
    var titled: Int
    /// The elements found through a remote token (X), and the listed windows matched to one (Y):
    /// windows on other desktops and in full screen.
    var remoteWindows = 0
    var remoteMatched = 0
    /// Learned remote elements re-read for this ⌘⇥ (Z).
    var remoteRereads = 0
    /// Listed windows matched by ID whose element's title was empty, and whether that element was
    /// a kept or remote one, for the debug log ("Titles: window W matched by …, title empty").
    var untitled: [UntitledMatch] = []

    struct UntitledMatch: Sendable, Equatable {
        var window: CGWindowID
        var viaKept: Bool

        var line: String { "Titles: window \(window) matched by \(viaKept ? "a kept element" : "AXWindows"), title empty" }
    }

    /// What the report is counted from, kept by the snapshot so the counting
    /// can wait until the session has opened.
    struct Inputs: Sendable, Equatable {
        var all: [ClassifiedWindow]
        var listed: Set<CGWindowID>
        var details: WindowDetailsSnapshot

        var report: TitleMatchReport { TitleMatchReport(all: all, listed: listed, details: details) }
    }
}

nonisolated extension TitleMatchReport {
    /// `all` is every classified window; the counts are of the `listed` ones.
    init(all: [ClassifiedWindow], listed: Set<CGWindowID>, details: WindowDetailsSnapshot) {
        windows = listed.count
        accessibilityWindows = details.windows.values.reduce(0) { $0 + $1.count(where: { !$0.isRemote }) }
        remoteWindows = details.windows.values.reduce(0) { $0 + $1.count(where: \.isRemote) }
        remoteRereads = details.remoteRereads
        apps = details.windows.count
        ofReadApps = 0
        matched = 0
        titled = 0
        for (pid, accessibility) in details.windows {
            let own = all.map(\.window).filter { $0.ownerPID == pid }
            let pairs = WindowMatcher.match(own, accessibility)
            for window in own where listed.contains(window.number) {
                ofReadApps += 1
                guard let index = pairs[window.number] else { continue }
                matched += 1
                if accessibility[index].isRemote { remoteMatched += 1 }
                if !accessibility[index].title.isEmpty {
                    titled += 1
                } else {
                    untitled.append(UntitledMatch(window: window.number, viaKept: accessibility[index].isRemote))
                }
            }
        }
    }
}
