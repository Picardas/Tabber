import CoreGraphics
import Foundation
import Testing
@testable import Tabber

@Suite struct WindowItemOrderTests {
    @Test func anAppsWindowsAreCappedKeepingItsFrontOnes() {
        let many = (1...100).map { classified(CGWindowID(1000 + $0), pid: 1, .visible) }
        let other = [classified(21, pid: 2, .visible), classified(22, pid: 2, .visible)]
        let items = WindowItems.order(windows: many + other, mru: MRUList(), leader: 1)
        #expect(items.count == WindowItems.maximumPerApp + 2)
        #expect(Array(items.prefix(WindowItems.maximumPerApp)) == (1...64).map { .window(1, CGWindowID(1000 + $0)) })
    }

    @Test func theLeaderSurvivesTheTotalCap() {
        let windows = (1...300).map { classified(CGWindowID($0), pid: pid_t($0), .visible) }
        let items = WindowItems.order(windows: windows, mru: MRUList(), leader: 300)
        #expect(items.count == WindowItems.maximumItems)
        #expect(items.first == .window(300, 300))
    }

    /// One app with hundreds of windows is cut to its 64 before the total is, so the other
    /// apps' windows still make the list.
    @Test func eachAppIsCappedBeforeTheTotal() {
        let runaway = (1...500).map { classified(CGWindowID(10_000 + $0), pid: 1, .visible) }
        let others = (2...101).flatMap { pid in
            (1...2).map { classified(CGWindowID(Int(pid) * 10 + $0), pid: pid_t(pid), .visible) }
        }
        let items = WindowItems.order(windows: runaway + others, mru: MRUList(), leader: 1)
        #expect(items.count == WindowItems.maximumItems)
        #expect(items.filter { $0.pid == 1 }.count == WindowItems.maximumPerApp)
        #expect(Set(items.map(\.pid)).count == 1 + (WindowItems.maximumItems - WindowItems.maximumPerApp) / 2)
    }

    @Test func onscreenFrontToBackThenOffscreenByRecentUse() {
        let windows = [classified(11, pid: 1, .visible), classified(21, pid: 2, .visible), classified(12, pid: 1, .visible),
                       classified(31, pid: 3, .minimized), classified(22, pid: 2, .otherDesktop),
                       classified(32, pid: 3, .otherDesktop)]
        let items = WindowItems.order(windows: windows, mru: MRUList(seed: [2, 1, 3]), leader: 1)
        #expect(items == [.window(1, 11), .window(2, 21), .window(1, 12), .window(2, 22), .window(3, 31), .window(3, 32)])
    }

    @Test func recentlyUsedOffscreenWindowsInterleaveAheadOfOlderVisibleWindows() {
        let windows = [
            classified(11, pid: 1, .visible),
            classified(51, pid: 5, .visible),
            classified(21, pid: 2, .fullScreen),
            classified(31, pid: 3, .otherDesktop),
            classified(41, pid: 4, .minimized),
            classified(61, pid: 6, .hidden),
        ]
        let items = WindowItems.order(windows: windows, mru: MRUList(seed: [1, 2, 3, 4, 6, 5]), leader: 1)
        #expect(items == [
            .window(1, 11),
            .window(2, 21),
            .window(3, 31),
            .window(4, 41),
            .window(6, 61),
            .window(5, 51),
        ])
    }

    @Test func currentSpaceZOrderIsPreservedViaRunningMaxRank() {
        // On screen: 11 (MRU 0), 21 (MRU 3), 31 (MRU 2). Even though pid 3 is more recent than pid 2,
        // 21 is in front of 31 on the current space, so 21 stays ahead of 31.
        // Off-screen pid 4 (MRU 1) still interleaves after 11 and ahead of both 21 and 31.
        let windows = [
            classified(11, pid: 1, .visible),
            classified(21, pid: 2, .visible),
            classified(31, pid: 3, .visible),
            classified(41, pid: 4, .fullScreen),
        ]
        let items = WindowItems.order(windows: windows, mru: MRUList(seed: [1, 4, 3, 2]), leader: 1)
        #expect(items == [.window(1, 11), .window(4, 41), .window(2, 21), .window(3, 31)])
    }

    @Test func sameAppVisibleWindowsStayBeforeOtherDesktop() {
        // Even when pid 2 is first in MRU and its visible window (21) is behind pid 1's (11),
        // pid 2's .visible window stays ahead of its .otherDesktop window (22), while 22 still
        // interleaves ahead of older visible window (31).
        let windows = [
            classified(11, pid: 1, .visible),
            classified(21, pid: 2, .visible),
            classified(31, pid: 3, .visible),
            classified(22, pid: 2, .otherDesktop),
        ]
        let items = WindowItems.order(windows: windows, mru: MRUList(seed: [2, 1, 3]), leader: 1)
        #expect(items == [.window(1, 11), .window(2, 21), .window(2, 22), .window(3, 31)])
    }

    @Test func theLeadersFrontWindowComesFirst() {
        // A floating window of another app sits higher in the stacking order.
        let windows = [classified(21, pid: 2, .visible), classified(11, pid: 1, .visible), classified(12, pid: 1, .visible)]
        let items = WindowItems.order(windows: windows, mru: MRUList(seed: [1, 2]), leader: 1)
        #expect(items == [.window(1, 11), .window(2, 21), .window(1, 12)])
    }

    @Test func panelsAreListedOnlyForAnAppWithNoNormalWindow() {
        let panel = { (number: CGWindowID, pid: pid_t) in
            ClassifiedWindow(window: WindowInfo(ownerPID: pid, layer: 3, bounds: windowFrame(500), number: number), state: .visible)
        }
        // App 1: an inspector panel in front of its document window. App 2: only a panel.
        let windows = [panel(15, 1), classified(11, pid: 1, .visible), panel(25, 2)]
        let items = WindowItems.order(windows: windows, mru: MRUList(seed: [1, 2]), leader: 1)
        #expect(items == [.window(1, 11), .window(2, 25)])
    }

    /// Windows mode lists windows only: a leader with no
    /// window yet (launching) or none at all has no item, and the list starts with a window.
    @Test func aLeaderWithNoWindowHasNoItem() {
        let windows = [classified(21, pid: 2, .visible), classified(31, pid: 3, .visible)]
        #expect(WindowItems.order(windows: windows, mru: MRUList(), leader: 7) == [.window(2, 21), .window(3, 31)])
        #expect(WindowItems.order(windows: [], mru: MRUList(seed: [7]), leader: 7).isEmpty)
    }

    @Test func windowlessAppsFollowInMRUOrderWithoutDuplicatingWindowedApps() {
        let windows = [classified(21, pid: 2, .visible), classified(31, pid: 3, .visible)]
        let items = WindowItems.order(windows: windows, mru: MRUList(seed: [2, 8, 3, 7]), leader: 2,
                                      windowlessApps: [7, 2, 8, 7])
        #expect(items == [.window(2, 21), .window(3, 31), .app(8), .app(7)])
    }

    @Test func aWindowlessLeaderMovesToFrontWhenWindowlessAppsAreIncluded() {
        let windows = [classified(21, pid: 2, .visible), classified(31, pid: 3, .visible)]
        let items = WindowItems.order(windows: windows, mru: MRUList(seed: [7, 2, 3]), leader: 7,
                                      windowlessApps: [7, 8])
        #expect(items == [.app(7), .window(2, 21), .window(3, 31), .app(8)])
    }

    @Test func oneWindowPerItemAndNoneLost() {
        var random = Generator(state: 0xC0FFEE)
        let states: [WindowState] = [.visible, .minimized, .otherDesktop, .hidden, .offscreenUnknown]
        for _ in 0..<300 {
            let windows = (0..<random.next(12)).map { index in
                classified(CGWindowID(index + 1), pid: pid_t(1 + random.next(4)), states[random.next(states.count)])
            }
            let leader = random.chance(4) ? nil : pid_t(1 + random.next(4))
            let items = WindowItems.order(windows: windows, mru: MRUList(seed: [3, 1]), leader: leader)
            #expect(Set(items) == Set(windows.map { SwitcherItemID.window($0.window.ownerPID, $0.window.number) }))
            #expect(items.count == windows.count)
            if let leader, let first = items.first, windows.contains(where: { $0.window.ownerPID == leader }) {
                #expect(first.pid == leader)
            }
        }
    }
}

@Suite struct WindowLabelTests {
    private let names: [pid_t: String] = [1: "Notes", 2: "Chess"]

    /// The English label, whatever language the tests run in.
    private func labels(for items: [SwitcherItemID], titles: [CGWindowID: String]) -> [String] {
        WindowItems.labels(for: items, appNames: names, titles: titles, numbered: { "\($0) \($1)" })
    }

    @Test func appItemsAreTheAppsName() {
        #expect(labels(for: [.app(2), .app(1)], titles: [:]) == ["Chess", "Notes"])
    }

    @Test func theNumberedLabelComesFromTheFormatterGiven() {
        let items: [SwitcherItemID] = [.window(1, 11), .window(1, 12), .window(2, 21)]
        #expect(WindowItems.labels(for: items, appNames: names, titles: [:], numbered: { "\($1). \($0)" })
            == ["1. Notes", "2. Notes", "Chess"])
    }
}

@Suite struct WindowItemStateTests {
    private let items: [SwitcherItemID] = [.window(1, 11), .window(2, 21), .window(1, 12), .window(3, 31)]

    private func shown(selecting index: Int) -> SwitcherState {
        var state = SwitcherState(timing: .test)
        _ = state.handle(.open(items: items, frontmost: .window(1, 11), backward: false), at: 0)
        _ = state.handle(.tabUp, at: 0.05)
        _ = state.handle(.tick(commandDown: true), at: 0.2)
        _ = state.handle(.hover(index), at: 0.3)
        return state
    }

    @Test func aQuickTapSwitchesToTheNextWindow() {
        var state = SwitcherState(timing: .test)
        _ = state.handle(.open(items: items, frontmost: .window(1, 11), backward: false), at: 0)
        #expect(state.handle(.tick(commandDown: false), at: 0.05) == [.activate(.window(2, 21)), .end])
    }

    @Test func quittingAQuitsTheApp() {
        var state = shown(selecting: 2)
        #expect(state.handle(.quitSelected, at: 0.4) == [.quit(1)])
        #expect(state.handle(.hideSelected, at: 0.4) == [.hide(1)])
    }

    @Test func anAppQuittingTakesAllItsWindows() {
        var state = shown(selecting: 3)
        #expect(state.handle(.appTerminated(1), at: 0.5) == [.reload(items: [.window(2, 21), .window(3, 31)], selection: 1)])
        #expect(state.selectedItem == .window(3, 31))
    }

    @Test func whenTheSelectedWindowsAppQuitsTheNextItemIsSelected() {
        var state = shown(selecting: 2)
        #expect(state.handle(.appTerminated(1), at: 0.5) == [.reload(items: [.window(2, 21), .window(3, 31)], selection: 1)])
        var wrapping = shown(selecting: 3)
        #expect(wrapping.handle(.appTerminated(3), at: 0.5)
            == [.reload(items: [.window(1, 11), .window(2, 21), .window(1, 12)], selection: 0)])
    }

    @Test func theLastAppQuittingEndsTheSession() {
        var state = SwitcherState(timing: .test)
        _ = state.handle(.open(items: [.window(1, 11), .window(1, 12)], frontmost: nil, backward: false), at: 0)
        #expect(state.handle(.appTerminated(1), at: 0.05) == [.end])
    }
}
