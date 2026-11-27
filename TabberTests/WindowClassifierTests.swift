import CoreGraphics
import Foundation
import Testing
@testable import Tabber

/// Recorded on macOS 27.2.1 (sandboxed, no permission): two
/// desktops, 1 current and 506, the window server's per-space lists with
/// options 0x2 (shown) and 0x7 (all), and Dummy apps' 260×122 windows.
private enum Recorded {
    static let visible: CGWindowID = 5677     // Dummy 001, on desktop 1
    static let minimized: CGWindowID = 5678   // Dummy 002, minimized from desktop 1
    static let otherDesktop: CGWindowID = 5686 // Dummy 004, on desktop 506
    static let neverShown: CGWindowID = 763   // a 500×500 window in no list (Siri's)

    static let spaces = SpaceSnapshot(
        current: [1],
        shown: [1: [5, 5677, 5683, 1044, 10, 17, 5649], 506: [5669, 5686, 5670, 5656]],
        all: [1: [5, 5677, 5683, 1044, 10, 17, 5649, 31, 47, 106, 5678], 506: [5669, 5686, 5670, 5656, 106]]
    )

    /// The same window unminimized again: back in the shown list.
    static let restored = SpaceSnapshot(
        current: [1],
        shown: [1: [5, 5678, 5677, 1044, 10, 17]],
        all: [1: [5, 5678, 5677, 1044, 10, 17, 31, 47, 106]]
    )
}

private let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)

private func window(_ number: CGWindowID, pid: pid_t = 1, onscreen: Bool, layer: Int = 0,
                    size: CGSize = CGSize(width: 260, height: 122)) -> WindowInfo {
    WindowInfo(ownerPID: pid, layer: layer, bounds: CGRect(origin: CGPoint(x: 300, y: 300), size: size),
               isOnscreen: onscreen, number: number)
}

@Suite struct WindowClassifierTests {
    let classifier = WindowClassifier(spaces: Recorded.spaces, screens: [screen])

    @Test func theMinimizedSignalFollowsTheState() {
        let restored = WindowClassifier(spaces: Recorded.restored, screens: [screen])
        #expect(restored.state(of: window(Recorded.minimized, onscreen: true), appIsHidden: false) == .visible)
        // Off screen for a moment while it animates out of the Dock: on this desktop, so visible.
        #expect(restored.state(of: window(Recorded.minimized, onscreen: false), appIsHidden: false) == .visible)
    }

    // Stage Manager's strip: the window is in this desktop's shown list
    // but isn't drawn. It's on this desktop, so it's listed by default, as natively.
    @Test func aWindowShownHereButNotDrawnIsVisible() {
        #expect(classifier.state(of: window(Recorded.visible, onscreen: false), appIsHidden: false) == .visible)
        // A strip thumbnail not drawn at that moment: Dictionary's was 121×99, under the off-screen floor.
        let undrawn = window(Recorded.visible, onscreen: false, size: CGSize(width: 121, height: 99))
        #expect(classifier.state(of: undrawn, appIsHidden: false) == .visible)
        // Parked just past the screen's left edge, as Stage Manager does.
        let parked = WindowInfo(ownerPID: 1, layer: 0, bounds: CGRect(x: -137, y: 367, width: 121, height: 99),
                                isOnscreen: false, number: Recorded.visible)
        #expect(classifier.state(of: parked, appIsHidden: false) == .visible)
        // Shown here but far from every screen: not one the user can see.
        let away = WindowInfo(ownerPID: 1, layer: 0, bounds: CGRect(x: -5000, y: -5000, width: 260, height: 122),
                              isOnscreen: false, number: Recorded.visible)
        #expect(classifier.state(of: away, appIsHidden: false) == .helper)
    }

    // Stage Manager draws strip windows as thumbnails (Calculator's was 38×98).
    @Test func aSmallThumbnailShownOnThisDesktopCounts() {
        let thumbnail = window(Recorded.visible, onscreen: true, size: CGSize(width: 38, height: 98))
        #expect(classifier.isCandidate(thumbnail))
        #expect(classifier.state(of: thumbnail, appIsHidden: false) == .visible)
        // The same size not in this desktop's shown list, or without the lists, stays out.
        let stray = window(4242, onscreen: true, size: CGSize(width: 38, height: 98))
        #expect(!classifier.isCandidate(stray))
        let blind = WindowClassifier(spaces: nil, screens: [screen])
        #expect(!blind.isCandidate(thumbnail))
        // Tiny windows stay out even when listed.
        #expect(!classifier.isCandidate(window(Recorded.visible, onscreen: true, size: CGSize(width: 10, height: 10))))
    }

    @Test func aSmallShownWindowNeedsStageManagerNotRuledOut() {
        let statusBar = window(Recorded.visible, onscreen: true, size: CGSize(width: 308, height: 20))
        let thumbnail = window(Recorded.visible, onscreen: true, size: CGSize(width: 38, height: 98))
        let off = WindowClassifier(spaces: Recorded.spaces, screens: [screen],
                                   evidence: WindowClassifier.Evidence(stageManager: .off))
        #expect(!off.isCandidate(statusBar))
        #expect(!off.isCandidate(thumbnail))
        #expect(off.state(of: statusBar, appIsHidden: false) == .helper)
        #expect(off.state(of: thumbnail, appIsHidden: false) == .helper)
        for stageManager: StageManagerState in [.on, .unknown] {
            let active = WindowClassifier(spaces: Recorded.spaces, screens: [screen],
                                          evidence: WindowClassifier.Evidence(stageManager: stageManager))
            #expect(active.isCandidate(thumbnail))
            #expect(active.state(of: thumbnail, appIsHidden: false) == .visible)
        }
    }

    @Test func aFullScreenAppsWindowIsItsOwnState() {
        var spaces = Recorded.spaces
        spaces.fullScreen = [506]
        let full = WindowClassifier(spaces: spaces, screens: [screen])
        #expect(full.state(of: window(Recorded.otherDesktop, onscreen: false), appIsHidden: false) == .fullScreen)
        // From inside it, the desktop behind counts as current (SpaceLayout), so its windows are visible.
        var inside = Recorded.spaces
        inside.fullScreen = [506]
        inside.current = [506, 1]
        let behind = WindowClassifier(spaces: inside, screens: [screen])
        #expect(behind.state(of: window(Recorded.visible, onscreen: false), appIsHidden: false) == .visible)
    }

    // A stale read (standing in for a late one) can't know windows made since: one it doesn't
    // list is unknown, not a helper, so it's listed by the settings rather than dropped.
    @Test func aStaleReadDoesNotDropWindowsItDoesNotKnow() {
        var stale = Recorded.spaces
        stale.isStale = true
        let fresh = WindowClassifier(spaces: Recorded.spaces, screens: [screen])
        let old = WindowClassifier(spaces: stale, screens: [screen])
        let newWindow = window(9999, onscreen: false, size: CGSize(width: 500, height: 500))
        #expect(fresh.state(of: newWindow, appIsHidden: false) == .helper)
        #expect(old.state(of: newWindow, appIsHidden: false) == .offscreenUnknown)
        // What it does list still counts.
        #expect(old.state(of: window(Recorded.minimized, onscreen: false), appIsHidden: false) == .minimized)
    }

    @Test func aWindowMinimizedFromAnotherDesktopIsMinimized() {
        let spaces = SpaceSnapshot(current: [1], shown: [1: [], 506: []], all: [1: [], 506: [42]])
        let state = WindowClassifier(spaces: spaces, screens: [screen]).state(of: window(42, onscreen: false),
                                                                             appIsHidden: false)
        #expect(state == .minimized)
    }

    @Test func eachDisplaysCurrentSpaceCounts() {
        let spaces = SpaceSnapshot(current: [1, 7], shown: [1: [], 7: [42], 9: [43]], all: [1: [], 7: [42], 9: [43]])
        let classifier = WindowClassifier(spaces: spaces, screens: [screen])
        #expect(classifier.state(of: window(42, onscreen: true), appIsHidden: false) == .visible)
        #expect(classifier.state(of: window(43, onscreen: false), appIsHidden: false) == .otherDesktop)
    }

    @Test func withoutTheListsOffscreenWindowsAreOneCase() {
        let fallback = WindowClassifier(spaces: nil, screens: [screen])
        for number in [Recorded.minimized, Recorded.otherDesktop] {
            #expect(fallback.state(of: window(number, onscreen: false), appIsHidden: false) == .offscreenUnknown)
        }
        #expect(fallback.state(of: window(Recorded.visible, onscreen: true), appIsHidden: false) == .visible)
        // Without the lists a large never-shown window can't be told from a real one.
        #expect(fallback.state(of: window(Recorded.neverShown, onscreen: false, size: CGSize(width: 500, height: 500)),
                               appIsHidden: false) == .offscreenUnknown)
    }

    @Test func theFallbackKeepsTheOldPlausibilityRule() {
        let fallback = WindowClassifier(spaces: nil, screens: [screen])
        let small = window(1, onscreen: false, size: CGSize(width: 99, height: 400))
        let elsewhere = WindowInfo(ownerPID: 1, bounds: CGRect(x: 5000, y: 5000, width: 400, height: 400),
                                   isOnscreen: false, number: 1)
        #expect(fallback.state(of: small, appIsHidden: false) == .helper)
        #expect(fallback.state(of: elsewhere, appIsHidden: false) == .helper)
        #expect(WindowClassifier(spaces: nil, screens: []).state(of: window(1, onscreen: false), appIsHidden: false)
            == .helper)
    }

    @Test func aWindowWithoutANumberUsesTheFallback() {
        #expect(classifier.state(of: window(0, onscreen: false), appIsHidden: false) == .offscreenUnknown)
    }

    @Test func offscreenPanelsAreHelpersEvenWhenListed() {
        #expect(classifier.state(of: window(Recorded.otherDesktop, onscreen: false, layer: 3), appIsHidden: false)
            == .helper)
        // On screen, a panel is a window like any other.
        #expect(classifier.state(of: window(Recorded.visible, onscreen: true, layer: 3), appIsHidden: false) == .visible)
    }

    @Test func aHiddenAppsWindowsAreHiddenWhateverTheLists() {
        #expect(classifier.state(of: window(Recorded.minimized, onscreen: false), appIsHidden: true) == .hidden)
        #expect(classifier.state(of: window(Recorded.neverShown, onscreen: false, size: CGSize(width: 500, height: 500)),
                                 appIsHidden: true) == .hidden)
        #expect(classifier.state(of: window(29, onscreen: false, size: CGSize(width: 64, height: 64)), appIsHidden: true)
            == .helper)
    }

    @Test func nonUserWindowsAreHelpers() {
        // The 1470×30 bars apps keep are in no space's list, so the size rule applies.
        #expect(classifier.state(of: window(2958, onscreen: true, size: CGSize(width: 1470, height: 30)),
                                 appIsHidden: false) == .helper)
        #expect(classifier.state(of: window(Recorded.visible, onscreen: true, layer: 25), appIsHidden: false) == .helper)
    }
}

@Suite struct PolicyEligibilityTests {
    private let apps = [AppInfo(pid: 1), AppInfo(pid: 2), AppInfo(pid: 4), AppInfo(pid: 9, isHidden: true)]
    private var windows: [WindowInfo] {
        [window(Recorded.visible, pid: 1, onscreen: true),
         window(Recorded.minimized, pid: 2, onscreen: false),
         window(Recorded.otherDesktop, pid: 4, onscreen: false),
         window(900, pid: 9, onscreen: false)]
    }

    private func eligible(_ policy: VisibilityPolicy, spaces: SpaceSnapshot? = Recorded.spaces) -> [pid_t] {
        AppFilter.eligible(windows: windows, apps: apps, screens: [screen], policy: policy, spaces: spaces, ownPID: 99)
    }

    @Test func theSettingsActTogetherWithoutTheLists() {
        #expect(eligible(VisibilityPolicy(showMinimized: true), spaces: nil) == [1, 2, 4])
        #expect(eligible(VisibilityPolicy(allDesktops: true), spaces: nil) == [1, 2, 4])
        #expect(eligible(VisibilityPolicy(showHidden: true), spaces: nil) == [1, 9])
    }

    @Test func aLaunchingHiddenFrontmostAppNeedsShowHidden() {
        let now = Date()
        let launching = AppInfo(pid: 7, isHidden: true, launchDate: now)
        for (showHidden, listed) in [(false, false), (true, true)] {
            let result = SwitcherSnapshot.take(windows: [], apps: [launching], frontmost: launching, mru: MRUList(),
                                               screens: [screen], policy: VisibilityPolicy(showHidden: showHidden),
                                               spaces: nil, ownPID: 99, now: now)
            #expect(result.items.contains(7) == listed)
        }
    }

    /// The single setting's rule as it was before the policy, kept as the reference.
    private static func reference(windows: [WindowInfo], apps: [AppInfo], screens: [CGRect], on: Bool,
                                  ownPID: pid_t) -> [pid_t] {
        let byPID = Dictionary(apps.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<pid_t>(), result: [pid_t] = []
        for window in windows where window.isUserWindow && !seen.contains(window.ownerPID) {
            let plausible = window.layer == 0 && window.bounds.width >= 100 && window.bounds.height >= 100
                && screens.contains { $0.intersects(window.bounds) }
            guard window.isOnscreen || (on && plausible), let app = byPID[window.ownerPID],
                  AppFilter.isSwitchable(app, ownPID: ownPID), on || !app.isHidden
            else { continue }
            seen.insert(app.pid)
            result.append(app.pid)
        }
        return result
    }

    @Test func theOldSettingBehavesAsBefore() {
        var random = Generator(state: 0x5eed)
        let sizes = [CGSize(width: 50, height: 50), CGSize(width: 99, height: 300), CGSize(width: 400, height: 300)]
        for _ in 0..<500 {
            let apps = (1...5).map { AppInfo(pid: pid_t($0), isRegular: !random.chance(6), isHidden: random.chance(3),
                                             isTerminated: random.chance(8)) }
            let windows = (0..<random.next(10)).map { _ in
                WindowInfo(ownerPID: pid_t(1 + random.next(6)), layer: [0, 0, 3, 8, 25][random.next(5)],
                           alpha: random.chance(8) ? 0 : 1,
                           bounds: CGRect(origin: random.chance(5) ? CGPoint(x: 9000, y: 0) : CGPoint(x: 10, y: 10),
                                          size: sizes[random.next(sizes.count)]),
                           isOnscreen: random.chance(2), number: CGWindowID(random.next(50)))
            }
            for on in [false, true] {
                #expect(AppFilter.eligible(windows: windows, apps: apps, screens: [screen], policy: .all(on),
                                           spaces: nil, ownPID: 5)
                    == Self.reference(windows: windows, apps: apps, screens: [screen], on: on, ownPID: 5))
            }
        }
    }
}
