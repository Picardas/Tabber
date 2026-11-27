import Foundation
import Testing
@testable import Tabber

@Suite struct SpaceLayoutTests {
    private func display(_ name: String = "main", current: UInt64, spaces: [UInt64], fullScreen: Set<UInt64> = []) -> DisplaySpaces {
        DisplaySpaces(display: name, current: current, spaces: spaces, fullScreen: fullScreen)
    }

    @Test func onADesktopOnlyThatDesktopIsCurrentAndRemembered() {
        let result = SpaceLayout.current(displays: [display(current: 5, spaces: [1, 5, 745], fullScreen: [745])], lastOrdinary: [:])
        #expect(result.current == [5])
        #expect(result.lastOrdinary == ["main": 5])
    }

    @Test func insideAFullScreenAppTheLastDesktopCountsToo() {
        let result = SpaceLayout.current(displays: [display(current: 745, spaces: [1, 5, 745], fullScreen: [745])],
                                         lastOrdinary: ["main": 5])
        #expect(result.current == [745, 5])
        #expect(result.lastOrdinary == ["main": 5])
    }

    @Test func withoutARememberedDesktopTheFirstOrdinaryOneCounts() {
        let result = SpaceLayout.current(displays: [display(current: 745, spaces: [1, 5, 745], fullScreen: [745])], lastOrdinary: [:])
        #expect(result.current == [745, 1])
    }

    @Test func aRememberedDesktopThatIsGoneIsNotUsed() {
        let result = SpaceLayout.current(displays: [display(current: 745, spaces: [1, 745], fullScreen: [745])],
                                         lastOrdinary: ["main": 5])
        #expect(result.current == [745, 1])
    }

    @Test func eachDisplayIsWorkedOutOnItsOwn() {
        let result = SpaceLayout.current(displays: [display("a", current: 745, spaces: [1, 745], fullScreen: [745]),
                                                    display("b", current: 9, spaces: [9, 12])],
                                         lastOrdinary: [:])
        #expect(result.current == [745, 1, 9])
        #expect(result.lastOrdinary == ["b": 9])
    }

    @Test func theSpaceTypeIsReadAsANumberOrANumericString() {
        #expect(SpaceLayout.isFullScreen(type: NSNumber(value: 4)))
        #expect(SpaceLayout.isFullScreen(type: "4"))
        #expect(!SpaceLayout.isFullScreen(type: NSNumber(value: 0)))
        #expect(!SpaceLayout.isFullScreen(type: "full"))
        #expect(!SpaceLayout.isFullScreen(type: nil))
    }
}
