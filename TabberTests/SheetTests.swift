import CoreGraphics
import Testing
@testable import Tabber

private nonisolated let ownPID: pid_t = 99
private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

/// Recorded on macOS 27.2: TextEdit's Save sheet, just in front of its window and centered on it.
@Suite struct SheetTests {
    private let parent = CGRect(x: 175, y: 95, width: 586, height: 488)
    private let sheet = CGRect(x: 273, y: 230, width: 390, height: 218)

    private func classify(_ windows: [WindowInfo], mappedByAX: Set<CGWindowID> = []) -> [CGWindowID] {
        AppFilter.classify(windows: windows, apps: Set(windows.map(\.ownerPID)).map { AppInfo(pid: $0) },
                           screens: [screen], spaces: nil, ownPID: ownPID,
                           evidence: WindowClassifier.Evidence(mappedByAX: mappedByAX)).map(\.window.number)
    }

    private func at(_ bounds: CGRect, _ number: CGWindowID, pid: pid_t = 1) -> WindowInfo {
        WindowInfo(ownerPID: pid, bounds: bounds, isOnscreen: true, number: number)
    }

    @Test func aSaveSheetIsPartOfItsWindow() {
        let other = CGRect(x: 146, y: 66, width: 586, height: 488)
        #expect(classify([at(sheet, 3961), at(parent, 3959), at(other, 3951)]) == [3959, 3951])
    }

    @Test func anotherAppsWindowInFrontIsNoSheet() {
        // The parent must be the same app's next window behind it.
        #expect(classify([at(sheet, 10, pid: 2), at(parent, 11)]) == [10, 11])
        #expect(classify([at(sheet, 10), at(parent, 11, pid: 2), at(parent, 12)]) == [11, 12])
    }

    @Test func offCenterOrOverhangingWindowsStay() {
        #expect(classify([at(sheet.offsetBy(dx: 40, dy: 0), 10), at(parent, 11)]) == [10, 11])
        #expect(classify([at(CGRect(x: 175, y: 50, width: 586, height: 100), 10), at(parent, 11)]) == [10, 11])
        // A window behind a smaller one isn't its sheet, and same-size windows aren't either.
        #expect(classify([at(parent, 10), at(sheet, 11)]) == [10, 11])
        #expect(classify([at(parent, 10), at(parent, 11)]) == [10, 11])
    }

    // A real window placed centered over a bigger one (SwiftUI's default placement) has a sheet's geometry.

    @Test func aCenteredWindowThatAccessibilityListsAsAWindowStays() {
        #expect(classify([at(sheet, 10), at(parent, 11)], mappedByAX: [10, 11]) == [10, 11])
    }

    @Test func aCenteredSheetThatAccessibilityDoesntListIsStillDropped() {
        // The read keeps AXWindow elements only, so a sheet (AXSheet) is never mapped; its parent is.
        #expect(classify([at(sheet, 10), at(parent, 11)], mappedByAX: [11]) == [11])
    }

    @Test func withoutAccessibilityTheGeometryRuleApplies() {
        #expect(classify([at(sheet, 10), at(parent, 11)]) == [11])
    }
}
