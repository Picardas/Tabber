import CoreGraphics
import Foundation
import Testing
@testable import Tabber

/// The decisions of the read at ⌘⇥ (`SessionOpening`), as they were in `SwitcherController.readSession`.
@Suite struct SessionOpeningTests {
    private let ownPID: pid_t = 99
    private let launched = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func window(_ pid: pid_t, _ number: CGWindowID, layer: Int = 0) -> WindowInfo {
        WindowInfo(ownerPID: pid, layer: layer, bounds: windowFrame(CGFloat(number) * 10), number: number)
    }

    @Test func theDetailsReadAsksSwitchableAppsWithAUserWindowMostRecentFirst() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2), AppInfo(pid: 3, isRegular: false), AppInfo(pid: ownPID),
                    AppInfo(pid: 4), AppInfo(pid: 5, isTerminated: true)]
        let windows = [window(1, 11), window(2, 21), window(3, 31), window(ownPID, 91), window(5, 51),
                       window(4, 41, layer: 25)]
        let pids = SessionOpening.detailsPIDs(windows: windows, apps: apps, mru: MRUList(seed: [2, 1]), ownPID: ownPID)
        // 3 is an accessory app, 99 Tabber, 5 has quit, and 4's only window is a status item's.
        #expect(pids == [2, 1])
    }

    @Test func launchDatesArePassedThroughAndAnAppWithoutOneIsLeftOut() {
        let apps = [AppInfo(pid: 1, launchDate: launched), AppInfo(pid: 2),
                    AppInfo(pid: 1, launchDate: launched + 5), AppInfo(pid: 3, launchDate: launched + 9)]
        #expect(SessionOpening.launchDates(apps) == [1: launched, 3: launched + 9])
    }

    @Test func appsModeListsTheSnapshotsAppsAndTheOneInFrontLeads() {
        let snapshot = SwitcherSnapshot.Result(items: [1, 2, 3], mru: MRUList(seed: [1, 2, 3]), windows: [])
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2), AppInfo(pid: 3)]
        let listing = SessionOpening.listing(snapshot, allWindows: false, frontmost: AppInfo(pid: 1), apps: apps,
                                             ownPID: ownPID)
        #expect(listing.items == [.app(1), .app(2), .app(3)])
        #expect(listing.frontmost == .app(1))
        #expect(listing.apps == [1, 2, 3])
        #expect(listing.titles.isEmpty)
    }

    @Test func anAccessoryAppInFrontLeavesTheLastRegularAppLeading() {
        let snapshot = SwitcherSnapshot.Result(items: [1, 2], mru: MRUList(seed: [1, 2]), windows: [])
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2), AppInfo(pid: 7, isRegular: false)]
        let listing = SessionOpening.listing(snapshot, allWindows: false, frontmost: AppInfo(pid: 7, isRegular: false),
                                             apps: apps, ownPID: ownPID)
        #expect(listing.frontmost == .app(1))
    }

    @Test func whenTheFirstItemIsntTheAppInFrontNothingLeads() {
        // The app in front isn't listed (no windows, and that toggle off): the first item is another app.
        let snapshot = SwitcherSnapshot.Result(items: [2, 3], mru: MRUList(seed: [1, 2, 3]), windows: [])
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2), AppInfo(pid: 3)]
        let listing = SessionOpening.listing(snapshot, allWindows: false, frontmost: AppInfo(pid: 1), apps: apps,
                                             ownPID: ownPID)
        #expect(listing.frontmost == nil)
    }

    @Test func windowsModeListsWindowsWithTheirTitlesAndTheFrontWindowLeads() {
        let windows = [classified(11, pid: 1, .visible), classified(21, pid: 2, .visible), classified(12, pid: 1, .visible)]
        var snapshot = SwitcherSnapshot.Result(items: [1, 2], mru: MRUList(seed: [1, 2]), windows: windows)
        snapshot.titles = [11: "Notes", 21: "Page", 999: "Not listed"]
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2)]
        let listing = SessionOpening.listing(snapshot, allWindows: true, frontmost: AppInfo(pid: 1), apps: apps,
                                             ownPID: ownPID)
        #expect(listing.items == WindowItems.order(windows: windows, mru: snapshot.mru, leader: 1))
        #expect(listing.items.first == .window(1, 11))
        #expect(listing.frontmost == .window(1, 11))
        #expect(listing.titles == [11: "Notes", 21: "Page"])
        #expect(listing.apps == [1, 2])
    }

    @Test func windowsModeWithoutTitlesKeepsNone() {
        let windows = [classified(11, pid: 1, .visible), classified(21, pid: 2, .visible)]
        let snapshot = SwitcherSnapshot.Result(items: [1, 2], mru: MRUList(seed: [1, 2]), windows: windows)
        let listing = SessionOpening.listing(snapshot, allWindows: true, frontmost: AppInfo(pid: 1),
                                             apps: [AppInfo(pid: 1), AppInfo(pid: 2)], ownPID: ownPID)
        #expect(listing.titles.isEmpty)
        #expect(listing.items.count == 2)
    }

    @Test func windowsModeIncludesWindowlessAppsOnlyWhenRequested() {
        let windows = [classified(11, pid: 1, .visible)]
        let snapshot = SwitcherSnapshot.Result(items: [7, 1, 8], mru: MRUList(seed: [7, 1, 8]), windows: windows)
        let apps = [AppInfo(pid: 1), AppInfo(pid: 7), AppInfo(pid: 8)]

        let defaultListing = SessionOpening.listing(snapshot, allWindows: true, frontmost: AppInfo(pid: 7), apps: apps,
                                                    ownPID: ownPID)
        #expect(defaultListing.items == [.window(1, 11)])
        #expect(defaultListing.frontmost == nil)

        let included = SessionOpening.listing(snapshot, allWindows: true, frontmost: AppInfo(pid: 7), apps: apps,
                                              ownPID: ownPID, includeWindowlessApps: true)
        #expect(included.items == [.app(7), .window(1, 11), .app(8)])
        #expect(included.frontmost == .app(7))
        #expect(included.apps == [1, 7, 8])
    }

    /// The listing feeds `SwitcherState`: forward selects the item after the leading one, backward the last.
    @Test(arguments: [1, 2, 5]) func theFirstSelectionForwardAndBackward(count: Int) {
        let pids = (1...count).map { pid_t($0) }
        let snapshot = SwitcherSnapshot.Result(items: pids, mru: MRUList(seed: pids), windows: [])
        let listing = SessionOpening.listing(snapshot, allWindows: false, frontmost: AppInfo(pid: 1),
                                             apps: pids.map { AppInfo(pid: $0) }, ownPID: ownPID)
        for backward in [false, true] {
            var state = SwitcherState(timing: .test)
            _ = state.handle(.open(items: listing.items, frontmost: listing.frontmost, backward: backward), at: 0)
            let expected = backward ? count - 1 : min(1, count - 1)
            #expect(state.selection == expected, "backward \(backward), \(count) apps")
        }
    }

    @Test func theKeptCheckIsMadeOnlyInWindowsModeWithARead() {
        let details = WindowDetailsSnapshot(windows: [1: []])
        #expect(SessionOpening.keptCheck(allWindows: false, numbers: [:], spaces: nil, details: details) == nil)
        #expect(SessionOpening.keptCheck(allWindows: true, numbers: [:], spaces: nil, details: nil) == nil)
    }

    @Test func theKeptCheckTakesTheShownListsAndLeavesRemoteElementsOut() {
        let near = AccessibilityWindow(frame: windowFrame(1), isMinimized: false, title: "", reportedWindowID: 11)
        var remote = AccessibilityWindow(frame: windowFrame(2), isMinimized: false, title: "", reportedWindowID: 12)
        remote.isRemote = true
        let unreported = AccessibilityWindow(frame: windowFrame(3), isMinimized: false, title: "")
        let details = WindowDetailsSnapshot(windows: [1: [near, remote, unreported]])
        let spaces = SpaceSnapshot(current: [1], shown: [1: [11, 30], 2: [12]], all: [1: [11, 30, 40], 2: [12]])
        let check = SessionOpening.keptCheck(allWindows: true, numbers: [1: [11, 12, 40]], spaces: spaces, details: details)
        #expect(check == SessionOpening.KeptCheck(numbers: [1: [11, 12, 40]], shown: [11, 12, 30], listed: [1: [11]]))
        var stale = spaces
        stale.isStale = true
        #expect(SessionOpening.keptCheck(allWindows: true, numbers: [:], spaces: stale, details: details)?.shown == nil)
        #expect(SessionOpening.keptCheck(allWindows: true, numbers: [:], spaces: nil, details: details)?.shown == nil)
    }
}
