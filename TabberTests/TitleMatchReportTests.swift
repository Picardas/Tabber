import CoreGraphics
import Foundation
import Testing
@testable import Tabber

@Suite struct TitleMatchReportTests {
    /// An element with an accepted ID (`id`), or none.
    private func ax(_ id: CGWindowID?, title: String = "") -> AccessibilityWindow {
        AccessibilityWindow(frame: windowFrame(100), isMinimized: false, title: title, reportedWindowID: id, windowID: id)
    }

    private func report(_ windows: [ClassifiedWindow], _ details: [pid_t: [AccessibilityWindow]]) -> TitleMatchReport {
        TitleMatchReport(all: windows, listed: Set(windows.map(\.window.number)),
                         details: WindowDetailsSnapshot(windows: details))
    }

    @Test func everyWindowMatchedIsCountedAndOnlyTheTitledOnesAreTitled() {
        let windows = [classified(5, pid: 1, .visible, x: 100), classified(6, pid: 1, .visible, x: 600),
                       classified(7, pid: 2, .visible, x: 100)]
        let counts = report(windows, [1: [ax(6, title: "Ideas"), ax(5, title: "Notes")], 2: [ax(7)]])
        #expect(counts == TitleMatchReport(windows: 3, accessibilityWindows: 3, apps: 2, ofReadApps: 3, matched: 3,
                                           titled: 2, untitled: [TitleMatchReport.UntitledMatch(window: 7, viaKept: false)]))
    }

    // The by-ID rate: elements whose ID failed leave their windows unmatched, whatever the frames.
    @Test func elementsWithoutAnAcceptedIDLowerTheRate() {
        let windows = [classified(5, pid: 1, .visible, x: 100), classified(6, pid: 1, .visible, x: 100),
                       classified(7, pid: 1, .visible, x: 600)]
        let counts = report(windows, [1: [ax(nil, title: "A"), ax(nil, title: "B"), ax(7, title: "C")]])
        #expect(counts.matched == 1)
        #expect(counts.ofReadApps == 3)
        #expect(counts.titled == 1)
    }

    @Test func remoteElementsAreCountedApart() {
        var elsewhere = ax(6, title: "Elsewhere")
        elsewhere.isRemote = true
        var unmapped = ax(nil)
        unmapped.isRemote = true
        let windows = [classified(5, pid: 1, .visible, x: 100), classified(6, pid: 1, .otherDesktop, x: 600)]
        var details = WindowDetailsSnapshot(windows: [1: [ax(5, title: "Here"), elsewhere, unmapped]])
        details.remoteRereads = 2
        let counts = TitleMatchReport(all: windows, listed: [5, 6], details: details)
        #expect(counts == TitleMatchReport(windows: 2, accessibilityWindows: 1, apps: 1, ofReadApps: 2, matched: 2,
                                           titled: 2, remoteWindows: 2, remoteMatched: 1, remoteRereads: 2))
    }

    // 1.1.2's debug line: a window matched by ID whose element's title was empty, and by what.
    @Test func matchedWindowsWithEmptyTitlesAreListed() {
        var kept = ax(6)
        kept.isRemote = true
        let windows = [classified(5, pid: 1, .visible, x: 100), classified(6, pid: 1, .fullScreen, x: 600)]
        let counts = TitleMatchReport(all: windows, listed: [5, 6],
                                      details: WindowDetailsSnapshot(windows: [1: [ax(5), kept]]))
        #expect(counts.untitled == [TitleMatchReport.UntitledMatch(window: 5, viaKept: false),
                                    TitleMatchReport.UntitledMatch(window: 6, viaKept: true)])
        #expect(counts.untitled.map(\.line) == ["Titles: window 5 matched by AXWindows, title empty",
                                                "Titles: window 6 matched by a kept element, title empty"])
    }

    @Test func anAppNotReadIsCountedOnlyAmongTheWindows() {
        let counts = report([classified(5, pid: 1, .visible, x: 100)], [:])
        #expect(counts == TitleMatchReport(windows: 1, accessibilityWindows: 0, apps: 0, ofReadApps: 0, matched: 0,
                                           titled: 0))
    }

    @Test func nothingListedAndNothingReadCountsNothing() {
        #expect(report([], [:]) == TitleMatchReport(windows: 0, accessibilityWindows: 0, apps: 0, ofReadApps: 0,
                                                    matched: 0, titled: 0))
    }

    @Test func onlyListedWindowsAreCounted() {
        let windows = [classified(5, pid: 1, .visible, x: 100), classified(6, pid: 1, .minimized, x: 100)]
        let counts = TitleMatchReport(all: windows, listed: [5],
                                      details: WindowDetailsSnapshot(windows: [1: [ax(5, title: "A"), ax(6)]]))
        #expect(counts.windows == 1)
        #expect(counts.ofReadApps == 1)
        #expect(counts.matched == 1)
    }

    @Test func theSnapshotKeepsTheInputsOnlyInWindowsModeWithARead() {
        let launched = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let windows = [WindowInfo(ownerPID: 1, bounds: windowFrame(100), number: 5)]
        let element = AccessibilityWindow(frame: windowFrame(100), isMinimized: false, title: "Notes", reportedWindowID: 5)
        let details = WindowDetailsSnapshot(windows: [1: [element]], launchDates: [1: launched], windowNumbers: [1: [5]])
        func take(_ policy: VisibilityPolicy, _ details: WindowDetailsSnapshot?) -> SwitcherSnapshot.Result {
            SwitcherSnapshot.take(windows: windows, apps: [AppInfo(pid: 1, launchDate: launched)], frontmost: nil,
                                  mru: MRUList(), screens: [CGRect(x: 0, y: 0, width: 1470, height: 956)],
                                  policy: policy, spaces: nil, ownPID: 99, now: launched, details: details)
        }
        #expect(take(VisibilityPolicy(allWindows: true), details).titleMatch?.report.titled == 1)
        #expect(take(VisibilityPolicy(allWindows: true), nil).titleMatch == nil)
        #expect(take(VisibilityPolicy(), details).titleMatch == nil)
    }
}
