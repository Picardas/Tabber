import CoreGraphics
import Testing
@testable import Tabber

@Suite struct WindowLookupTests {
    @Test func onlyARealWindowIDWithTheIDCallIsLookedFor() {
        #expect(WindowLookup.shouldLook(for: 42, idsAvailable: true))
        #expect(!WindowLookup.shouldLook(for: 0, idsAvailable: true))
        #expect(!WindowLookup.shouldLook(for: 42, idsAvailable: false))
    }

    @Test func anElementIsAWindowOfTheAppOnlyWithItsPidAndTheWindowRole() {
        #expect(WindowLookup.isWindow(owner: 7, role: "AXWindow", of: 7))
        #expect(!WindowLookup.isWindow(owner: 8, role: "AXWindow", of: 7))
        #expect(!WindowLookup.isWindow(owner: nil, role: "AXWindow", of: 7))
        #expect(!WindowLookup.isWindow(owner: 7, role: "AXSheet", of: 7))
        #expect(!WindowLookup.isWindow(owner: 7, role: nil, of: 7))
    }

    @Test func anElementIsACloseButtonOnlyWithMatchingPidSubroleAndEnabled() {
        #expect(WindowLookup.closeButtonSubrole == "AXCloseButton")
        #expect(WindowLookup.isCloseButton(owner: 7, subrole: "AXCloseButton", enabled: true, of: 7))
        #expect(!WindowLookup.isCloseButton(owner: 8, subrole: "AXCloseButton", enabled: true, of: 7))
        #expect(!WindowLookup.isCloseButton(owner: nil, subrole: "AXCloseButton", enabled: true, of: 7))
        #expect(!WindowLookup.isCloseButton(owner: 7, subrole: "AXZoomButton", enabled: true, of: 7))
        #expect(!WindowLookup.isCloseButton(owner: 7, subrole: nil, enabled: true, of: 7))
        #expect(!WindowLookup.isCloseButton(owner: 7, subrole: "AXCloseButton", enabled: false, of: 7))
        #expect(!WindowLookup.isCloseButton(owner: 7, subrole: "AXCloseButton", enabled: nil, of: 7))
    }

    @Test func aKeptElementReportingTheWindowAsAWindowOfTheAppIsVerified() {
        #expect(WindowLookup.verdict(for: .id(42), window: 42, isWindow: { true }) == .verified)
    }

    @Test func aKeptElementWhosePidOrRoleNoLongerMatchesIsDropped() {
        #expect(WindowLookup.verdict(for: .id(42), window: 42, isWindow: { false }) == .drop)
    }

    @Test func aKeptElementReportingAnotherWindowIsDroppedWithoutAskingMore() {
        var asked = false
        let verdict = WindowLookup.verdict(for: .id(43), window: 42, isWindow: {
            asked = true
            return true
        })
        #expect(verdict == .drop)
        #expect(!asked)
    }

    @Test func aGoneElementIsDroppedAndAnUnansweredOneKept() {
        #expect(WindowLookup.verdict(for: .invalidElement, window: 42, isWindow: { true }) == .drop)
        #expect(WindowLookup.verdict(for: .failed, window: 42, isWindow: { true }) == .unreadable)
        #expect(WindowLookup.verdict(for: .stalled, window: 42, isWindow: { true }) == .unreadable)
    }

    @Test func onlyTheAcceptedIDsAreTrusted() {
        let read = [AccessibilityWindow(frame: .null, isMinimized: false, title: "", reportedWindowID: 10, windowID: 99),
                    AccessibilityWindow(frame: .null, isMinimized: false, title: "", reportedWindowID: 11),
                    AccessibilityWindow(frame: .null, isMinimized: false, title: "", reportedWindowID: 11)]
        // Two elements reporting 11 (a duplicate): the check accepts neither, and a stale ID is cleared.
        let trusted = WindowLookup.trusting([10, nil, nil], in: read)
        #expect(trusted.map(\.windowID) == [10, nil, nil])
        #expect(trusted.map(\.reportedWindowID) == [10, 11, 11])
    }

    @Test func aContradictedWindowSaysWhatStoodIn() {
        #expect(WindowLookup.contradictionNote(5, used: [5], standIns: [5]) == "used kept element")
        #expect(WindowLookup.contradictionNote(5, used: [], standIns: [5]) == "kept element not verified")
        #expect(WindowLookup.contradictionNote(5, used: [], standIns: []) == "no kept element from before this ⌘⇥")
    }

    @Test func anActionUsesAnAcceptedAXWindowsElementElseTheKeptOne() {
        // Found by window ID among AXWindows, or else via a kept element (re-verified by the caller).
        #expect(KeptElements.actionSource(accepted: [nil, 42, 7], window: 42) == .axWindows(1))
        #expect(KeptElements.actionSource(accepted: [nil, 7], window: 42) == .kept)
    }
}
