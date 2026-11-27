import CoreGraphics
import Testing
@testable import Tabber

// Main display, a second display to its right, and one above the main display.
private let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let right = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
private let above = CGRect(x: 0, y: 900, width: 1440, height: 900)
private let screens = [main, right, above]

@Suite struct ScreenChoiceTests {
    @Test func pointerInsideADisplayPicksIt() {
        #expect(ScreenChoice.index(of: CGPoint(x: 700, y: 450), in: screens) == 0)
        #expect(ScreenChoice.index(of: CGPoint(x: 2000, y: 500), in: screens) == 1)
        #expect(ScreenChoice.index(of: CGPoint(x: 700, y: 1200), in: screens) == 2)
    }

    @Test func topEdgeBelongsToTheDisplayBelowItsTopRow() {
        // A pointer pinned to the top of the main display reports y == maxY.
        #expect(ScreenChoice.index(of: CGPoint(x: 700, y: 900), in: [main, right]) == 0)
        #expect(ScreenChoice.index(of: CGPoint(x: 700, y: 900), in: screens) == 0)
        #expect(ScreenChoice.index(of: CGPoint(x: 700, y: 1800), in: screens) == 2)
    }

    @Test func bottomAndRightEdgesAreExclusive() {
        #expect(ScreenChoice.index(of: CGPoint(x: 700, y: 0), in: [main]) == nil)
        #expect(ScreenChoice.index(of: CGPoint(x: 1440, y: 450), in: screens) == 1)
        #expect(ScreenChoice.index(of: CGPoint(x: 0, y: 450), in: screens) == 0)
    }

    @Test func pointerOutsideEveryDisplayPicksNone() {
        #expect(ScreenChoice.index(of: CGPoint(x: -10, y: 450), in: screens) == nil)
        #expect(ScreenChoice.index(of: CGPoint(x: 700, y: 450), in: []) == nil)
    }
}
