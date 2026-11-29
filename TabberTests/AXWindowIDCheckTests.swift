import CoreGraphics
import Foundation
import Testing
@testable import Tabber

private let launched = Date(timeIntervalSinceReferenceDate: 700_000_000)

private func element(_ id: CGWindowID?, frame: CGRect = windowFrame(100), minimized: Bool = false,
                     title: String = "") -> AccessibilityWindow {
    AccessibilityWindow(frame: frame, isMinimized: minimized, title: title, reportedWindowID: id)
}

private func cgWindow(_ number: CGWindowID, pid: pid_t = 1, frame: CGRect = windowFrame(100), layer: Int = 0,
                      onscreen: Bool = true) -> WindowInfo {
    WindowInfo(ownerPID: pid, layer: layer, bounds: frame, isOnscreen: onscreen, number: number)
}

private func context(_ windows: [WindowInfo], extra: [pid_t: Set<CGWindowID>] = [:],
                     shown: Set<CGWindowID>? = nil, minimizedTags: [CGWindowID: Bool]? = nil) -> AXWindowIDCheck.Context {
    var numbers = Dictionary(grouping: windows, by: \.ownerPID).mapValues { Set($0.map(\.number)) }
    numbers.merge(extra) { $0.union($1) }
    return AXWindowIDCheck.Context(numbers: numbers, windows: windows, shown: shown, minimizedTags: minimizedTags)
}

@Suite struct AXWindowIDCheckTests {
    @Test func aCorrectIDOfTheSameAppIsAccepted() {
        let outcome = AXWindowIDCheck.check([element(5)], pid: 1, sameLaunch: true, in: context([cgWindow(5)]))
        #expect(outcome.ids == [5])
        #expect(outcome.isConclusive)
    }

    // Stage Manager (measured 23 Nov 2026): the window server has the strip's thumbnail or a parked
    // frame, Accessibility the full window. A correct ID still maps, so titles and finding work there.
    @Test func aStageManagerThumbnailMapsByIDThoughTheFramesDiffer() {
        let thumbnail = cgWindow(5, frame: CGRect(x: 12, y: 300, width: 66, height: 82))
        let parked = cgWindow(6, frame: CGRect(x: -137, y: 367, width: 121, height: 99), onscreen: false)
        let elements = [element(5, frame: windowFrame(300), title: "Notes"),
                        element(6, frame: windowFrame(900), title: "Ideas")]
        let outcome = AXWindowIDCheck.check(elements, pid: 1, sameLaunch: true, in: context([thumbnail, parked]))
        #expect(outcome.ids == [5, 6])
        #expect(outcome.isConclusive)
        // And through the snapshot: both get their titles.
        let details = WindowDetailsSnapshot(windows: [1: elements], launchDates: [1: launched],
                                            windowNumbers: [1: [5, 6]])
        let result = SwitcherSnapshot.take(windows: [thumbnail, parked], apps: [AppInfo(pid: 1, launchDate: launched)],
                                           frontmost: nil, mru: MRUList(),
                                           screens: [CGRect(x: 0, y: 0, width: 1470, height: 923)],
                                           policy: VisibilityPolicy(allWindows: true),
                                           spaces: SpaceSnapshot(current: [1], shown: [1: [5, 6]], all: [1: [5, 6]]),
                                           ownPID: 99, now: launched, details: details)
        #expect(result.titles == [5: "Notes", 6: "Ideas"])
        #expect(result.titleMatch?.report.matched == 2)
    }

    @Test func anIDOfAnotherAppIsNotAccepted() {
        let outcome = AXWindowIDCheck.check([element(5)], pid: 1, sameLaunch: true, in: context([cgWindow(5, pid: 2)]))
        #expect(outcome.ids == [nil])
        #expect(outcome.isConclusive)
    }

    @Test func anIDMissingFromTheRawListIsNotAccepted() {
        let outcome = AXWindowIDCheck.check([element(77)], pid: 1, sameLaunch: true, in: context([cgWindow(5)]))
        #expect(outcome.ids == [nil])
    }

    @Test func anIDOfZeroOrNoneIsNotAccepted() {
        let outcome = AXWindowIDCheck.check([element(0), element(nil)], pid: 1, sameLaunch: true,
                                            in: context([cgWindow(5)], extra: [1: [0]]))
        #expect(outcome.ids == [nil, nil])
    }

    @Test func anIDTwoElementsReportIsNotAcceptedForEither() {
        let elements = [element(5), element(5, frame: windowFrame(600)), element(6, frame: windowFrame(900))]
        let windows = [cgWindow(5), cgWindow(6, frame: windowFrame(900))]
        let outcome = AXWindowIDCheck.check(elements, pid: 1, sameLaunch: true, in: context(windows))
        #expect(outcome.ids == [nil, nil, 6])
        #expect(outcome.isConclusive)
    }

    // A sheet reporting its parent's ID makes two elements with one ID: neither is mapped by it.
    @Test func aSheetReportingItsParentsIDLeavesBothUnmapped() {
        let parent = cgWindow(5, frame: CGRect(x: 100, y: 100, width: 586, height: 488))
        let sheet = cgWindow(6, frame: CGRect(x: 198, y: 128, width: 390, height: 218))
        let elements = [element(5, frame: parent.bounds), element(5, frame: sheet.bounds)]
        let outcome = AXWindowIDCheck.check(elements, pid: 1, sameLaunch: true, in: context([sheet, parent]))
        #expect(outcome.ids == [nil, nil])
    }

    @Test func aReadMadeForAnotherLaunchIsNotAccepted() {
        let outcome = AXWindowIDCheck.check([element(5)], pid: 1, sameLaunch: false, in: context([cgWindow(5)]))
        #expect(outcome.ids == [nil])
        let details = WindowDetailsSnapshot(windows: [1: [element(5)]], launchDates: [1: launched],
                                            windowNumbers: [1: [5]])
        let other = launched.addingTimeInterval(30)
        let checked = AXWindowIDCheck.validate(details, launchDates: [1: other], context: context([cgWindow(5)]))
        #expect(checked.details.windows[1]?.first?.windowID == nil)
        let same = AXWindowIDCheck.validate(details, launchDates: [1: launched], context: context([cgWindow(5)]))
        #expect(same.details.windows[1]?.first?.windowID == 5)
        // A read with no launch date recorded (one from the cache) can't be told to be the session's app's.
        let unknown = WindowDetailsSnapshot(windows: [1: [element(5)]], windowNumbers: [1: [5]])
        #expect(AXWindowIDCheck.validate(unknown, launchDates: [1: launched], context: context([cgWindow(5)]))
            .details.windows[1]?.first?.windowID == nil)
    }

    @Test func aFrameThatPointsAtAnotherOfTheAppsWindowsIsAContradiction() {
        let windows = [cgWindow(5, frame: windowFrame(100)), cgWindow(6, frame: windowFrame(600))]
        let outcome = AXWindowIDCheck.check([element(5, frame: windowFrame(600))], pid: 1, sameLaunch: true,
                                            in: context(windows))
        #expect(outcome.ids == [nil])
        #expect(outcome.contradictions == [0])
        let details = WindowDetailsSnapshot(windows: [1: [element(5, frame: windowFrame(600))]],
                                            launchDates: [1: launched], windowNumbers: [1: [5, 6]])
        let checked = AXWindowIDCheck.validate(details, launchDates: [1: launched], context: context(windows))
        #expect(checked.contradictions == 1)
    }

    // Two windows on the element's frame: the frame points at neither, so it doesn't contradict.
    @Test func aFrameSharedByTwoWindowsIsNoContradiction() {
        let windows = [cgWindow(5, frame: windowFrame(100)), cgWindow(6, frame: windowFrame(600)),
                       cgWindow(7, frame: windowFrame(600))]
        let outcome = AXWindowIDCheck.check([element(5, frame: windowFrame(600))], pid: 1, sameLaunch: true,
                                            in: context(windows))
        #expect(outcome.ids == [5])
    }

    @Test func aMinimizedElementWhoseWindowIsShownIsAContradiction() {
        let windows = [cgWindow(5, onscreen: false)]
        let shown = AXWindowIDCheck.check([element(5, minimized: true)], pid: 1, sameLaunch: true,
                                          in: context(windows, shown: [5]))
        #expect(shown.ids == [nil])
        #expect(shown.contradictions == [0])
        let minimized = AXWindowIDCheck.check([element(5, minimized: true)], pid: 1, sameLaunch: true,
                                              in: context(windows, shown: []))
        #expect(minimized.ids == [5])
        // With usable tags, a minimized element's window must have the minimized tag too.
        let untagged = AXWindowIDCheck.check([element(5, minimized: true)], pid: 1, sameLaunch: true,
                                             in: context(windows, shown: [], minimizedTags: [5: false]))
        #expect(untagged.contradictions == [0])
        let tagged = AXWindowIDCheck.check([element(5, minimized: true)], pid: 1, sameLaunch: true,
                                           in: context(windows, shown: [], minimizedTags: [5: true]))
        #expect(tagged.ids == [5])
    }

    // An ID of the app's window outside the user layers: that element is accounted for, and no
    // user window is matched to it.
    @Test func anIDOutsideTheUserLayersIsAccountedForAndNotACandidate() {
        let visible = cgWindow(5, frame: windowFrame(100))
        let outcome = AXWindowIDCheck.check([element(900, frame: windowFrame(100))], pid: 1, sameLaunch: true,
                                            in: context([visible], extra: [1: [900]]))
        // Its frame matches window 5, which isn't its window: a contradiction.
        #expect(outcome.contradictions == [0])
        let elsewhere = AXWindowIDCheck.check([element(900, frame: windowFrame(600))], pid: 1, sameLaunch: true,
                                              in: context([visible], extra: [1: [900]]))
        #expect(elsewhere.ids == [900])
        var accounted = element(900, frame: windowFrame(100))
        accounted.windowID = 900
        #expect(WindowMatcher.match([visible], [accounted]).isEmpty)
    }
}

@Suite struct AXWindowIDCheckRemoteTests {
    private func remote(_ id: CGWindowID, frame: CGRect = windowFrame(100)) -> AccessibilityWindow {
        var element = AccessibilityWindow(frame: frame, isMinimized: false, title: "", reportedWindowID: id)
        element.isRemote = true
        return element
    }

    // A window on another desktop or a full-screen space is in that space's shown list.
    @Test func aRemoteElementMapsToAWindowShownOnSomeSpace() {
        let elsewhere = cgWindow(184, onscreen: false)
        let outcome = AXWindowIDCheck.check([remote(184)], pid: 1, sameLaunch: true,
                                            in: context([elsewhere], shown: [184]))
        #expect(outcome.ids == [184])
    }

    // Rule 5: a closed window an app keeps is in a full list only, and may still answer as a window.
    @Test func aRemoteElementOfAKeptClosedWindowIsNotMapped() {
        let kept = cgWindow(700, onscreen: false)
        let outcome = AXWindowIDCheck.check([remote(700)], pid: 1, sameLaunch: true, in: context([kept], shown: []))
        #expect(outcome.ids == [nil])
        #expect(outcome.isConclusive)
    }

    @Test func withoutTheSpacesReadNoRemoteElementIsMapped() {
        let outcome = AXWindowIDCheck.check([remote(184)], pid: 1, sameLaunch: true,
                                            in: context([cgWindow(184, onscreen: false)]))
        #expect(outcome.ids == [nil])
    }

    @Test func aRemoteElementStillNeedsTheOtherRules() {
        let windows = [cgWindow(184, onscreen: false), cgWindow(185, frame: windowFrame(600), onscreen: false)]
        // Of another launch, of a window missing from the list, or pointing at another window by frame.
        #expect(AXWindowIDCheck.check([remote(184)], pid: 1, sameLaunch: false,
                                      in: context(windows, shown: [184])).ids == [nil])
        #expect(AXWindowIDCheck.check([remote(77)], pid: 1, sameLaunch: true,
                                      in: context(windows, shown: [77])).ids == [nil])
        #expect(AXWindowIDCheck.check([remote(184, frame: windowFrame(600))], pid: 1, sameLaunch: true,
                                      in: context(windows, shown: [184, 185])).contradictions == [0])
    }
}

@Suite struct AXWindowIDCheckContradictionDetailTests {
    @Test func aFrameContradictionNamesTheWindowItMatches() {
        let windows = [cgWindow(5, frame: windowFrame(100)), cgWindow(6, frame: windowFrame(600))]
        let outcome = AXWindowIDCheck.check([element(5, frame: windowFrame(600))], pid: 1, sameLaunch: true,
                                            in: context(windows))
        #expect(outcome.details == [AXWindowIDCheck.Contradiction(pid: 1, reported: 5, frame: windowFrame(600),
                                                                  isMinimized: false, matched: 6,
                                                                  matchedFrame: windowFrame(600))])
        #expect(outcome.details.first?.description
            == "element reports 5 (frame 600,100 400×300, minimized false); its frame matches window 6 (frame 600,100 400×300)")
    }

    @Test func aMinimizedContradictionSaysSo() {
        let outcome = AXWindowIDCheck.check([element(5, minimized: true)], pid: 1, sameLaunch: true,
                                            in: context([cgWindow(5, onscreen: false)], shown: [5]))
        #expect(outcome.details.first?.matched == nil)
        #expect(outcome.details.first?.description.hasSuffix("minimized while shown, or without the minimized tag") == true)
    }

    @Test func whereTheWindowIsComesFromTheSpaces() {
        let spaces = SpaceSnapshot(current: [1], shown: [1: [5], 2: [6], 3: [7]], all: [:], fullScreen: [3])
        #expect(WindowSpace.of(5, in: spaces) == .current)
        #expect(WindowSpace.of(6, in: spaces) == .otherDesktop)
        #expect(WindowSpace.of(7, in: spaces) == .fullScreen)
        #expect(WindowSpace.of(8, in: spaces) == .none)
        #expect(WindowSpace.of(5, in: nil) == .unknown)
    }
}

@Suite struct AXWindowIDGateTests {
    @Test func onlyCheckedMajorsMakeTheCall() {
        #expect(AXWindowIDGate.isSupported(osMajor: 27))
        #expect(!AXWindowIDGate.isSupported(osMajor: 28))
    }

    @Test func theGateTheKillSwitchAndTheSymbolEachTurnItOff() {
        #expect(AXWindowIDGate.status(osMajor: 27, isDisabled: false, hasSymbol: true) == .available)
        #expect(AXWindowIDGate.status(osMajor: 28, isDisabled: false, hasSymbol: true) == .untestedMacOS)
        #expect(AXWindowIDGate.status(osMajor: 27, isDisabled: true, hasSymbol: true) == .disabled)
        #expect(AXWindowIDGate.status(osMajor: 27, isDisabled: false, hasSymbol: false) == .missingSymbol)
    }

    @Test func theKillSwitchComesFirstEvenOnAnUntestedMacOS() {
        #expect(AXWindowIDGate.status(osMajor: 28, isDisabled: true, hasSymbol: false) == .disabled)
        #expect(AXWindowIDGate.status(osMajor: 28, isDisabled: false, hasSymbol: false) == .untestedMacOS)
    }

    @Test func theSymbolIsLookedUpOnlyPastTheKillSwitchAndTheGate() {
        var asked = 0
        func lookUp() -> Bool {
            asked += 1
            return true
        }
        // Called outside `#expect`, which evaluates a call's arguments itself to show them.
        let untested = AXWindowIDGate.status(osMajor: 28, isDisabled: false, hasSymbol: lookUp())
        let disabled = AXWindowIDGate.status(osMajor: 27, isDisabled: true, hasSymbol: lookUp())
        #expect(untested == .untestedMacOS)
        #expect(disabled == .disabled)
        #expect(asked == 0)
        let available = AXWindowIDGate.status(osMajor: 27, isDisabled: false, hasSymbol: lookUp())
        #expect(available == .available)
        #expect(asked == 1)
    }
}
