import CoreGraphics
import Testing
@testable import Tabber

@Suite struct WindowMatcherTests {
    /// An element whose ID `AXWindowIDCheck` accepted (`id`), or none.
    private func ax(_ x: CGFloat, id: CGWindowID? = nil, minimized: Bool = false, title: String = "") -> AccessibilityWindow {
        AccessibilityWindow(frame: windowFrame(x), isMinimized: minimized, title: title, reportedWindowID: id, windowID: id)
    }

    private func window(_ number: CGWindowID, x: CGFloat) -> WindowInfo {
        WindowInfo(ownerPID: 1, bounds: windowFrame(x), isOnscreen: false, number: number)
    }

    @Test func matchesByTheAcceptedIDAlone() {
        let windows = [window(5, x: 100), window(6, x: 300), window(7, x: 900)]
        #expect(WindowMatcher.match(windows, [ax(900, id: 6), ax(100, id: 5)]) == [5: 1, 6: 0])
    }

    // One approach: the same frame without an accepted ID is no match.
    @Test func aFrameAloneNeverMatches() {
        #expect(WindowMatcher.match([window(5, x: 100)], [ax(100)]).isEmpty)
        // Reported but not accepted is no match either.
        let reported = AccessibilityWindow(frame: windowFrame(100), isMinimized: false, title: "", reportedWindowID: 5)
        #expect(WindowMatcher.match([window(5, x: 100)], [reported]).isEmpty)
    }

    // Two windows on one frame are told apart by their IDs.
    @Test func windowsOnTheSameFrameAreToldApartByID() {
        let stacked = [window(5, x: 100), window(6, x: 100)]
        #expect(WindowMatcher.match(stacked, [ax(100, id: 6), ax(100, id: 5)]) == [5: 1, 6: 0])
    }

    @Test func anIDOfAWindowNotGivenIsNoMatch() {
        #expect(WindowMatcher.match([window(5, x: 100)], [ax(100, id: 42)]).isEmpty)
        #expect(WindowMatcher.match([window(0, x: 100)], [ax(100, id: 0)]).isEmpty)
    }

    @Test func accessibilityTellsMinimizedFromOtherDesktops() {
        let windows = [classified(5, pid: 1, .offscreenUnknown, x: 100), classified(6, pid: 1, .offscreenUnknown, x: 300),
                       classified(7, pid: 1, .visible, x: 500), classified(8, pid: 2, .offscreenUnknown, x: 100)]
        // App 2 wasn't read in time: its window stays unknown.
        let details = WindowDetailsSnapshot(windows: [1: [ax(500, id: 7), ax(100, id: 5, minimized: true)]])
        #expect(WindowMatcher.refine(windows, details: details).map(\.state)
            == [.minimized, .otherDesktop, .visible, .offscreenUnknown])
    }

    // An element without an accepted ID could be any of the
    // app's windows, say a minimized one whose ID call failed, so none of them is called
    // another desktop's (which *All desktops* off would wrongly leave out).
    @Test func anElementWithoutAnAcceptedIDLeavesTheAppsWindowsUnknown() {
        let windows = [classified(5, pid: 1, .offscreenUnknown, x: 100), classified(6, pid: 1, .offscreenUnknown, x: 300),
                       classified(7, pid: 2, .offscreenUnknown, x: 100)]
        let details = WindowDetailsSnapshot(windows: [1: [ax(100, id: 5, minimized: true), ax(300, minimized: true)],
                                                      2: []])
        // App 2 reports nothing at all: every element (none) has an ID, so its window is another desktop's.
        #expect(WindowMatcher.refine(windows, details: details).map(\.state)
            == [.offscreenUnknown, .offscreenUnknown, .otherDesktop])
    }

    private func remote(_ x: CGFloat, id: CGWindowID, title: String = "") -> AccessibilityWindow {
        var element = ax(x, id: id, title: title)
        element.isRemote = true
        return element
    }

    // A remote element is a window on another desktop: it says nothing about minimized windows,
    // and never makes the app's other windows unknown.
    @Test func remoteElementsTakeNoPartInRefining() {
        let windows = [classified(5, pid: 1, .offscreenUnknown, x: 100), classified(6, pid: 1, .offscreenUnknown, x: 300)]
        let withID = WindowDetailsSnapshot(windows: [1: [ax(100, id: 5, minimized: true), remote(300, id: 6)]])
        #expect(WindowMatcher.refine(windows, details: withID).map(\.state) == [.minimized, .otherDesktop])
        var unchecked = remote(300, id: 6)
        unchecked.windowID = nil
        let withoutID = WindowDetailsSnapshot(windows: [1: [ax(100, id: 5, minimized: true), unchecked]])
        #expect(WindowMatcher.refine(windows, details: withoutID).map(\.state) == [.minimized, .otherDesktop])
    }

    @Test func remoteElementsMatchForTitlesOnly() {
        let windows = [window(5, x: 100), window(6, x: 300)]
        let elements = [ax(100, id: 5), remote(300, id: 6)]
        #expect(WindowMatcher.match(windows, elements) == [5: 0, 6: 1])
        #expect(WindowMatcher.match(windows, elements, includeRemote: false) == [5: 0])
        let details = WindowDetailsSnapshot(windows: [1: [remote(300, id: 6, title: "Elsewhere")]])
        #expect(WindowMatcher.titles(for: [classified(6, pid: 1, .otherDesktop, x: 300)], details: details)
            == [6: "Elsewhere"])
    }

    @Test func titlesOfMatchedWindows() {
        let windows = [classified(5, pid: 1, .visible, x: 100), classified(6, pid: 1, .visible, x: 300),
                       classified(7, pid: 1, .visible, x: 600)]
        let details = WindowDetailsSnapshot(windows: [1: [ax(300, id: 6, title: "Ideas"), ax(100, id: 5, title: ""),
                                                          ax(600, title: "Unmatched")]])
        #expect(WindowMatcher.titles(for: windows, details: details) == [6: "Ideas"])
    }
}
