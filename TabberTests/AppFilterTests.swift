import CoreGraphics
import Foundation
import Testing
@testable import Tabber

private nonisolated let ownPID: pid_t = 99
private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let frame = CGRect(x: 100, y: 100, width: 800, height: 600)

private func window(_ pid: pid_t, onscreen: Bool = true, at bounds: CGRect = frame) -> WindowInfo {
    WindowInfo(ownerPID: pid, bounds: bounds, isOnscreen: onscreen)
}

private func eligible(
    _ windows: [WindowInfo], apps: [AppInfo]? = nil, otherSpaces: Bool = false, screens: [CGRect] = [screen]
) -> [pid_t] {
    AppFilter.eligible(windows: windows, apps: apps ?? Set(windows.map(\.ownerPID)).map { AppInfo(pid: $0) },
                       screens: screens, policy: .all(otherSpaces), spaces: nil, ownPID: ownPID)
}

@Suite struct AppFilterEligibleTests {
    @Test(arguments: [false, true])
    func noWindowsMeansNoApps(otherSpaces: Bool) {
        #expect(eligible([], apps: [AppInfo(pid: 1), AppInfo(pid: 2)], otherSpaces: otherSpaces).isEmpty)
    }

    @Test func ordersByFrontmostWindowAndListsEachAppOnce() {
        #expect(eligible([window(3), window(1), window(3), window(2), window(1)]) == [3, 1, 2])
    }

    @Test func nonUserWindowsDontCount() {
        let windows = [
            WindowInfo(ownerPID: 1, layer: 25, bounds: frame),
            WindowInfo(ownerPID: 2, alpha: 0, bounds: frame),
            WindowInfo(ownerPID: 3, bounds: CGRect(x: 0, y: 0, width: 39, height: 600)),
            WindowInfo(ownerPID: 4, bounds: CGRect(x: 0, y: 0, width: 600, height: 39)),
            WindowInfo(ownerPID: 5, layer: -2147483624, bounds: screen),
            WindowInfo(ownerPID: 6, bounds: CGRect(x: 0, y: 0, width: 40, height: 40)),
        ]
        #expect(eligible(windows) == [6])
    }

    @Test func aRejectedWindowDoesntHideTheAppsNextOne() {
        let windows = [WindowInfo(ownerPID: 1, layer: 25, bounds: frame), window(2), window(1)]
        #expect(eligible(windows) == [2, 1])
    }

    @Test(arguments: [3, 8])
    func anAppWithOnlyAPanelIsListed(layer: Int) {
        let windows = [window(1), WindowInfo(ownerPID: 5, layer: layer, bounds: frame)]
        #expect(eligible(windows) == [1, 5])
    }

    @Test(arguments: [3, 8])
    func offscreenPanelsDontCountWithOtherDesktopsOn(layer: Int) {
        let windows = [window(1), WindowInfo(ownerPID: 5, layer: layer, bounds: frame, isOnscreen: false)]
        #expect(eligible(windows, otherSpaces: true) == [1])
    }

    @Test func onlyRegularRunningAppsOtherThanTabber() {
        let apps = [
            AppInfo(pid: 1, isRegular: false),
            AppInfo(pid: 2, isTerminated: true),
            AppInfo(pid: ownPID),
            AppInfo(pid: 4),
        ]
        let windows = [window(1), window(2), window(ownPID), window(4), window(5)]
        for otherSpaces in [false, true] {
            #expect(eligible(windows, apps: apps, otherSpaces: otherSpaces) == [4])
        }
    }

    @Test func twoInstancesOfOneAppAreBothListed() {
        #expect(eligible([window(10), window(11)]) == [10, 11])
    }

    @Test func duplicateAppEntriesUseTheFirst() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 1, isRegular: false)]
        #expect(eligible([window(1)], apps: apps) == [1])
    }

    @Test func currentDesktopOnlyByDefault() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2), AppInfo(pid: 3, isHidden: true)]
        let windows = [window(1), window(2, onscreen: false), window(3, onscreen: false)]
        #expect(eligible(windows, apps: apps) == [1])
    }

    @Test func hiddenAppsAreLeftOutByDefault() {
        let apps = [AppInfo(pid: 1, isHidden: true)]
        #expect(eligible([window(1)], apps: apps).isEmpty)
    }

    @Test func otherDesktopsMinimizedAndHiddenWhenTurnedOn() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2), AppInfo(pid: 3, isHidden: true)]
        let windows = [window(1), window(2, onscreen: false), window(3, onscreen: false)]
        #expect(eligible(windows, apps: apps, otherSpaces: true) == [1, 2, 3])
    }

    @Test func offscreenWindowsMustTouchADisplay() {
        let second = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
        let windows = [
            window(1, onscreen: false, at: CGRect(x: -5000, y: 0, width: 500, height: 400)),
            window(2, onscreen: false, at: CGRect(x: -1000, y: 0, width: 500, height: 400)),
            window(3, onscreen: false, at: CGRect(x: 1400, y: 850, width: 500, height: 400)),
        ]
        #expect(eligible(windows, otherSpaces: true, screens: [screen, second]) == [2, 3])
        #expect(eligible(windows, otherSpaces: true, screens: []).isEmpty)
    }

    @Test func smallOffscreenHelperWindowsDontCount() {
        let windows = [
            window(1, onscreen: false, at: CGRect(x: 0, y: 423, width: 64, height: 64)),
            window(2, onscreen: false, at: CGRect(x: 0, y: 0, width: 1470, height: 30)),
            window(3, onscreen: false, at: CGRect(x: 0, y: 0, width: 100, height: 100)),
            window(4, at: CGRect(x: 0, y: 423, width: 64, height: 64)),
        ]
        #expect(eligible(windows, otherSpaces: true) == [3, 4])
    }
}

/// Apps mode's apps: every regular app, as natively, less what the settings leave out.
@Suite struct AppFilterListedAppsTests {
    private let current: UInt64 = 1, otherDesktop: UInt64 = 5, fullScreen: UInt64 = 9
    private var spaces: SpaceSnapshot {
        SpaceSnapshot(current: [current], shown: [current: [11], otherDesktop: [31], fullScreen: [41]],
                      all: [current: [11, 21], otherDesktop: [31], fullScreen: [41]], fullScreen: [fullScreen])
    }

    private func listed(_ windows: [WindowInfo], apps: [AppInfo], _ policy: VisibilityPolicy,
                        launching: Set<pid_t> = []) -> [pid_t] {
        let all = AppFilter.classify(windows: windows, apps: apps, screens: [screen], spaces: spaces, ownPID: ownPID)
        return AppFilter.listedApps(apps: apps, windows: all, policy: policy, ownPID: ownPID,
                                    isLaunching: { launching.contains($0.pid) })
    }

    private func numbered(_ pid: pid_t, _ number: CGWindowID, onscreen: Bool = false) -> WindowInfo {
        WindowInfo(ownerPID: pid, bounds: frame, isOnscreen: onscreen, number: number)
    }

    @Test(arguments: [false, true])
    func everyRegularAppIsListedWithOrWithoutWindows(on: Bool) {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2), AppInfo(pid: 3)]
        // Windows first, front to back, then the windowless in the order the system gave.
        #expect(listed([numbered(3, 11, onscreen: true)], apps: apps, .all(on)) == [3, 1, 2])
        #expect(listed([], apps: apps, .all(on)) == [1, 2, 3])
    }

    @Test func accessoryQuitAndTabberArentListedEvenWithAWindow() {
        let apps = [AppInfo(pid: 1, isRegular: false), AppInfo(pid: 2, isTerminated: true), AppInfo(pid: ownPID),
                    AppInfo(pid: 4)]
        let windows = [numbered(1, 11, onscreen: true), numbered(2, 41), numbered(ownPID, 31)]
        for policy in [VisibilityPolicy(), .all(true), VisibilityPolicy(fullScreen: true)] {
            #expect(listed(windows, apps: apps, policy) == [4])
            #expect(listed([], apps: apps, policy) == [4])
        }
    }

    /// `listedApps` doesn't rely on `classify` to drop them: given their windows directly,
    /// it still leaves them out.
    @Test func accessoryQuitAndTabberArentListedFromUnfilteredWindows() {
        let apps = [AppInfo(pid: 1, isRegular: false), AppInfo(pid: 2, isTerminated: true), AppInfo(pid: ownPID),
                    AppInfo(pid: 4)]
        let windows = [numbered(1, 11, onscreen: true), numbered(2, 41, onscreen: true),
                       numbered(ownPID, 31, onscreen: true)].map { ClassifiedWindow(window: $0, state: .visible) }
        for policy in [VisibilityPolicy(), .all(true)] {
            #expect(AppFilter.listedApps(apps: apps, windows: windows, policy: policy, ownPID: ownPID,
                                         isLaunching: { _ in true }) == [4])
        }
    }

    @Test func hiddenAppsGoWithoutHiddenAppsWindowsOrNot() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2, isHidden: true), AppInfo(pid: 3, isHidden: true)]
        let windows = [numbered(1, 11, onscreen: true), numbered(2, 51)]
        #expect(listed(windows, apps: apps, VisibilityPolicy(showMinimized: true, allDesktops: true, fullScreen: true))
            == [1])
        #expect(listed(windows, apps: apps, VisibilityPolicy(showHidden: true)) == [1, 2, 3])
        // Launching doesn't bring a hidden app back.
        #expect(listed(windows, apps: apps, VisibilityPolicy(), launching: [2, 3]) == [1])
    }

    @Test func oneListedWindowIsEnough() {
        let windows = [numbered(2, 21), numbered(2, 11, onscreen: true), numbered(2, 31)]
        #expect(listed(windows, apps: [AppInfo(pid: 2)], VisibilityPolicy()) == [2])
    }

    @Test func aLaunchingAppIsntLeftOutForItsWindowsYet() {
        let windows = [numbered(2, 21), numbered(3, 31)]
        let apps = [AppInfo(pid: 2), AppInfo(pid: 3)]
        #expect(listed(windows, apps: apps, VisibilityPolicy(), launching: [3]) == [3])
        #expect(listed(windows, apps: apps, VisibilityPolicy()).isEmpty)
    }

    @Test func eachAppOnceTakingTheFirstEntry() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 1, isRegular: false), AppInfo(pid: 2, isRegular: false),
                    AppInfo(pid: 2)]
        #expect(listed([numbered(1, 11, onscreen: true), numbered(1, 21)], apps: apps, .all(true)) == [1])
    }
}

@Suite struct SwitcherItemsTests {
    private let mru = MRUList(seed: [5, 3, 1])

    @Test func frontmostFirstThenByRecency() {
        let items = AppFilter.switcherItems(eligible: [1, 3, 5], frontmost: AppInfo(pid: 3), mru: mru, ownPID: ownPID)
        #expect(items == [3, 5, 1])
    }

    @Test func aFrontmostAppNotListedDoesntLead() {
        let items = AppFilter.switcherItems(eligible: [1, 5], frontmost: AppInfo(pid: 7), mru: mru, ownPID: ownPID)
        #expect(items == [5, 1])
    }

    @Test func onlyAnUnlistedFrontmostApp() {
        let items = AppFilter.switcherItems(eligible: [], frontmost: AppInfo(pid: 7), mru: mru, ownPID: ownPID)
        #expect(items.isEmpty)
    }

    @Test(arguments: [
        AppInfo(pid: ownPID),
        AppInfo(pid: 7, isRegular: false),
        AppInfo(pid: 7, isTerminated: true),
        nil,
    ] as [AppInfo?])
    func anUnswitchableFrontmostAppIsLeftOut(frontmost: AppInfo?) {
        let items = AppFilter.switcherItems(eligible: [1, 3], frontmost: frontmost, mru: mru, ownPID: ownPID)
        #expect(items == [3, 1])
    }

    @Test func theFrontmostAppIsListedOnceWhenMRUIsStale() {
        let items = AppFilter.switcherItems(eligible: [1, 2, 3], frontmost: AppInfo(pid: 2), mru: MRUList(seed: [3, 1]),
                                            ownPID: ownPID)
        #expect(items == [2, 3, 1])
    }

    @Test func noAppsAtAll() {
        #expect(AppFilter.switcherItems(eligible: [], frontmost: nil, mru: mru, ownPID: ownPID).isEmpty)
    }

    @Test func appsNeverActivatedFollowInWindowOrder() {
        let items = AppFilter.switcherItems(eligible: [8, 1, 6, 5], frontmost: AppInfo(pid: 5), mru: mru,
                                            ownPID: ownPID)
        #expect(items == [5, 1, 8, 6])
    }
}

@Suite struct EffectiveFrontmostTests {
    private let ownPID: pid_t = 999
    private let overlay = AppInfo(pid: 70, isRegular: false)

    @Test func aRegularFrontmostAppIsItself() {
        let front = AppInfo(pid: 3)
        #expect(AppFilter.effectiveFrontmost(front, apps: [front], mru: MRUList(seed: [1, 3]), ownPID: ownPID) == front)
    }

    @Test func anOverlayInFrontGivesWayToTheLastRegularApp() {
        let apps = [overlay, AppInfo(pid: 3), AppInfo(pid: 1)]
        let mru = MRUList(seed: [70, 3, 1])
        #expect(AppFilter.effectiveFrontmost(overlay, apps: apps, mru: mru, ownPID: ownPID)?.pid == 3)
    }

    @Test func tabberInFrontGivesWayToo() {
        let tabber = AppInfo(pid: ownPID)
        let apps = [tabber, AppInfo(pid: 4)]
        #expect(AppFilter.effectiveFrontmost(tabber, apps: apps, mru: MRUList(seed: [ownPID, 4]), ownPID: ownPID)?.pid == 4)
    }

    @Test func hiddenOrQuitAppsAreSkipped() {
        let apps = [overlay, AppInfo(pid: 3, isHidden: true), AppInfo(pid: 5, isTerminated: true), AppInfo(pid: 1)]
        #expect(AppFilter.effectiveFrontmost(overlay, apps: apps, mru: MRUList(seed: [3, 5, 1]), ownPID: ownPID)?.pid == 1)
    }

    @Test func noneWhenNothingQualifies() {
        #expect(AppFilter.effectiveFrontmost(overlay, apps: [overlay], mru: MRUList(seed: [70]), ownPID: ownPID) == nil)
        #expect(AppFilter.effectiveFrontmost(nil, apps: [], mru: MRUList(), ownPID: ownPID) == nil)
    }
}

/// *Apps with no open windows* unchecked (`hideAppsWithoutWindows`) leaves out, in Apps
/// mode, an app with no window at all.
@Suite struct AppFilterWindowlessTests {
    private let current: UInt64 = 1, otherDesktop: UInt64 = 5, fullScreen: UInt64 = 9
    /// 11 shown here, 21 in the full list only (minimized or closed), 31 on another desktop, 41 full screen.
    private func spaces(closedTags: Bool = false) -> SpaceSnapshot {
        var spaces = SpaceSnapshot(current: [current], shown: [current: [11], otherDesktop: [31], fullScreen: [41]],
                                   all: [current: [11, 21], otherDesktop: [31], fullScreen: [41]],
                                   fullScreen: [fullScreen])
        if closedTags {
            spaces.tags = [11: 0x0300_0001_0048_2001, 21: 0x0300_0001_0048_0001]
            spaces.tagsReread = [21: 0x0300_0001_0048_0001]
            spaces.tagsStatus = .usable
            spaces.tagsVerified = true
        }
        return spaces
    }

    private func window(_ pid: pid_t, _ number: CGWindowID, onscreen: Bool = false) -> WindowInfo {
        WindowInfo(ownerPID: pid, bounds: frame, isOnscreen: onscreen, number: number)
    }

    private func listed(_ windows: [WindowInfo], apps: [AppInfo], _ policy: VisibilityPolicy, frontmost: pid_t? = nil,
                        launching: Set<pid_t> = [], closedTags: Bool = false) -> [pid_t] {
        let evidence = WindowClassifier.Evidence(tagsUsable: closedTags, stageManager: .off)
        let all = AppFilter.classify(windows: windows, apps: apps, screens: [screen], spaces: spaces(closedTags: closedTags),
                                     ownPID: ownPID, evidence: evidence)
        return AppFilter.listedApps(apps: apps, windows: all, policy: policy, ownPID: ownPID, frontmost: frontmost,
                                    isLaunching: { launching.contains($0.pid) })
    }

    private static let defaults = VisibilityPolicy(showMinimized: true, showHidden: true, allDesktops: true,
                                                   fullScreen: true)
    private static var hiding: VisibilityPolicy {
        var policy = defaults
        policy.hideAppsWithoutWindows = true
        return policy
    }

    // Finder is no exception: windowless, it goes with the setting on.
    @Test func aWindowlessFinderIsHiddenWhenOnAndListedWhenOff() {
        let finder = AppInfo(pid: 7)
        let apps = [AppInfo(pid: 1), finder]
        #expect(listed([window(1, 11, onscreen: true)], apps: apps, Self.hiding, frontmost: 1) == [1])
        #expect(listed([window(1, 11, onscreen: true)], apps: apps, Self.defaults, frontmost: 1) == [1, 7])
        // In front, it stays, as the frontmost app always does.
        #expect(listed([window(1, 11, onscreen: true)], apps: apps, Self.hiding, frontmost: 7) == [1, 7])
    }

    @Test func aLaunchingAppStaysInItsGrace() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2)]
        #expect(listed([window(1, 11, onscreen: true)], apps: apps, Self.hiding, launching: [2]) == [1, 2])
    }

    @Test func windowsModeIsUnaffected() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2)]
        var windowsMode = Self.hiding
        windowsMode.allWindows = true
        let windows = [window(1, 11, onscreen: true)]
        for policy in [windowsMode, { var p = windowsMode; p.hideAppsWithoutWindows = false; return p }()] {
            let result = SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: apps[0], mru: MRUList(),
                                               screens: [screen], policy: policy, spaces: spaces(), ownPID: ownPID,
                                               now: Date(timeIntervalSinceReferenceDate: 0))
            #expect(result.items == [1])
        }
    }

    // Through the snapshot, the app in front (here a windowless one) stays.
    @Test func theSnapshotKeepsTheFrontmostApp() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2)]
        let result = SwitcherSnapshot.take(windows: [window(1, 11, onscreen: true)], apps: apps, frontmost: apps[1],
                                           mru: MRUList(), screens: [screen], policy: Self.hiding, spaces: spaces(),
                                           ownPID: ownPID, now: Date(timeIntervalSinceReferenceDate: 0))
        #expect(Set(result.items) == [1, 2])
        #expect(result.items.first == 2)
    }

    @Test func anAppWithOnlyAnOffscreenWindowIsLeftOutWhenOffscreenTogglesAreOff() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2), AppInfo(pid: 3), AppInfo(pid: 4)]
        let windows = [window(1, 11, onscreen: true), window(2, 21), window(3, 31), window(4, 41)]
        #expect(listed(windows, apps: apps, VisibilityPolicy()) == [1])
        #expect(listed(windows, apps: apps, VisibilityPolicy(), closedTags: true) == [1, 2])
    }

    @Test func windowsModeWithWindowlessAppsLeavesOutOffscreenOnlyApps() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2), AppInfo(pid: 3)]
        let windows = [window(1, 11, onscreen: true), window(2, 21)]
        let policy = VisibilityPolicy(allWindows: true)
        let result = SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: apps[0], mru: MRUList(),
                                           screens: [screen], policy: policy, spaces: spaces(), ownPID: ownPID,
                                           now: Date(timeIntervalSinceReferenceDate: 0), includeWindowlessApps: true)
        #expect(result.items == [1, 3])
        let withClosedTags = SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: apps[0], mru: MRUList(),
                                                   screens: [screen], policy: policy, spaces: spaces(closedTags: true),
                                                   ownPID: ownPID, now: Date(timeIntervalSinceReferenceDate: 0),
                                                   includeWindowlessApps: true)
        #expect(withClosedTags.items == [1, 2, 3])
    }

    @Test func hideAppsWithoutWindowsMatrixAcrossAppsAndWindowsModes() {
        // 1: visible window (11), 2: minimized window (21), 3: windowless, 4: hidden windowless, 5: hidden with window (51).
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2), AppInfo(pid: 3), AppInfo(pid: 4, isHidden: true),
                    AppInfo(pid: 5, isHidden: true)]
        let windows = [window(1, 11, onscreen: true), window(2, 21), window(5, 51)]
        let mru = MRUList(seed: [1, 2, 3, 4, 5])
        let now = Date(timeIntervalSinceReferenceDate: 0)

        func take(allWindows: Bool, hideAppsWithoutWindows: Bool, showOffscreen: Bool, frontmost: AppInfo) -> [pid_t] {
            let policy = VisibilityPolicy(showMinimized: showOffscreen, showHidden: showOffscreen,
                                          allDesktops: showOffscreen, allWindows: allWindows,
                                          fullScreen: showOffscreen, hideAppsWithoutWindows: hideAppsWithoutWindows)
            return SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: frontmost, mru: mru,
                                         screens: [screen], policy: policy, spaces: spaces(), ownPID: ownPID,
                                         now: now, includeWindowlessApps: allWindows && !hideAppsWithoutWindows).items
        }

        // Apps mode, hideAppsWithoutWindows = false: windowless 3 stays; hidden 4,5 follow showHidden; minimized 2 stays when showMinimized.
        #expect(take(allWindows: false, hideAppsWithoutWindows: false, showOffscreen: false, frontmost: apps[0]) == [1, 3])
        #expect(take(allWindows: false, hideAppsWithoutWindows: false, showOffscreen: true, frontmost: apps[0]) == [1, 2, 3, 4, 5])

        // Apps mode, hideAppsWithoutWindows = true: non-frontmost windowless 3,4 are hidden; frontmost windowless 3 stays.
        #expect(take(allWindows: false, hideAppsWithoutWindows: true, showOffscreen: false, frontmost: apps[0]) == [1])
        #expect(take(allWindows: false, hideAppsWithoutWindows: true, showOffscreen: true, frontmost: apps[0]) == [1, 2, 5])
        #expect(take(allWindows: false, hideAppsWithoutWindows: true, showOffscreen: false, frontmost: apps[2]) == [3, 1])

        // Windows mode, hideAppsWithoutWindows = false (includeWindowlessApps = true): windowless 3 stays (and 4 when showHidden).
        #expect(take(allWindows: true, hideAppsWithoutWindows: false, showOffscreen: false, frontmost: apps[0]) == [1, 3])
        #expect(take(allWindows: true, hideAppsWithoutWindows: false, showOffscreen: true, frontmost: apps[0]) == [1, 2, 3, 4, 5])

        // Windows mode, hideAppsWithoutWindows = true (includeWindowlessApps = false): only apps with listed windows appear.
        #expect(take(allWindows: true, hideAppsWithoutWindows: true, showOffscreen: false, frontmost: apps[0]) == [1])
        #expect(take(allWindows: true, hideAppsWithoutWindows: true, showOffscreen: true, frontmost: apps[0]) == [1, 2, 5])
        #expect(take(allWindows: true, hideAppsWithoutWindows: true, showOffscreen: false, frontmost: apps[2]) == [1])
    }
}

@Suite struct AppFilterTagCandidatesTests {
    @Test func tagCandidatesKeepsOnlyLayerZeroUserWindowsOfSwitchableAppsInOrder() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2, isRegular: false), AppInfo(pid: 3, isTerminated: true),
                    AppInfo(pid: ownPID), AppInfo(pid: 4)]
        let windows = [
            WindowInfo(ownerPID: 1, layer: 0, bounds: frame, number: 11),
            WindowInfo(ownerPID: 1, layer: 8, bounds: frame, number: 12),
            WindowInfo(ownerPID: 1, layer: 0, alpha: 0, bounds: frame, number: 13),
            WindowInfo(ownerPID: 1, layer: 0, bounds: CGRect(x: 0, y: 0, width: 30, height: 30), number: 14),
            WindowInfo(ownerPID: 1, layer: 0, bounds: frame, number: 0),
            WindowInfo(ownerPID: 2, layer: 0, bounds: frame, number: 21),
            WindowInfo(ownerPID: 3, layer: 0, bounds: frame, number: 31),
            WindowInfo(ownerPID: ownPID, layer: 0, bounds: frame, number: 99),
            WindowInfo(ownerPID: 4, layer: 0, bounds: frame, number: 41),
        ]
        #expect(AppFilter.tagCandidates(windows: windows, apps: apps, ownPID: ownPID) == [11, 41])
    }

    @Test func smallShownTagCandidatesKeepsOnlyEligibleSmallLayerZeroWindows() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2, isRegular: false), AppInfo(pid: 3, isTerminated: true),
                    AppInfo(pid: ownPID)]
        let windows = [
            WindowInfo(ownerPID: 1, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 25, height: 25), number: 21),
            WindowInfo(ownerPID: 1, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 400, height: 20), number: 22),
            WindowInfo(ownerPID: 1, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 20, height: 300), number: 23),
            // Excluded: full user window (>= 40×40).
            WindowInfo(ownerPID: 1, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 40, height: 40), number: 24),
            // Excluded: below minimumShownSize (20) on one axis.
            WindowInfo(ownerPID: 1, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 19, height: 40), number: 25),
            WindowInfo(ownerPID: 1, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 40, height: 19), number: 26),
            // Excluded: non-zero layer, zero alpha, zero number, non-switchable apps.
            WindowInfo(ownerPID: 1, layer: 3, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 25, height: 25), number: 27),
            WindowInfo(ownerPID: 1, layer: 0, alpha: 0, bounds: CGRect(x: 0, y: 0, width: 25, height: 25), number: 28),
            WindowInfo(ownerPID: 1, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 25, height: 25), number: 0),
            WindowInfo(ownerPID: 2, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 25, height: 25), number: 29),
            WindowInfo(ownerPID: 3, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 25, height: 25), number: 30),
            WindowInfo(ownerPID: ownPID, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 25, height: 25), number: 31),
        ]
        #expect(AppFilter.smallShownTagCandidates(windows: windows, apps: apps, ownPID: ownPID) == [21, 22, 23])
    }

    @Test func stageManagerBitSevenDropsSmallIgnoredWindowViaClassify() {
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2)]
        let thumbnail = WindowInfo(ownerPID: 1, bounds: CGRect(x: 10, y: 300, width: 38, height: 60),
                                   isOnscreen: false, number: 21)
        let statusBar = WindowInfo(ownerPID: 2, bounds: CGRect(x: 0, y: 880, width: 400, height: 20),
                                   isOnscreen: true, number: 22)
        let bit32And13: UInt64 = (1 << WindowTags.readable) | (1 << WindowTags.orderedIn)
        let ignoredBit7 = bit32And13 | (1 << WindowTags.ignoredByMissionControl)

        func classify(stageManager: StageManagerState, tagsVerified: Bool) -> [CGWindowID] {
            var spaces = SpaceSnapshot(current: [1], shown: [1: [21, 22]], all: [1: [21, 22]])
            spaces.tags = [21: bit32And13, 22: ignoredBit7]
            spaces.tagsStatus = .usable
            spaces.tagsVerified = tagsVerified
            let evidence = WindowClassifier.Evidence(tagsUsable: true, stageManager: stageManager)
            return AppFilter.classify(windows: [thumbnail, statusBar], apps: apps, screens: [screen],
                                      spaces: spaces, ownPID: ownPID, evidence: evidence).map(\.window.number)
        }

        for stageManager in [StageManagerState.on, .unknown] {
            #expect(classify(stageManager: stageManager, tagsVerified: true) == [21])
            #expect(classify(stageManager: stageManager, tagsVerified: false) == [21, 22])
        }
        #expect(classify(stageManager: .off, tagsVerified: true).isEmpty)
    }
}
