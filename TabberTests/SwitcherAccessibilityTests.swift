import CoreGraphics
import Testing
@testable import Tabber

/// What the native switcher posts, from an accessibility log of the Dock.
@Suite struct SwitcherAccessibilityTests {
    @Test func showingPostsTheSelectionThenCreatedThenFocus() {
        #expect(SwitcherAccessibility.events(wasShown: false, isShown: true, selectionChanged: true)
            == [.selectedChildrenChanged, .created, .focusedElementChanged])
    }

    @Test func aStepHoverOrReloadPostsOnlyTheSelection() {
        #expect(SwitcherAccessibility.events(wasShown: true, isShown: true, selectionChanged: true) == [.selectedChildrenChanged])
    }

    @Test func noChangePostsNothing() {
        #expect(SwitcherAccessibility.events(wasShown: true, isShown: true, selectionChanged: false).isEmpty)
    }

    @Test func aQuickTapThatNeverShowsPostsNothing() {
        #expect(SwitcherAccessibility.events(wasShown: false, isShown: false, selectionChanged: true).isEmpty)
    }

    @Test func showingAnnouncesTheSelectedApp() {
        #expect(SwitcherAccessibility.events(wasShown: false, isShown: true, selectionChanged: true, selectedName: "Finder")
            == [.selectedChildrenChanged, .created, .focusedElementChanged, .announce("Finder")])
    }

    @Test func aStepAnnouncesTheNewApp() {
        #expect(SwitcherAccessibility.events(wasShown: true, isShown: true, selectionChanged: true, selectedName: "Calculator")
            == [.selectedChildrenChanged, .announce("Calculator")])
    }

    @Test func aReloadThatKeepsTheSelectedAppSaysNothing() {
        #expect(SwitcherAccessibility.events(wasShown: true, isShown: true, selectionChanged: false, selectedName: "Finder").isEmpty)
    }

    @Test func dismissingAndUnnamedAppsAnnounceNothing() {
        #expect(SwitcherAccessibility.events(wasShown: true, isShown: false, selectionChanged: false, selectedName: "Finder")
            == [.destroyed])
        #expect(SwitcherAccessibility.events(wasShown: false, isShown: true, selectionChanged: true, selectedName: "")
            == [.selectedChildrenChanged, .created, .focusedElementChanged])
    }

    @Test func dismissingPostsDestroyed() {
        #expect(SwitcherAccessibility.events(wasShown: true, isShown: false, selectionChanged: false) == [.destroyed])
    }

    @Test func theListReadsAsTheNativeSwitcher() {
        #expect(SwitcherAccessibility.subrole == "AXProcessSwitcherList")
        #expect(SwitcherAccessibility.roleDescription == "process switcher list")
    }

    @Test func afterScrollingTheSelectedItemIsAmongTheChildren() {
        var layout = SwitcherLayout(count: 100, available: PanelPlacement.availableSize(
            screenFrame: CGRect(origin: .zero, size: air), topInset: 0))
        for target in [0, 61, 62, 80, 99, 3] {
            layout.scroll(toShow: target)
            #expect(layout.visibleRange.contains(target))
        }
    }

    @Test func orientationFollowsTheLayoutStyle() {
        #expect(SwitcherAccessibility.orientation(for: .icons) == .horizontal)
        #expect(SwitcherAccessibility.orientation(for: .list) == .vertical)
    }
}
