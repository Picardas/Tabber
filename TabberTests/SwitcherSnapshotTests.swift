import CoreGraphics
import Foundation
import Testing
@testable import Tabber

private nonisolated let ownPID: pid_t = 999
private let screen = CGRect(x: 0, y: 0, width: 1470, height: 923)
private let available = PanelPlacement.availableSize(screenFrame: screen, topInset: 0)
private nonisolated let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func win(_ pid: pid_t, layer: Int = 0, onscreen: Bool = true) -> WindowInfo {
    WindowInfo(ownerPID: pid, layer: layer, bounds: CGRect(x: 100, y: 100, width: 800, height: 600), isOnscreen: onscreen)
}

private func snapshot(
    _ windows: [WindowInfo], apps: [AppInfo] = [], frontmost: AppInfo?, mru: MRUList = MRUList(),
    otherSpaces: Bool = false
) -> (items: [pid_t], mru: MRUList, windows: [ClassifiedWindow]) {
    var all = apps
    for pid in windows.map(\.ownerPID) + [frontmost?.pid].compactMap(\.self) where !all.contains(where: { $0.pid == pid }) {
        all.append(frontmost?.pid == pid ? frontmost ?? AppInfo(pid: pid) : AppInfo(pid: pid))
    }
    let result = SwitcherSnapshot.take(windows: windows, apps: all, frontmost: frontmost, mru: mru, screens: [screen],
                                       policy: .all(otherSpaces), spaces: nil, ownPID: ownPID, now: now)
    return (result.items, result.mru, result.windows)
}

private func launching(_ pid: pid_t, age: TimeInterval?, finished: Bool = true) -> AppInfo {
    AppInfo(pid: pid, launchDate: age.map { now.addingTimeInterval(-$0) }, isFinishedLaunching: finished)
}

// 24 apps with ordinary windows, as in the mirror team's stress test.
private let others = (1...24).map { win(pid_t($0)) }

@Suite struct SnapshotWindowLevelTests {
    /// The row flip: Phone's only window is at the modal-panel level while it's frontmost and at 0 otherwise.
    @Test func aFrontmostAppWhoseOnlyWindowIsAModalPanelIsListed() {
        let phone: pid_t = 25
        var mru = MRUList(seed: Array(1...25).map { pid_t($0) })
        mru.activated(1)
        let journalFront = snapshot(others + [win(phone)], frontmost: AppInfo(pid: 1), mru: mru)
        mru = journalFront.mru
        mru.activated(phone)
        let phoneFront = snapshot([win(phone, layer: 8)] + others, frontmost: AppInfo(pid: phone), mru: mru)
        mru = phoneFront.mru
        mru.activated(2)
        let notesFront = snapshot([win(2)] + others + [win(phone)], frontmost: AppInfo(pid: 2), mru: mru)

        let sessions = [journalFront.items, phoneFront.items, notesFront.items]
        #expect(sessions.map(\.count) == [25, 25, 25])
        #expect(phoneFront.items.first == phone)
        let sizes = sessions.map { SwitcherLayout(count: $0.count, available: available).iconSize }
        #expect(Set(sizes).count == 1, "icon sizes per session: \(sizes)")
    }

    /// A window at another level isn't one of the app's windows; the app is still listed, as
    /// any app with no windows is. An app whose only window is a panel (3 or 8) is listed by it.
    @Test(arguments: [-1, 0, 1, 3, 8, 9, 19, 20, 23, 24, 25, 101])
    func onlyNormalToModalPanelLevelsCount(layer: Int) {
        let result = snapshot([win(1), win(5, layer: layer)], frontmost: AppInfo(pid: 1))
        #expect(result.windows.contains { $0.window.ownerPID == 5 } == (0...8).contains(layer))
        #expect(result.items == [1, 5])
    }

    @Test(arguments: [3, 8])
    func offscreenPanelsDontCount(layer: Int) {
        let result = snapshot([win(1), win(5, layer: layer, onscreen: false)], frontmost: AppInfo(pid: 1),
                              otherSpaces: true)
        #expect(result.windows.map(\.window.ownerPID) == [1])
        #expect(result.items == [1, 5])
    }
}

@Suite struct SnapshotLaunchTests {
    /// Maps launched and frontmost before its first window is on screen.
    @Test func aFrontmostAppStillOpeningItsFirstWindowIsListed() {
        let maps: pid_t = 26
        let items = snapshot(others, frontmost: launching(maps, age: 0.4, finished: false),
                             mru: MRUList(seed: [maps] + (1...24).map { pid_t($0) })).items
        #expect(items.first == maps)
        #expect(items.count == 25)
    }

    @Test func theCountDoesNotDependOnWhenTheSnapshotIsTaken() {
        let maps: pid_t = 26
        let mru = MRUList(seed: [maps] + (1...24).map { pid_t($0) })
        let before = snapshot(others, frontmost: launching(maps, age: 0.4, finished: false), mru: mru).items
        let after = snapshot([win(maps)] + others, frontmost: launching(maps, age: 1.5), mru: mru).items
        #expect(before == after)
        #expect(SwitcherLayout(count: before.count, available: available)
                == SwitcherLayout(count: after.count, available: available))
    }

    /// The grace keeps a launching app whose windows the settings would all leave out (its one
    /// window still off screen, say); an app with no windows is listed launching or not.
    @Test(arguments: [
        (0.0, true), (1, true), (2.999, true), (3, false), (10, false), (-0.001, false), (-60, false),
    ] as [(TimeInterval, Bool)])
    func aFinishedLaunchCountsForThreeSeconds(age: TimeInterval, listed: Bool) {
        let items = snapshot([win(1), win(7, onscreen: false)], frontmost: launching(7, age: age)).items
        #expect(items == (listed ? [7, 1] : [1]))
        #expect(snapshot([win(1)], frontmost: launching(7, age: age)).items == [7, 1])
    }

    @Test(arguments: [nil, 0, 3600] as [TimeInterval?])
    func anUnfinishedLaunchCountsWhateverItsDate(age: TimeInterval?) {
        #expect(snapshot([win(1), win(7, onscreen: false)], frontmost: launching(7, age: age, finished: false)).items
            == [7, 1])
    }

    @Test func noLaunchDateIsNotRecent() {
        #expect(snapshot([win(1), win(7, onscreen: false)], frontmost: launching(7, age: nil)).items == [1])
        #expect(!SwitcherSnapshot.isLaunching(AppInfo(pid: 7), now: now))
    }

    @Test(arguments: [
        AppInfo(pid: 7, isRegular: false, launchDate: now, isFinishedLaunching: false),
        AppInfo(pid: 7, isTerminated: true, launchDate: now, isFinishedLaunching: false),
        AppInfo(pid: ownPID, launchDate: now, isFinishedLaunching: false),
        AppInfo(pid: 7, isHidden: true, launchDate: now, isFinishedLaunching: false),
    ])
    func onlyASwitchableShownAppIsListedWhileLaunching(frontmost: AppInfo) {
        #expect(snapshot([win(1)], frontmost: frontmost).items == [1])
        #expect(snapshot([win(1), win(frontmost.pid, onscreen: false)], frontmost: frontmost).items == [1])
    }

    /// Frontmost first still wins over the end.
    @Test func aLaunchingFrontmostAppLeads() {
        let result = snapshot([win(1), win(2)], apps: [AppInfo(pid: 6)], frontmost: launching(7, age: 0.25, finished: false),
                              mru: MRUList(seed: [1, 2, 6]))
        #expect(result.items == [7, 1, 2, 6])
    }

    @Test func aLaunchingAppWithAWindowIsListedOnce() {
        let items = snapshot([win(1), win(7)], frontmost: launching(7, age: 0.1, finished: false)).items
        #expect(items == [7, 1])
    }
}

@Suite struct SnapshotOrderTests {
    @Test func neverActivatedAppsKeepTheirOrderAcrossSessions() {
        let first = snapshot([win(1), win(7), win(8)], frontmost: AppInfo(pid: 1), mru: MRUList(seed: [1]))
        let second = snapshot([win(1), win(8), win(7)], frontmost: AppInfo(pid: 1), mru: first.mru)
        #expect(first.items == [1, 7, 8])
        #expect(second.items == first.items)
    }

    @Test func newAppsJoinTheEndInWindowOrder() {
        let input = MRUList(seed: [1, 2])
        let result = snapshot([win(9), win(2), win(1), win(6)], frontmost: AppInfo(pid: 1), mru: input)
        #expect(result.items == [1, 2, 9, 6])
        #expect(result.mru.pids == [1, 2, 9, 6])
        #expect(input.pids == [1, 2])
    }

    @Test func activationStillMovesAnAppToTheFront() {
        var mru = snapshot([win(1), win(7), win(8)], frontmost: AppInfo(pid: 1), mru: MRUList(seed: [1])).mru
        mru.activated(8)
        mru.activated(1)
        #expect(snapshot([win(1), win(7), win(8)], frontmost: AppInfo(pid: 1), mru: mru).items == [1, 8, 7])
    }

    @Test func appsNoLongerRunningArentListedEvenIfKnown() {
        let result = snapshot([win(1)], frontmost: AppInfo(pid: 1), mru: MRUList(seed: [5, 1, 6]))
        #expect(result.items == [1])
        #expect(result.mru.pids == [5, 1, 6])
    }

    @Test func aReusedPIDJoinsAgainAtTheEnd() {
        var mru = snapshot([win(1), win(7), win(8)], frontmost: AppInfo(pid: 1), mru: MRUList(seed: [1])).mru
        mru.removed(7)
        #expect(snapshot([win(1), win(7), win(8)], frontmost: AppInfo(pid: 1), mru: mru).items == [1, 8, 7])
    }
}

@Suite struct SnapshotDesktopTests {
    /// The user's spec: with the setting off, a full-screen app's desktop lists only that app.
    @Test func aFullScreenAppListsOnlyItselfByDefault() {
        let windows = [win(1), win(2, onscreen: false), win(3, onscreen: false)]
        #expect(snapshot(windows, frontmost: AppInfo(pid: 1), mru: MRUList(seed: [1, 2, 3])).items == [1])
        #expect(snapshot(windows, frontmost: AppInfo(pid: 1), mru: MRUList(seed: [1, 2, 3]), otherSpaces: true).items
                == [1, 2, 3])
    }
}

@Suite struct SnapshotFuzzTests {
    @Test(arguments: 0..<300)
    func theInvariantsHoldForEverySeed(seed: Int) {
        var random = Generator(state: UInt64(seed) &+ 7)
        let layers = [-1, 0, 0, 0, 3, 8, 9, 20, 25]
        let pids = (1...8).map { pid_t($0) } + [ownPID]
        let apps = pids.filter { _ in !random.chance(8) }.map { pid in
            AppInfo(pid: pid, isRegular: !random.chance(5), isHidden: random.chance(6), isTerminated: random.chance(10),
                    launchDate: random.chance(3) ? nil : now.addingTimeInterval(Double(random.next(80) - 10) / 10),
                    isFinishedLaunching: !random.chance(5))
        }
        let windows = (0..<random.next(14)).map { _ in
            WindowInfo(ownerPID: pids[random.next(pids.count)], layer: layers[random.next(layers.count)],
                       alpha: random.chance(8) ? 0 : 1,
                       bounds: CGRect(x: Double(random.next(3000) - 1500), y: 100,
                                      width: Double(random.next(900)), height: Double(random.next(700))),
                       isOnscreen: !random.chance(3))
        }
        let frontmost = random.chance(6) || apps.isEmpty ? nil : apps[random.next(apps.count)]
        let input = MRUList(seed: pids.filter { _ in random.chance(2) }.shuffled(using: &random))
        let otherSpaces = random.chance(2)

        let result = SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: frontmost, mru: input,
                                           screens: [screen], policy: .all(otherSpaces), spaces: nil, ownPID: ownPID,
                                           now: now)
        let (items, mru) = (result.items, result.mru)

        func plausible(_ window: WindowInfo) -> Bool {
            window.layer == 0 && window.bounds.width >= 100 && window.bounds.height >= 100
                && screen.intersects(window.bounds)
        }
        // A window the switcher counts at all (without the spaces: on screen, or a plausible off-screen one)…
        func isWindow(_ window: WindowInfo) -> Bool { window.isUserWindow && (window.isOnscreen || plausible(window)) }
        // …and one the settings list.
        func counts(_ window: WindowInfo) -> Bool { isWindow(window) && (window.isOnscreen || otherSpaces) }
        func shouldList(_ app: AppInfo) -> Bool {
            let own = windows.filter { $0.ownerPID == app.pid }
            return AppFilter.isSwitchable(app, ownPID: ownPID) && (otherSpaces || !app.isHidden)
                && (own.contains(where: counts) || !own.contains(where: isWindow) || SwitcherSnapshot.isLaunching(app, now: now))
        }
        #expect(Set(items).count == items.count, "duplicates in \(items)")
        #expect(!items.contains(ownPID))
        // Every app the rules list, and only those.
        #expect(Set(items) == Set(apps.filter(shouldList).map(\.pid)), "listed \(items)")
        if let frontmost, items.contains(frontmost.pid) {
            #expect(items.first == frontmost.pid)
        }
        #expect(Array(mru.pids.prefix(input.pids.count)) == input.pids)
        #expect(Set(items).isSubset(of: Set(mru.pids)))
        #expect(Set(mru.pids).count == mru.pids.count)
    }
}

/// Quick taps across sessions, with the last-used order updated after each switch.
@Suite struct QuickTapCycleTests {
    private let apps = (1...5).map { win(pid_t($0)) }

    private func quickTaps(backward: Bool, count: Int) -> [pid_t] {
        var mru = MRUList(seed: [1, 2, 3, 4, 5])
        var front: pid_t = 1
        var visited: [pid_t] = []
        for _ in 0..<count {
            let shot = snapshot(apps, frontmost: AppInfo(pid: front), mru: mru)
            var state = SwitcherState(timing: .test)
            _ = state.handle(.open(items: shot.items.map(SwitcherItemID.app), frontmost: .app(front), backward: backward),
                             at: 0)
            guard case let .activate(.app(pid))? = state.handle(.tick(commandDown: false), at: 0.05).first else {
                Issue.record("no switch")
                return visited
            }
            visited.append(pid)
            mru = shot.mru
            mru.activated(pid)
            front = pid
        }
        return visited
    }

    @Test func quickShiftTabTapsCycleThroughEveryApp() {
        #expect(quickTaps(backward: true, count: 5) == [5, 4, 3, 2, 1])
    }

    @Test func quickTabTapsFlipBetweenTwo() {
        #expect(quickTaps(backward: false, count: 4) == [2, 1, 2, 1])
    }
}

@Suite struct SnapshotOverlayAndLaunchOrderTests {
    @Test func anOverlayInFrontListsAndSelectsAsTheDockDoes() {
        // An accessory app frontmost (as the Games overview once was, opened by stray test keys):
        // the last regular app still leads and the next app is selected.
        let overlay = AppInfo(pid: 70, isRegular: false)
        let mru = MRUList(seed: [70, 3, 1, 2])
        let result = snapshot([win(1), win(2), win(3)], apps: [overlay], frontmost: overlay, mru: mru)
        #expect(result.items == [3, 1, 2])
        let front = AppFilter.effectiveFrontmost(overlay, apps: [overlay, AppInfo(pid: 1), AppInfo(pid: 2), AppInfo(pid: 3)],
                                                 mru: mru, ownPID: ownPID)
        var state = SwitcherState(timing: .test)
        _ = state.handle(.open(items: result.items.map(SwitcherItemID.app), frontmost: front.map { .app($0.pid) },
                               backward: false), at: 0)
        #expect(state.selection == 1)
    }

    @Test func appsOpenedInTheBackgroundFollowInLaunchOrder() {
        let start = now.addingTimeInterval(-60)
        let dummies = [AppInfo(pid: 40, launchDate: start + 3), AppInfo(pid: 41, launchDate: start + 2),
                       AppInfo(pid: 42, launchDate: start + 1)]
        // Stacked newest first, as background launches stack.
        let result = snapshot([win(1), win(40), win(41), win(42), win(2)], apps: dummies, frontmost: AppInfo(pid: 1),
                              mru: MRUList(seed: [1, 2]))
        #expect(result.items == [1, 2, 42, 41, 40])
    }
}

@Suite struct SnapshotDetailsTests {
    private static let launched = Date(timeIntervalSinceReferenceDate: 700_000_000)
    private let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
    private let apps = [AppInfo(pid: 1, launchDate: launched), AppInfo(pid: 2, launchDate: launched)]
    private var windows: [WindowInfo] {
        [WindowInfo(ownerPID: 1, bounds: windowFrame(100), isOnscreen: true, number: 11),
         WindowInfo(ownerPID: 2, bounds: windowFrame(100), isOnscreen: false, number: 21),
         WindowInfo(ownerPID: 2, bounds: windowFrame(300), isOnscreen: false, number: 22)]
    }
    private var details: WindowDetailsSnapshot {
        WindowDetailsSnapshot(windows: [
            1: [AccessibilityWindow(frame: windowFrame(100), isMinimized: false, title: "Groceries", reportedWindowID: 11)],
            2: [AccessibilityWindow(frame: windowFrame(100), isMinimized: true, title: "Opening", reportedWindowID: 21)],
        ], launchDates: [1: Self.launched, 2: Self.launched], windowNumbers: [1: [11], 2: [21, 22]])
    }

    private func take(_ policy: VisibilityPolicy, spaces: SpaceSnapshot? = nil) -> SwitcherSnapshot.Result {
        SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: apps[0], mru: MRUList(), screens: [screen],
                              policy: policy, spaces: spaces, ownPID: 99, now: Date(), details: details)
    }

    @Test func accessibilityLetsTheSettingsActApart() {
        #expect(take(VisibilityPolicy(showMinimized: true)).windows.map(\.window.number) == [11, 21])
        #expect(take(VisibilityPolicy(allDesktops: true)).windows.map(\.window.number) == [11, 22])
    }

    @Test func onlyListedWindowsKeepTheirTitles() {
        #expect(take(VisibilityPolicy(allWindows: true)).titles == [11: "Groceries"])
        #expect(take(VisibilityPolicy(showMinimized: true, allWindows: true)).titles == [11: "Groceries", 21: "Opening"])
    }

    // Apps mode shows no titles, so it keeps none.
    @Test func appsModeKeepsNoTitles() {
        #expect(take(VisibilityPolicy(showMinimized: true)).titles.isEmpty)
    }

    @Test func theWindowServersSpacesWin() {
        let spaces = SpaceSnapshot(current: [1], shown: [1: [11], 5: [21]], all: [1: [11, 22], 5: [21]])
        #expect(take(VisibilityPolicy(showMinimized: true), spaces: spaces).windows.map(\.window.number) == [11, 22])
    }
}

/// Every app, as the native switcher lists them (measured on macOS 27.2): windowless apps
/// included, accessory apps never, the window settings narrowing the list by what they leave out.
@Suite struct SnapshotEveryAppTests {
    // 1 a window here, 2 one minimized, 3 one on another desktop, 4 one in full screen,
    // 5 hidden with a window, 6 Finder with only its 64×64 helper, 7 Preview with no windows,
    // 8 Activity Monitor with its window closed (kept, in no space's list), 9 hidden with no
    // windows, 10 an accessory app (Backdrop) with a screen-sized window.
    private static let current: UInt64 = 1, otherDesktop: UInt64 = 5, fullScreen: UInt64 = 9
    private static let spaces = SpaceSnapshot(
        current: [current], shown: [current: [11, 101], otherDesktop: [31], fullScreen: [41]],
        all: [current: [11, 21, 101], otherDesktop: [31], fullScreen: [41]], fullScreen: [fullScreen])
    private static let finder: pid_t = 6, backdrop: pid_t = 10

    private static func window(_ pid: pid_t, _ number: CGWindowID, onscreen: Bool = false,
                               bounds: CGRect = CGRect(x: 100, y: 100, width: 800, height: 600)) -> WindowInfo {
        WindowInfo(ownerPID: pid, bounds: bounds, isOnscreen: onscreen, number: number)
    }

    private static let windows = [
        window(backdrop, 101, onscreen: true, bounds: CGRect(origin: .zero, size: screen.size)),
        window(1, 11, onscreen: true), window(2, 21), window(3, 31), window(4, 41), window(5, 51),
        window(finder, 61, bounds: CGRect(x: 0, y: 423, width: 64, height: 64)), window(8, 81),
    ]
    private static let apps = (1...9).map { AppInfo(pid: pid_t($0), isHidden: [5, 9].contains($0)) }
        + [AppInfo(pid: backdrop, isRegular: false)]
    /// Finder least recently used, as in the native measurement.
    private static let mru = MRUList(seed: [1, 3, 2, 4, 5, 7, 8, 9, finder, backdrop])

    private func take(_ policy: VisibilityPolicy, frontmost: pid_t = 1, spaces: SpaceSnapshot? = spaces)
        -> SwitcherSnapshot.Result {
        SwitcherSnapshot.take(windows: Self.windows, apps: Self.apps, frontmost: Self.apps.first { $0.pid == frontmost },
                              mru: Self.mru, screens: [screen], policy: policy, spaces: spaces, ownPID: ownPID, now: now)
    }

    /// The four Show toggles from a number's bits.
    private static func policy(_ bits: Int, allWindows: Bool = false) -> VisibilityPolicy {
        VisibilityPolicy(showMinimized: bits & 1 != 0, showHidden: bits & 2 != 0, allDesktops: bits & 4 != 0,
                         allWindows: allWindows, fullScreen: bits & 8 != 0)
    }

    @Test func finderWithNoWindowsIsListedAndLeadsWhenFrontmost() {
        #expect(take(VisibilityPolicy()).items.last == Self.finder)
        #expect(take(VisibilityPolicy(), frontmost: Self.finder).items == [Self.finder, 1, 7, 8])
    }

    @Test func anAccessoryAppIsNeverListedEvenFrontmostWithAFullScreenWindow() {
        for bits in 0..<16 {
            let result = take(Self.policy(bits), frontmost: Self.backdrop)
            #expect(!result.items.contains(Self.backdrop))
            // The last regular app leads instead, as the Dock does.
            #expect(result.items.first == 1)
        }
    }

    /// Without the window server's spaces, a large window an app keeps closed can't be told
    /// from a minimized one: with both settings off it counts as left out (the README says so).
    @Test func withoutTheSpacesAKeptWindowCountsAsOffscreen() {
        #expect(take(VisibilityPolicy(), spaces: nil).items == [1, 7, Self.finder])
        #expect(take(VisibilityPolicy(showMinimized: true), spaces: nil).items == [1, 3, 2, 4, 7, 8, Self.finder])
    }

    @Test func aQuitAppIsNeverListed() {
        var apps = Self.apps
        apps[6].isTerminated = true  // Preview, with no windows
        let result = SwitcherSnapshot.take(windows: Self.windows, apps: apps, frontmost: apps[0], mru: Self.mru,
                                           screens: [screen], policy: .all(true), spaces: Self.spaces, ownPID: ownPID,
                                           now: now)
        #expect(!result.items.contains(7))
    }

    /// An app quitting mid-session goes as any does, windowless or not.
    @Test func aWindowlessAppQuittingMidSessionLeavesTheList() {
        let items = take(VisibilityPolicy()).items.map(SwitcherItemID.app)
        #expect(items == [1, 7, 8, .app(Self.finder)])
        var state = SwitcherState(timing: .test)
        _ = state.handle(.open(items: items, frontmost: 1, backward: false), at: 0)
        _ = state.handle(.tabUp, at: 0.05)
        _ = state.handle(.tick(commandDown: true), at: 0.2)
        #expect(state.handle(.appTerminated(7), at: 0.3) == [.reload(items: [1, 8, .app(Self.finder)], selection: 1)])
        #expect(state.selectedItem == 8)
    }
}

/// Where apps first join the MRU list, so their place stays put between sessions.
@Suite struct SnapshotMRUSeedTests {
    private let day: TimeInterval = 86_400

    /// At Tabber's start: apps with a window on screen by stacking, then the rest, the more
    /// recently launched first (Finder, open since login, last), then any still launching.
    @Test func seedingPutsWindowlessAppsAfterTheWindowedNewestLaunchFirst() {
        let apps = [AppInfo(pid: 6, launchDate: now - day), AppInfo(pid: 7, launchDate: now - 600),
                    AppInfo(pid: 8, launchDate: now - 60), AppInfo(pid: 9), launching(12, age: 0.25, finished: false),
                    launching(11, age: 1), AppInfo(pid: 1, launchDate: now - 30), AppInfo(pid: 2, launchDate: now - 90)]
        let windows = [win(2), win(1)]
        let seeded = SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: nil, mru: MRUList(), screens: [],
                                           policy: VisibilityPolicy(), spaces: nil, ownPID: ownPID, now: now,
                                           byLaunch: false).mru
        #expect(seeded.pids == [2, 1, 8, 7, 6, 9, 11, 12])
    }

    /// At a session: new apps, windowless or not, join the end in launch order; known ones stay.
    @Test func aSessionAppendsWindowlessAppsInLaunchOrder() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2), AppInfo(pid: 21, launchDate: now - 5),
                    AppInfo(pid: 20, launchDate: now - 50), AppInfo(pid: 22, launchDate: now - 20)]
        let result = snapshot([win(1), win(22), win(2)], apps: apps, frontmost: AppInfo(pid: 1),
                              mru: MRUList(seed: [2, 1]))
        #expect(result.mru.pids == [2, 1, 20, 22, 21])
        #expect(result.items == [1, 2, 20, 22, 21])
    }

    /// Apps the settings leave out join too, so turning a setting on later doesn't move them.
    @Test func appsLeftOutStillTakeTheirPlace() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 30, isHidden: true, launchDate: now - 50),
                    AppInfo(pid: 31, launchDate: now - 40)]
        let result = snapshot([win(1), win(31, onscreen: false)], apps: apps, frontmost: AppInfo(pid: 1),
                              mru: MRUList(seed: [1]))
        #expect(result.items == [1])
        #expect(result.mru.pids == [1, 30, 31])
    }
}

/// The caps count windows only: in Apps mode each app keeps its one item, however many
/// windows the others have.
@Suite struct SnapshotCapTests {
    @Test func everyAppKeepsItsItemWhileWindowsModeCapsWindows() {
        let finder = AppInfo(pid: 6, launchDate: now - 86_400)
        let windowed = (100..<140).map { pid_t($0) }
        let windowless = (200..<230).map { pid_t($0) }
        // 40 apps with 70 windows each (2800, over both caps), front to back by app.
        let windows = windowed.flatMap { pid in
            (0..<70).map { index in
                WindowInfo(ownerPID: pid, bounds: CGRect(x: 100 + index, y: 100, width: 800, height: 600),
                           number: CGWindowID(Int(pid) * 100 + index))
            }
        }
        let apps = windowed.map { AppInfo(pid: $0) } + windowless.map { AppInfo(pid: $0) } + [finder]
        func take(_ policy: VisibilityPolicy) -> SwitcherSnapshot.Result {
            SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: apps[0], mru: MRUList(), screens: [screen],
                                  policy: policy, spaces: nil, ownPID: ownPID, now: now)
        }
        let appsMode = take(VisibilityPolicy())
        #expect(appsMode.items.count == windowed.count + windowless.count + 1)
        #expect(appsMode.items.contains(finder.pid) && Set(windowless).isSubset(of: Set(appsMode.items)))

        let windowsMode = take(VisibilityPolicy(allWindows: true))
        let items = WindowItems.order(windows: windowsMode.windows, mru: windowsMode.mru, leader: windowed[0])
        #expect(items.count == WindowItems.maximumItems)
        #expect(items.allSatisfy { $0.windowID != nil })
        let perApp = Dictionary(grouping: items, by: \.pid).mapValues(\.count)
        #expect(perApp.values.allSatisfy { $0 <= WindowItems.maximumPerApp })
        #expect(perApp[windowed[0]] == WindowItems.maximumPerApp)
    }
}

/// Activity Monitor after ⌘W keeps its window, closed, in the full list only.
/// Natively it's listed with no windows; only the tags can say the window isn't real.
@Suite struct SnapshotPhantomTests {
    private static let monitor: pid_t = 40
    private static let kept: CGWindowID = 700
    private static let closedTags: UInt64 = 0x0200_0001_0048_0001 // as the spike logged it
    private let apps = [AppInfo(pid: 1), AppInfo(pid: monitor)]
    private let windows = [WindowInfo(ownerPID: 1, bounds: windowFrame(100), isOnscreen: true, number: 5),
                           WindowInfo(ownerPID: monitor, bounds: windowFrame(600), isOnscreen: false, number: kept)]

    private func spaces(tags: Bool) -> SpaceSnapshot {
        var spaces = SpaceSnapshot(current: [1], shown: [1: [5]], all: [1: [5, Self.kept]])
        if tags {
            spaces.tags = [5: 0x0300_0001_0048_2001, Self.kept: Self.closedTags]
            spaces.tagsReread = [Self.kept: Self.closedTags]
            spaces.tagsStatus = .usable
            spaces.tagsVerified = true
        }
        return spaces
    }

    /// With the grant: Activity Monitor's read has no window (and app 1's has its own).
    private let granted = WindowDetailsSnapshot(
        windows: [1: [AccessibilityWindow(frame: windowFrame(100), isMinimized: false, title: "")], monitor: []])

    private func listed(_ policy: VisibilityPolicy, tags: Bool, grant: Bool, stageManager: StageManagerState) -> Bool {
        SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: apps[0], mru: MRUList(),
                              screens: [CGRect(x: 0, y: 0, width: 1470, height: 923)], policy: policy,
                              spaces: spaces(tags: tags), ownPID: 99, now: Date(timeIntervalSinceReferenceDate: 0),
                              details: grant ? granted : nil, stageManager: stageManager).items.contains(Self.monitor)
    }

    @Test(arguments: [VisibilityPolicy(showHidden: true, allDesktops: true, fullScreen: true), VisibilityPolicy()])
    func activityMonitorsKeptWindowNoLongerHidesIt(policy: VisibilityPolicy) {
        // The grant makes no difference: Accessibility proves nothing absent.
        for grant in [false, true] {
            // Tags that may drop: listed.
            #expect(listed(policy, tags: true, grant: grant, stageManager: .off))
            // Tags that may not drop, or none: the lists' verdict stands (left out).
            for stageManager in [StageManagerState.on, .unknown] {
                #expect(!listed(policy, tags: true, grant: grant, stageManager: stageManager))
            }
            #expect(!listed(policy, tags: false, grant: grant, stageManager: .off))
        }
    }

    // With *Minimized windows* on it's listed either way, as natively.
    @Test func withMinimizedWindowsOnItsListedEitherWay() {
        let policy = VisibilityPolicy(showMinimized: true, showHidden: true, allDesktops: true, fullScreen: true)
        for tags in [false, true] {
            for stageManager in [StageManagerState.off, .on, .unknown] {
                #expect(listed(policy, tags: tags, grant: false, stageManager: stageManager))
            }
        }
    }
}

/// Windows mode with elements found through a remote token (`RemoteWindowScan`): they title windows
/// on other desktops, but never keep a closed window an app keeps (the veto is AXWindows' only).
@Suite struct SnapshotRemoteWindowsTests {
    private static let launched = Date(timeIntervalSinceReferenceDate: 700_000_000)
    private static let closedTags: UInt64 = 0x0200_0001_0048_0001
    private let apps = [AppInfo(pid: 1, launchDate: launched)]
    private let windows = [WindowInfo(ownerPID: 1, bounds: windowFrame(100), isOnscreen: true, number: 5),
                           WindowInfo(ownerPID: 1, bounds: windowFrame(600), isOnscreen: false, number: 184),
                           WindowInfo(ownerPID: 1, bounds: windowFrame(900), isOnscreen: false, number: 700)]
    private var spaces: SpaceSnapshot {
        var spaces = SpaceSnapshot(current: [1], shown: [1: [5], 2: [184]], all: [1: [5, 700], 2: [184]])
        spaces.tags = [5: 0x0300_0001_0048_2001, 700: Self.closedTags]
        spaces.tagsReread = [700: Self.closedTags]
        spaces.tagsStatus = .usable
        spaces.tagsVerified = true
        return spaces
    }

    private func element(_ id: CGWindowID, _ title: String, remote: Bool) -> AccessibilityWindow {
        var element = AccessibilityWindow(frame: windows.first { $0.number == id }!.bounds, isMinimized: false,
                                          title: title, reportedWindowID: id)
        element.isRemote = remote
        return element
    }

    private func take(_ elements: [AccessibilityWindow], spaces: SpaceSnapshot?) -> SwitcherSnapshot.Result {
        let details = WindowDetailsSnapshot(windows: [1: elements], launchDates: [1: Self.launched],
                                            windowNumbers: [1: [5, 184, 700]])
        let policy = VisibilityPolicy(showMinimized: true, showHidden: true, allDesktops: true, allWindows: true,
                                      fullScreen: true)
        return SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: apps[0], mru: MRUList(),
                                     screens: [CGRect(x: 0, y: 0, width: 1470, height: 923)], policy: policy,
                                     spaces: spaces, ownPID: 99, now: Self.launched.addingTimeInterval(60),
                                     details: details, stageManager: .off)
    }

    @Test func aRemoteElementTitlesAWindowOnAnotherDesktop() {
        let result = take([element(5, "Here", remote: false), element(184, "Elsewhere", remote: true)], spaces: spaces)
        #expect(result.titles == [5: "Here", 184: "Elsewhere"])
        #expect(result.titleMatch?.report.remoteMatched == 1)
    }

    // A closed window an app keeps may still answer as a window by token: it's no title and no veto.
    @Test func aRemoteElementOfAKeptClosedWindowNeitherTitlesNorKeepsIt() {
        let result = take([element(5, "Here", remote: false), element(184, "Elsewhere", remote: true),
                           element(700, "Kept", remote: true)], spaces: spaces)
        #expect(result.windows.map(\.window.number) == [5, 184])
        #expect(result.titles[700] == nil)
        #expect(result.phantoms.leftOutByTags == 1)
        #expect(result.phantoms.vetoedByAX == 0)
    }

    // The sweep's trigger: listed windows elsewhere that AXWindows doesn't map, mapped by token or not.
    @Test func windowsElsewhereThatAXWindowsLacksAreUnexplained() {
        let mapped = take([element(5, "Here", remote: false), element(184, "Elsewhere", remote: true)], spaces: spaces)
        #expect(mapped.unexplained == [1: [184]])
        let none = take([element(5, "Here", remote: false)], spaces: spaces)
        #expect(none.unexplained == [1: [184]])
        // Without a fresh spaces read nothing is known to be elsewhere.
        #expect(take([element(5, "Here", remote: false)], spaces: nil).unexplained.isEmpty)
        var stale = spaces
        stale.isStale = true
        stale.tagsStatus = .notRead
        #expect(take([element(5, "Here", remote: false)], spaces: stale).unexplained.isEmpty)
    }

    // An app read with nothing elsewhere says so: nothing to sweep for.
    @Test func anAppReadWithNothingElsewhereHasAnEmptySet() {
        let here = SpaceSnapshot(current: [1], shown: [1: [5, 184]], all: [1: [5, 184, 700]])
        #expect(take([element(5, "Here", remote: false), element(184, "Also here", remote: false)], spaces: here)
            .unexplained == [1: []])
    }

    @Test func anAppNotReadHasNothingUnexplained() {
        let details = WindowDetailsSnapshot(windows: [:])
        let result = SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: apps[0], mru: MRUList(),
                                           screens: [CGRect(x: 0, y: 0, width: 1470, height: 923)],
                                           policy: VisibilityPolicy(allDesktops: true, allWindows: true),
                                           spaces: spaces, ownPID: 99, now: Self.launched, details: details)
        #expect(result.unexplained.isEmpty)
    }
}

/// WindowManager (Stage Manager's, an accessory app) owns layer-0 windows in this desktop's shown
/// list (66×82 and 134×97). It's never listed, in either mode.
@Suite struct SnapshotWindowManagerTests {
    @Test(arguments: [false, true])
    func windowManagersWindowsAreNeverListed(allWindows: Bool) {
        let windowManager = AppInfo(pid: 570, isRegular: false)
        let app = AppInfo(pid: 1)
        let windows = [WindowInfo(ownerPID: 570, bounds: CGRect(x: 10, y: 300, width: 66, height: 82), number: 80),
                       WindowInfo(ownerPID: 570, bounds: CGRect(x: 10, y: 400, width: 134, height: 97), number: 81),
                       WindowInfo(ownerPID: 1, bounds: windowFrame(300), number: 5)]
        var spaces = SpaceSnapshot(current: [1], shown: [1: [5, 80, 81]], all: [1: [5, 80, 81]])
        spaces.tags = [5: 0x0300_0001_0048_2001, 80: 0x0300_0001_0048_2001, 81: 0x0300_0001_0048_2001]
        spaces.tagsStatus = .usable
        spaces.tagsVerified = true
        let policy = VisibilityPolicy(showMinimized: true, showHidden: true, allDesktops: true, allWindows: allWindows,
                                      fullScreen: true)
        let result = SwitcherSnapshot.take(windows: windows, apps: [windowManager, app], frontmost: app, mru: MRUList(),
                                           screens: [CGRect(x: 0, y: 0, width: 1470, height: 923)], policy: policy,
                                           spaces: spaces, ownPID: 99, now: Date(timeIntervalSinceReferenceDate: 0))
        #expect(result.items == [1])
        #expect(!result.windows.contains { $0.window.ownerPID == 570 })
    }
}

@Suite struct SnapshotWindowlessInWindowsModeTests {
    @Test func windowlessAppsAreIncludedOnlyWhenEnabledInWindowsMode() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2), AppInfo(pid: 3, isHidden: true), AppInfo(pid: 4)]
        let windows = [win(1), win(4, onscreen: false)]
        let mru = MRUList(seed: [1, 2, 3, 4])
        let policy = VisibilityPolicy(allWindows: true)
        let without = SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: apps[0], mru: mru,
                                            screens: [screen], policy: policy, spaces: nil, ownPID: ownPID, now: now)
        #expect(without.items == [1])

        let withWindowless = SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: apps[0], mru: mru,
                                                   screens: [screen], policy: policy, spaces: nil, ownPID: ownPID,
                                                   now: now, includeWindowlessApps: true)
        // Pid 2 has no windows and is listed; pid 3 is hidden without showHidden; pid 4 has an excluded minimized window.
        #expect(withWindowless.items == [1, 2])

        let withHidden = SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: apps[0], mru: mru,
                                               screens: [screen],
                                               policy: VisibilityPolicy(showHidden: true, allWindows: true),
                                               spaces: nil, ownPID: ownPID, now: now, includeWindowlessApps: true)
        #expect(withHidden.items == [1, 2, 3])
    }

    @Test func sessionInputsTakeForwardsIncludeWindowlessApps() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2)]
        let inputs = SessionInputs(windows: [win(1)], apps: apps, frontmost: apps[0], screens: [screen],
                                   policy: VisibilityPolicy(allWindows: true), spaces: nil, details: nil,
                                   stageManager: .off, ownPID: ownPID)
        #expect(SwitcherSnapshot.take(inputs, mru: MRUList(seed: [1, 2]), now: now).items == [1])
        #expect(SwitcherSnapshot.take(inputs, mru: MRUList(seed: [1, 2]), now: now,
                                      includeWindowlessApps: true).items == [1, 2])
    }

    @Test func hideAppsWithoutWindowsFullMatrixAcrossAppsAndWindowsModes() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2), AppInfo(pid: 3), AppInfo(pid: 4, isHidden: true)]
        let windows = [win(1), win(2, onscreen: false)]
        let mru = MRUList(seed: [1, 2, 3, 4])

        for allWindows in [false, true] {
            for hideAppsWithoutWindows in [false, true] {
                for showOffscreen in [false, true] {
                    let policy = VisibilityPolicy(showMinimized: showOffscreen, showHidden: showOffscreen,
                                                  allDesktops: showOffscreen, allWindows: allWindows,
                                                  fullScreen: showOffscreen,
                                                  hideAppsWithoutWindows: hideAppsWithoutWindows)
                    let includeWindowless = allWindows && !hideAppsWithoutWindows
                    let result = SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: apps[0], mru: mru,
                                                       screens: [screen], policy: policy, spaces: nil,
                                                       ownPID: ownPID, now: now,
                                                       includeWindowlessApps: includeWindowless)
                    switch (hideAppsWithoutWindows, showOffscreen) {
                    case (false, false): #expect(result.items == [1, 3])
                    case (false, true): #expect(result.items == [1, 2, 3, 4])
                    case (true, false): #expect(result.items == [1])
                    case (true, true): #expect(result.items == [1, 2])
                    }
                }
            }
        }
    }
}

@Suite struct SnapshotStageManagerSmallWindowTests {
    @Test func stageManagerBitSevenDropsIgnoredSmallWindowInSnapshotAcrossModes() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2), AppInfo(pid: 3)]
        let realWindow = WindowInfo(ownerPID: 1, bounds: CGRect(x: 100, y: 100, width: 800, height: 600),
                                    isOnscreen: true, number: 11)
        let thumbnail = WindowInfo(ownerPID: 2, bounds: CGRect(x: 10, y: 300, width: 38, height: 60),
                                   isOnscreen: false, number: 21)
        let statusBar = WindowInfo(ownerPID: 3, bounds: CGRect(x: 0, y: 880, width: 400, height: 20),
                                   isOnscreen: true, number: 31)
        let readableOrderedIn: UInt64 = (1 << WindowTags.readable) | (1 << WindowTags.orderedIn)
        let ignoredSmall = readableOrderedIn | (1 << WindowTags.ignoredByMissionControl)

        func take(allWindows: Bool, stageManager: StageManagerState, tagsVerified: Bool) -> SwitcherSnapshot.Result {
            var spaces = SpaceSnapshot(current: [1], shown: [1: [11, 21, 31]], all: [1: [11, 21, 31]])
            spaces.tags = [11: readableOrderedIn, 21: readableOrderedIn, 31: ignoredSmall]
            spaces.tagsStatus = .usable
            spaces.tagsVerified = tagsVerified
            let policy = VisibilityPolicy(allWindows: allWindows, hideAppsWithoutWindows: true)
            return SwitcherSnapshot.take(windows: [realWindow, thumbnail, statusBar], apps: apps, frontmost: apps[0],
                                         mru: MRUList(seed: [1, 2, 3]), screens: [screen], policy: policy,
                                         spaces: spaces, ownPID: ownPID, now: now, stageManager: stageManager)
        }

        for allWindows in [false, true] {
            for stageManager in [StageManagerState.on, .unknown] {
                let verified = take(allWindows: allWindows, stageManager: stageManager, tagsVerified: true)
                #expect(verified.windows.map(\.window.number) == [11, 21])
                #expect(verified.items == [1, 2])

                let unverified = take(allWindows: allWindows, stageManager: stageManager, tagsVerified: false)
                #expect(unverified.windows.map(\.window.number) == [11, 21, 31])
                #expect(unverified.items == [1, 2, 3])
            }
            let off = take(allWindows: allWindows, stageManager: .off, tagsVerified: true)
            #expect(off.windows.map(\.window.number) == [11])
            #expect(off.items == [1])
        }
    }
}
