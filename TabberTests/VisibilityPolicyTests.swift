import Testing
@testable import Tabber

@Suite struct VisibilityPolicyTests {
    @Test func eachSettingListsItsOwnWindows() {
        let all = WindowState.allCases
        #expect(all.filter(VisibilityPolicy().includes) == [.visible])
        #expect(all.filter(VisibilityPolicy(showMinimized: true).includes) == [.visible, .minimized, .offscreenUnknown])
        #expect(all.filter(VisibilityPolicy(allDesktops: true).includes) == [.visible, .otherDesktop, .offscreenUnknown])
        // Full-screen apps alone: no other off-screen windows, and not the unknown ones (without the spaces).
        #expect(all.filter(VisibilityPolicy(fullScreen: true).includes) == [.visible, .fullScreen])
        #expect(VisibilityPolicy(fullScreen: true).listsOffscreenWindows)
        #expect(all.filter(VisibilityPolicy(showHidden: true).includes) == [.visible, .hidden])
    }

    @Test func allDesktopsAndFullScreenAreIndependent() {
        let onlyDesktops = VisibilityPolicy(allDesktops: true, fullScreen: false)
        #expect(onlyDesktops.includes(.otherDesktop))
        #expect(!onlyDesktops.includes(.fullScreen))

        let onlyFullScreen = VisibilityPolicy(allDesktops: false, fullScreen: true)
        #expect(onlyFullScreen.includes(.fullScreen))
        #expect(!onlyFullScreen.includes(.otherDesktop))
    }

    @Test func everythingOnStillLeavesHelpersOut() {
        #expect(!VisibilityPolicy.all(true).includes(.helper))
        #expect(VisibilityPolicy.all(false) == VisibilityPolicy())
    }

    @Test func theSpacesAreReadOnlyWhenAnOffscreenWindowCanBeListed() {
        #expect(!VisibilityPolicy().listsOffscreenWindows)
        #expect(!VisibilityPolicy(allWindows: true).listsOffscreenWindows)
        for policy in [VisibilityPolicy(showMinimized: true), VisibilityPolicy(showHidden: true),
                       VisibilityPolicy(allDesktops: true), VisibilityPolicy(fullScreen: true)] {
            #expect(policy.listsOffscreenWindows)
            #expect(policy.needsOffscreenWindows)
        }
    }

    /// Apps mode tells an app with no windows (listed) from one whose windows are all off
    /// screen and left out (not listed), so it always reads the off-screen ones.
    /// Windows mode reads them whenever an off-screen window can be listed or windowless apps
    /// can be listed (`!hideAppsWithoutWindows`).
    @Test func appsModeAlwaysReadsTheSpacesAndWindowsModeFollowsItsToggles() {
        for bits in 0..<16 {
            for allWindows in [false, true] {
                for hideAppsWithoutWindows in [false, true] {
                    let policy = VisibilityPolicy(showMinimized: bits & 1 != 0, showHidden: bits & 2 != 0,
                                                  allDesktops: bits & 4 != 0, allWindows: allWindows,
                                                  fullScreen: bits & 8 != 0,
                                                  hideAppsWithoutWindows: hideAppsWithoutWindows)
                    #expect(policy.wantsSpaces == (!allWindows || bits != 0 || !hideAppsWithoutWindows),
                            "\(bits) \(allWindows) \(hideAppsWithoutWindows)")
                }
            }
        }
    }

    @Test func appsModeAlwaysReadsOffscreenWindowsAndWindowsModeOnlyWhenListed() {
        #expect(VisibilityPolicy().needsOffscreenWindows)
        #expect(VisibilityPolicy(allWindows: true).needsOffscreenWindows)
        #expect(!VisibilityPolicy(allWindows: true, hideAppsWithoutWindows: true).needsOffscreenWindows)
        #expect(VisibilityPolicy(showMinimized: true, allWindows: true, hideAppsWithoutWindows: true).needsOffscreenWindows)
    }
}

@Suite struct DetailsReadTests {
    @Test func windowsModeReadsTitles() {
        let policy = VisibilityPolicy(allWindows: true)
        #expect(policy.detailsRead(hasSpaces: true) == .titles)
        #expect(policy.detailsRead(hasSpaces: false) == .titles)
    }

    @Test func appsModeReadsOnlyWhenItCanChangeTheList() {
        #expect(VisibilityPolicy().detailsRead(hasSpaces: false) == .none)
        #expect(VisibilityPolicy(showHidden: true, fullScreen: true).detailsRead(hasSpaces: false) == .none)
        #expect(VisibilityPolicy(showMinimized: true).detailsRead(hasSpaces: false) == .states)
        #expect(VisibilityPolicy(allDesktops: true).detailsRead(hasSpaces: false) == .states)
        // The window server's spaces tell them apart already.
        #expect(VisibilityPolicy(showMinimized: true, allDesktops: true).detailsRead(hasSpaces: true) == .none)
    }
}
