import CoreGraphics
import Foundation
import Testing
@testable import Tabber

private let timing = SwitcherState.Timing.test

/// A session opened at time 0 with ⌘ and Tab still held.
private func opened(_ items: [SwitcherItemID], frontmost: SwitcherItemID?, backward: Bool = false) -> SwitcherState {
    var state = SwitcherState(timing: timing)
    _ = state.handle(.open(items: items, frontmost: frontmost, backward: backward), at: 0)
    return state
}

/// A session whose panel is showing, with Tab released.
private func shown(_ items: [SwitcherItemID], frontmost: SwitcherItemID? = nil, backward: Bool = false) -> SwitcherState {
    var state = opened(items, frontmost: frontmost ?? items.first, backward: backward)
    _ = state.handle(.tabUp, at: 0.05)
    _ = state.handle(.tick(commandDown: true), at: 0.2)
    return state
}

@Suite struct SwitcherOpenTests {
    @Test func openBeginsWithoutShowing() {
        var state = SwitcherState(timing: timing)
        #expect(state.handle(.open(items: [1, 2, 3], frontmost: 1, backward: false), at: 0) == [.begin])
        #expect(state.isActive)
        #expect(state.phase == .pending(showAt: 0.12))
        #expect(state.selection == 1)
    }

    @Test func noItemsStartsNoSession() {
        var state = SwitcherState(timing: timing)
        #expect(state.handle(.open(items: [], frontmost: nil, backward: false), at: 0) == [])
        #expect(!state.isActive)
        #expect(state.handle(.tick(commandDown: false), at: 0.1) == [])
    }

    @Test(arguments: [false, true])
    func onlyTheFrontmostAppSelectsIt(backward: Bool) {
        var state = opened([5], frontmost: 5, backward: backward)
        #expect(state.selection == 0)
        #expect(state.handle(.tick(commandDown: false), at: 0.05) == [.activate(5), .end])
    }

    @Test(arguments: [nil, 99] as [SwitcherItemID?])
    func withoutTheFrontmostAppFirstTheFirstItemIsSelected(frontmost: SwitcherItemID?) {
        #expect(opened([7, 8], frontmost: frontmost).selection == 0)
    }

    @Test func backwardSelectsTheLastItem() {
        var state = opened([1, 2, 3], frontmost: 1, backward: true)
        #expect(state.selection == 2)
        #expect(state.handle(.tick(commandDown: false), at: 0.05) == [.activate(3), .end])
    }

    @Test func openWhileActiveIsIgnored() {
        var state = opened([1, 2, 3], frontmost: 1)
        _ = state.handle(.tabUp, at: 0.02)
        #expect(state.handle(.open(items: [9], frontmost: 9, backward: false), at: 0.04) == [])
        #expect(state.items == [1, 2, 3])
        #expect(state.selection == 1)
    }

    @Test func aSessionCanFollowAnother() {
        var state = opened([1, 2], frontmost: 1)
        _ = state.handle(.cancel, at: 0.05)
        #expect(state.handle(.open(items: [3, 4, 5], frontmost: 3, backward: false), at: 1) == [.begin])
        #expect(state.items == [3, 4, 5])
        #expect(state.selection == 1)
        #expect(state.phase == .pending(showAt: 1 + timing.showDelay))
    }
}

@Suite struct SwitcherTapAndHoldTests {
    @Test func quickTapSwitchesToThePreviousAppWithoutShowing() {
        var state = opened([10, 20, 30], frontmost: 10)
        #expect(state.handle(.tick(commandDown: false), at: 0.05) == [.activate(20), .end])
        #expect(!state.isActive)
        #expect(state.items.isEmpty)
    }

    @Test func holdingShowsThePanelAtTheDelay() {
        var state = opened([10, 20, 30], frontmost: 10)
        #expect(state.handle(.tick(commandDown: true), at: 0.119) == [])
        #expect(state.handle(.tick(commandDown: true), at: 0.12) == [.show(items: [10, 20, 30], selection: 1)])
        #expect(state.phase == .shown)
        #expect(state.handle(.tick(commandDown: true), at: 0.2) == [])
    }

    @Test func releasingAfterShowingActivatesTheSelection() {
        var state = shown([10, 20, 30])
        #expect(state.handle(.tick(commandDown: false), at: 0.3) == [.activate(20), .end])
        #expect(state.phase == .idle)
    }

    @Test func tabbingWhilePendingIsShownLater() {
        var state = opened([1, 2, 3], frontmost: 1)
        _ = state.handle(.tabUp, at: 0.02)
        #expect(state.handle(.tabDown(backward: false), at: 0.04) == [])
        #expect(state.handle(.tick(commandDown: true), at: 0.13) == [.show(items: [1, 2, 3], selection: 2)])
    }

    @Test func tabbingQuicklyBeforeReleaseActivatesTheStep() {
        var state = opened([1, 2, 3], frontmost: 1)
        _ = state.handle(.tabUp, at: 0.02)
        _ = state.handle(.tabDown(backward: false), at: 0.04)
        #expect(state.handle(.tick(commandDown: false), at: 0.06) == [.activate(3), .end])
    }

    @Test func eventsWhileIdleDoNothing() {
        var state = SwitcherState(timing: timing)
        let events: [SwitcherState.Event] = [
            .tabDown(backward: false), .tabUp, .move(by: 1), .tick(commandDown: true),
            .tick(commandDown: false), .hover(0), .click(0), .quitSelected, .hideSelected, .closeSelected,
            .appTerminated(1), .windowClosed(11), .cancel,
        ]
        for event in events {
            #expect(state.handle(event, at: 1) == [])
        }
        #expect(!state.isActive)
    }
}

@Suite struct SwitcherNavigationTests {
    @Test(arguments: [
        (1, false, 2), (2, false, 0), (0, true, 2), (1, true, 0),
    ])
    func aFreshTabWrapsAtTheEnds(from start: Int, backward: Bool, to expected: Int) {
        var state = shown([1, 2, 3])
        _ = state.handle(.hover(start), at: 0.3)
        let effects = state.handle(.tabDown(backward: backward), at: 0.31)
        #expect(effects == [.select(expected)])
        #expect(state.selection == expected)
    }

    @Test func shiftTabFromIndexZeroWrapsToTheEnd() {
        var state = shown([1, 2, 3, 4])
        _ = state.handle(.move(by: -1), at: 0.3)
        #expect(state.selection == 0)
        #expect(state.handle(.tabDown(backward: true), at: 0.31) == [.select(3)])
    }

    @Test(arguments: [(-1, 0), (1, 2), (5, 0), (-8, 2), (3, 1)])
    func arrowsMoveAndWrap(offset: Int, expected: Int) {
        var state = shown([1, 2, 3])
        _ = state.handle(.move(by: offset), at: 0.3)
        #expect(state.selection == expected)
    }

    @Test func movingToTheSameItemEmitsNothing() {
        var state = shown([1, 2, 3])
        #expect(state.handle(.move(by: 0), at: 0.3) == [])
        #expect(state.handle(.move(by: 3), at: 0.3) == [])
        var single = shown([1])
        #expect(single.handle(.move(by: 1), at: 0.3) == [])
        #expect(single.handle(.tabDown(backward: true), at: 0.3) == [])
    }

    @Test func aPressAfterALostTabReleaseStillSteps() {
        var state = opened([1, 2, 3, 4], frontmost: 1)
        _ = state.handle(.tick(commandDown: true), at: 0.2)
        #expect(state.handle(.tabDown(backward: false), at: 0.3) == [.select(2)])
        #expect(state.handle(.tabDown(backward: false), at: 0.35) == [.select(3)])
    }

    @Test func aFreshPressRestartsTheRepeatDelay() {
        var state = opened([1, 2, 3, 4, 5, 6], frontmost: 1)
        _ = state.handle(.tick(commandDown: true), at: 0.2)
        _ = state.handle(.tabDown(backward: false), at: 0.4)
        #expect(state.handle(.tick(commandDown: true), at: 0.6) == [])
        #expect(state.handle(.tick(commandDown: true), at: 0.91) == [.select(3)])
    }

    @Test func aFreshPressCanReverseTheRepeat() {
        var state = opened([1, 2, 3, 4], frontmost: 1)
        _ = state.handle(.tick(commandDown: true), at: 0.2)
        #expect(state.handle(.tabDown(backward: true), at: 0.3) == [.select(0)])
        // Held backward from the first app: it stops there rather than wrapping.
        #expect(state.handle(.tick(commandDown: true), at: 0.81) == [])
    }

    @Test func aLostTabReleaseRepeatsOnlyUntilCommandIsReleased() {
        var state = opened([1, 2, 3, 4], frontmost: 1)
        _ = state.handle(.tick(commandDown: true), at: 0.6)
        #expect(state.handle(.tick(commandDown: false), at: 0.65) == [.activate(3), .end])
        #expect(state.handle(.tick(commandDown: true), at: 1) == [])
    }

    @Test func aStalledTimerStepsOnceNotInABurst() {
        var state = shown([1, 2, 3, 4, 5])
        _ = state.handle(.tabDown(backward: false), at: 1)
        #expect(state.handle(.tick(commandDown: true), at: 3) == [.select(3)])
        #expect(state.handle(.tick(commandDown: true), at: 3.05) == [])
    }

    @Test func holdingTabRepeatsAfterTheDelayThenAtTheInterval() {
        var state = opened([1, 2, 3, 4], frontmost: 1)
        #expect(state.handle(.tick(commandDown: true), at: 0.2) == [.show(items: [1, 2, 3, 4], selection: 1)])
        #expect(state.handle(.tick(commandDown: true), at: 0.49) == [])
        #expect(state.handle(.tick(commandDown: true), at: 0.5) == [.select(2)])
        #expect(state.handle(.tick(commandDown: true), at: 0.55) == [])
        #expect(state.handle(.tick(commandDown: true), at: 0.61) == [.select(3)])
        // Held at the last app it stops, as natively.
        #expect(state.handle(.tick(commandDown: true), at: 0.72) == [])
        #expect(state.handle(.tick(commandDown: true), at: 0.83) == [])
        _ = state.handle(.tabUp, at: 0.85)
        // A fresh press wraps round to the first, then holding stops again at the end.
        #expect(state.handle(.tabDown(backward: false), at: 0.9) == [.select(0)])
        #expect(state.handle(.tick(commandDown: true), at: 2) == [.select(1)])
    }

    @Test func holdingAnArrowRepeatsLikeTabAndStopsAtTheEnd() {
        var state = shown([1, 2, 3, 4], frontmost: 1)
        _ = state.handle(.tabUp, at: 0.15)
        #expect(state.handle(.arrowDown(by: 1), at: 1.0) == [.select(2)])
        #expect(state.handle(.tick(commandDown: true), at: 1.49) == [])
        #expect(state.handle(.tick(commandDown: true), at: 1.5) == [.select(3)])
        // Held at the end it stops; releasing ends the repeat.
        #expect(state.handle(.tick(commandDown: true), at: 1.61) == [])
        _ = state.handle(.tabUp, at: 1.65)
        // A fresh ← from the first item wraps, as a single press always has.
        #expect(state.handle(.arrowDown(by: -1), at: 1.7) == [.select(2)])
        _ = state.handle(.tabUp, at: 1.75)
        #expect(state.handle(.tick(commandDown: true), at: 3) == [])
    }

    @Test func holdingShiftTabRepeatsBackwardAndStopsAtTheFirst() {
        var state = shown([1, 2, 3, 4])
        #expect(state.handle(.tabDown(backward: true), at: 1) == [.select(0)])
        #expect(state.handle(.tick(commandDown: true), at: 1.5) == [])
        _ = state.handle(.tabUp, at: 1.55)
        #expect(state.handle(.tabDown(backward: true), at: 1.6) == [.select(3)])
        #expect(state.handle(.tick(commandDown: true), at: 2.1) == [.select(2)])
    }

    @Test func holdingCommandShiftTabFromOpenStopsAtTheFirst() {
        var state = opened([1, 2, 3], frontmost: 1, backward: true)
        var previous = state.selection
        for step in 1...40 {
            _ = state.handle(.tick(commandDown: true), at: Double(step) * 0.05)
            #expect(state.selection <= previous)
            previous = state.selection
        }
        #expect(state.selection == 0)
    }

    // Provisional until checked against native: quitting the selected last app
    // selects the first, wrapping like a fresh press.
    @Test func quittingTheSelectedLastAppSelectsTheFirst() {
        var state = shown([1, 2, 3])
        _ = state.handle(.hover(2), at: 0.3)
        #expect(state.handle(.appTerminated(3), at: 0.4) == [.reload(items: [1, 2], selection: 0)])
    }

    // A quick ⌘⇧⇥ tap switches to the least recent app, so repeated taps
    // cycle through every app rather than flipping between two.
    @Test func aQuickShiftTabTapActivatesTheLastApp() {
        var state = opened([1, 2, 3, 4], frontmost: 1, backward: true)
        #expect(state.handle(.tick(commandDown: false), at: 0.05) == [.activate(4), .end])
    }

    @Test func showAndRepeatOnTheSameTick() {
        let slow = SwitcherState.Timing(showDelay: 0.5, repeatDelay: 0.5, repeatInterval: 0.1)
        var state = SwitcherState(timing: slow)
        _ = state.handle(.open(items: [1, 2, 3], frontmost: 1, backward: false), at: 0)
        #expect(state.handle(.tick(commandDown: true), at: 0.5) == [.show(items: [1, 2, 3], selection: 1), .select(2)])
    }

    @Test func hoverSelectsOnlyWhileShownAndInRange() {
        var pending = opened([1, 2, 3], frontmost: 1)
        #expect(pending.handle(.hover(2), at: 0.05) == [])
        #expect(pending.selection == 1)

        var state = shown([1, 2, 3])
        #expect(state.handle(.hover(1), at: 0.3) == [])
        #expect(state.handle(.hover(3), at: 0.3) == [])
        #expect(state.handle(.hover(-1), at: 0.3) == [])
        #expect(state.handle(.hover(2), at: 0.3) == [.select(2)])
    }

    @Test func clickActivatesTheClickedItem() {
        var state = shown([1, 2, 3])
        #expect(state.handle(.click(5), at: 0.3) == [])
        #expect(state.isActive)
        #expect(state.handle(.click(0), at: 0.3) == [.activate(1), .end])
    }

    @Test func clickWhilePendingIsIgnored() {
        var state = opened([1, 2, 3], frontmost: 1)
        #expect(state.handle(.click(2), at: 0.05) == [])
    }

    @Test func hoverAfterAReloadUsesTheNewItems() {
        var state = shown([1, 2, 3])
        _ = state.handle(.appTerminated(3), at: 0.3)
        #expect(state.handle(.hover(2), at: 0.31) == [])
        #expect(state.handle(.hover(0), at: 0.32) == [.select(0)])
    }
}

@Suite struct SwitcherEndingTests {
    @Test func escapeEndsWithoutActivating() {
        var state = shown([1, 2, 3])
        #expect(state.handle(.cancel, at: 0.3) == [.end])
        #expect(!state.isActive)
        #expect(state.handle(.tick(commandDown: false), at: 0.4) == [])
    }

    @Test func cancelWhilePendingEnds() {
        var state = opened([1, 2], frontmost: 1)
        #expect(state.handle(.cancel, at: 0.05) == [.end])
    }

    @Test func releaseOnTheShowTickActivatesWithoutShowing() {
        var state = opened([1, 2, 3], frontmost: 1)
        #expect(state.handle(.tick(commandDown: false), at: 5) == [.activate(2), .end])
    }

    @Test func quitAndHideWorkBeforeThePanelShows() {
        var state = opened([1, 2, 3], frontmost: 1)
        #expect(state.handle(.quitSelected, at: 0.02) == [.quit(2)])
        #expect(state.handle(.hideSelected, at: 0.03) == [.hide(2)])
    }

    @Test func quitAndHideActOnTheSelectionAndKeepTheSession() {
        var state = shown([1, 2, 3])
        #expect(state.handle(.quitSelected, at: 0.3) == [.quit(2)])
        #expect(state.handle(.hideSelected, at: 0.3) == [.hide(2)])
        #expect(state.items == [1, 2, 3])
        #expect(state.phase == .shown)
    }

    enum Exit: CaseIterable {
        case cancel, release, click, lastAppQuits
    }

    @Test(arguments: Exit.allCases, [false, true])
    func everyWayOutEndsExactlyOnceAndLast(exit: Exit, whileShown: Bool) {
        var state = whileShown ? shown([1, 2]) : opened([1, 2], frontmost: 1)
        guard whileShown || exit != .click else { return }
        let effects: [SwitcherState.Effect] = switch exit {
        case .cancel: state.handle(.cancel, at: 0.3)
        case .release: state.handle(.tick(commandDown: false), at: 0.3)
        case .click: state.handle(.click(0), at: 0.3)
        case .lastAppQuits: state.handle(.appTerminated(1), at: 0.3) + state.handle(.appTerminated(2), at: 0.3)
        }
        #expect(effects.filter { $0 == .end }.count == 1)
        #expect(effects.last == .end)
        #expect(!state.isActive && state.items.isEmpty && state.selectedPID == nil)
        for event in [SwitcherState.Event.cancel, .tick(commandDown: false), .click(0), .appTerminated(2)] {
            #expect(state.handle(event, at: 32) == [])
        }
    }
}

@Suite struct SwitcherCloseTests {
    private let windows: [SwitcherItemID] = [.window(1, 11), .window(2, 21), .window(1, 12), .window(3, 31)]

    @Test func wClosesTheSelectedWindowAndKeepsTheSession() {
        var state = shown(windows)
        #expect(state.handle(.closeSelected, at: 0.3) == [.close(.window(2, 21))])
        // Listed until the window server shows it gone.
        #expect(state.items == windows)
        #expect(state.phase == .shown)
    }

    @Test func wDoesNothingForAnAppItem() {
        var state = shown([1, 2, 3])
        #expect(state.handle(.closeSelected, at: 0.3) == [])
        var mixed = shown([.window(1, 11), .app(2)])
        #expect(mixed.handle(.closeSelected, at: 0.3) == [])
    }

    @Test func aClosedWindowLeavesAndTheNextTakesItsPlace() {
        var state = shown(windows)
        #expect(state.handle(.windowClosed(21), at: 0.4)
            == [.reload(items: [.window(1, 11), .window(1, 12), .window(3, 31)], selection: 1)])
        // One before the selection: the same item stays selected.
        #expect(state.handle(.windowClosed(11), at: 0.5) == [.reload(items: [.window(1, 12), .window(3, 31)], selection: 0)])
        #expect(state.selectedItem == .window(1, 12))
        // The last one selected and closed: wraps to the first.
        _ = state.handle(.move(by: 1), at: 0.6)
        #expect(state.handle(.windowClosed(31), at: 0.7) == [.reload(items: [.window(1, 12)], selection: 0)])
    }

    @Test func closingTheLastWindowEndsTheSession() {
        var state = shown([.window(1, 11)])
        #expect(state.handle(.windowClosed(11), at: 0.4) == [.end])
        #expect(!state.isActive)
    }

    @Test func anUnlistedWindowChangesNothing() {
        var state = shown(windows)
        #expect(state.handle(.windowClosed(99), at: 0.4) == [])
        #expect(state.items == windows)
    }
}

/// No idle timeout, as natively: a session lasts while ⌘ reads as held, however long.
@Suite struct SwitcherLongHoldTests {
    @Test func aSessionHeldForAnHourWithNoInputStaysOpen() {
        var state = shown([1, 2, 3])
        for tick in stride(from: 0.3, through: 3600, by: 0.5) {
            #expect(state.handle(.tick(commandDown: true), at: tick) == [])
        }
        #expect(state.phase == .shown)
        #expect(state.handle(.tick(commandDown: false), at: 3600.1) == [.activate(2), .end])
    }

    @Test func aPendingSessionHeldLongShowsAndStaysOpen() {
        var state = opened([1, 2], frontmost: 1)
        _ = state.handle(.tabUp, at: 0.05)
        #expect(state.handle(.tick(commandDown: true), at: 0.12) == [.show(items: [1, 2], selection: 1)])
        #expect(state.handle(.tick(commandDown: true), at: 600) == [])
        #expect(state.isActive)
    }

    @Test func aMissedReleaseEndsByEscOrAClick() {
        var held = shown([1, 2, 3])
        #expect(held.handle(.tick(commandDown: true), at: 900) == [])
        #expect(held.handle(.cancel, at: 900.1) == [.end])
        var clicked = shown([1, 2, 3])
        #expect(clicked.handle(.click(2), at: 900) == [.activate(3), .end])
    }
}

@Suite struct SwitcherTerminationTests {
    @Test(arguments: [
        // items, selection, terminated, expected items, expected selection
        ([1, 2, 3, 4], 2, 3 as pid_t, [1, 2, 4], 2),
        ([1, 2, 3, 4], 2, 1 as pid_t, [2, 3, 4], 1),
        ([1, 2, 3, 4], 2, 4 as pid_t, [1, 2, 3], 2),
        ([1, 2, 3, 4], 3, 4 as pid_t, [1, 2, 3], 0),
    ] as [([SwitcherItemID], Int, pid_t, [SwitcherItemID], Int)])
    func selectionFollowsTheRemainingItems(
        items: [SwitcherItemID], selection: Int, terminated: pid_t, expectedItems: [SwitcherItemID], expectedSelection: Int
    ) {
        var state = shown(items)
        _ = state.handle(.hover(selection), at: 0.3)
        #expect(state.handle(.appTerminated(terminated), at: 0.4)
            == [.reload(items: expectedItems, selection: expectedSelection)])
        #expect(state.selectedItem == expectedItems[expectedSelection])
    }

    @Test func anUnknownAppTerminatingChangesNothing() {
        var state = shown([1, 2, 3])
        #expect(state.handle(.appTerminated(42), at: 0.3) == [])
        #expect(state.items == [1, 2, 3])
    }

    @Test func theLastAppTerminatingEndsTheSession() {
        var state = shown([1, 2])
        _ = state.handle(.appTerminated(1), at: 0.3)
        #expect(state.handle(.appTerminated(2), at: 0.4) == [.end])
        #expect(!state.isActive)
    }

    @Test func theLastAppTerminatingWhilePendingEnds() {
        var state = opened([1, 2], frontmost: 1)
        #expect(state.handle(.appTerminated(1), at: 0.02) == [])
        #expect(state.handle(.appTerminated(2), at: 0.03) == [.end])
    }

    @Test func terminationWhilePendingShowsTheRest() {
        var state = opened([1, 2, 3, 4], frontmost: 1)
        _ = state.handle(.tabUp, at: 0.01)
        _ = state.handle(.tabDown(backward: false), at: 0.02)
        #expect(state.handle(.appTerminated(2), at: 0.05) == [])
        #expect(state.handle(.tick(commandDown: true), at: 0.13) == [.show(items: [1, 3, 4], selection: 1)])
    }

    @Test func terminationWhilePendingKeepsTheSelectedApp() {
        var state = opened([1, 2, 3], frontmost: 1)
        #expect(state.handle(.appTerminated(1), at: 0.05) == [])
        #expect(state.handle(.tick(commandDown: false), at: 0.06) == [.activate(2), .end])
    }

    @Test func quitThenTerminateSelectsTheNextApp() {
        var state = shown([1, 2, 3])
        #expect(state.handle(.quitSelected, at: 0.3) == [.quit(2)])
        #expect(state.handle(.appTerminated(2), at: 0.5) == [.reload(items: [1, 3], selection: 1)])
        #expect(state.handle(.tick(commandDown: false), at: 0.6) == [.activate(3), .end])
    }
}

/// Holding ⇥ steps at the keyboard's repeat rate, as the native switcher does.
@Suite struct RepeatPaceTests {
    @Test(arguments: [(0.5, 1.0 / 12), (0.25, 0.03), (0.6, 0.12)])
    func heldTabStepsAtTheKeyRepeatRateDespiteTheTickInterval(delay: Double, interval: Double) {
        var state = SwitcherState(timing: .init(repeatDelay: delay, repeatInterval: interval))
        _ = state.handle(.open(items: (1...400).map { SwitcherItemID.app(pid_t($0)) }, frontmost: 1, backward: false), at: 0)
        var steps = 0
        var now = 0.0
        while now < 3.0 {
            now += 0.01
            steps += state.handle(.tick(commandDown: true), at: now).filter { if case .select = $0 { true } else { false } }.count
        }
        // The first repeat at `delay`, then one per `interval`, as the keyboard sends them.
        let expected = Int(((3.0 - delay) / interval).rounded(.down)) + 1
        #expect(abs(steps - expected) <= 1, "\(steps) steps, expected \(expected)")
    }

    @Test func aStallStepsOnceNotInABurst() {
        var state = SwitcherState(timing: .init(repeatDelay: 0.5, repeatInterval: 0.1))
        _ = state.handle(.open(items: (1...400).map { SwitcherItemID.app(pid_t($0)) }, frontmost: 1, backward: false), at: 0)
        _ = state.handle(.tick(commandDown: true), at: 0.12)
        // Nothing ticks for a second (the main thread was busy), then ticks resume.
        let late = state.handle(.tick(commandDown: true), at: 1.5).filter { if case .select = $0 { true } else { false } }
        let next = state.handle(.tick(commandDown: true), at: 1.51).filter { if case .select = $0 { true } else { false } }
        #expect(late.count == 1 && next.isEmpty)
    }
}

@Suite struct SwitcherEffectTests {
    @Test func onlyActionsOnAppsAreHeldBackWhenLocked() {
        let acting: [SwitcherState.Effect] = [.activate(1), .quit(1), .hide(1), .close(.window(1, 11))]
        let other: [SwitcherState.Effect] = [.begin, .show(items: [1], selection: 0), .select(0),
                                             .reload(items: [1], selection: 0), .end]
        #expect(acting.filter { !$0.actsOnApp }.isEmpty)
        #expect(other.filter(\.actsOnApp).isEmpty)
    }
}

/// The controller opens the session at the key press's time, before reading
/// window spaces and Accessibility; the first tick comes after those reads.
@Suite struct HoldBackFromKeyPressTests {
    @Test func thePanelShowsAtTheHoldBackAfterThePressEvenWhenTheFirstTickIsLate() {
        var state = SwitcherState(timing: .test)
        _ = state.handle(.open(items: [1, 2, 3], frontmost: 1, backward: false), at: 10)
        // Reads took 0.13 s: the first tick is already past the hold-back.
        #expect(state.handle(.tick(commandDown: true), at: 10.13) == [.show(items: [1, 2, 3], selection: 1)])
    }

    @Test func thePanelDoesNotShowBeforeTheHoldBack() {
        var state = SwitcherState(timing: .test)
        _ = state.handle(.open(items: [1, 2, 3], frontmost: 1, backward: false), at: 10)
        #expect(state.handle(.tick(commandDown: true), at: 10.11).isEmpty)
        #expect(state.handle(.tick(commandDown: true), at: 10.12) == [.show(items: [1, 2, 3], selection: 1)])
    }

    @Test func aReleaseDuringTheReadsStillSwitches() {
        var state = SwitcherState(timing: .test)
        _ = state.handle(.open(items: [1, 2, 3], frontmost: 1, backward: false), at: 10)
        #expect(state.handle(.tick(commandDown: false), at: 10.09) == [.activate(2), .end])
        var late = SwitcherState(timing: .test)
        _ = late.handle(.open(items: [1, 2, 3], frontmost: 1, backward: false), at: 10)
        // Released while the reads ran past the hold-back: switches without showing.
        #expect(late.handle(.tick(commandDown: false), at: 10.2) == [.activate(2), .end])
    }
}

/// 1.1.3: the session read again while it's open (`TransientWatch`), its items replaced in place.
@Suite struct SwitcherRefreshTests {
    // Safari's full-screen transition: its temporary window 2609, selected, is replaced by its real window 2603.
    @Test func aTemporaryWindowReplacedByTheRealOneKeepsItSelected() {
        var state = shown([.window(9, 1), .window(5, 2609), .window(7, 3)])
        _ = state.handle(.move(by: 0), at: 0.3)
        #expect(state.selectedItem == .window(5, 2609))
        let refreshed: [SwitcherItemID] = [.window(9, 1), .window(7, 3), .window(5, 2603)]
        #expect(state.handle(.refresh(items: refreshed), at: 0.9) == [.reload(items: refreshed, selection: 2)])
        #expect(state.selectedItem == .window(5, 2603))
        #expect(state.phase == .shown)
    }

    @Test func theSameItemStaysSelectedWhereverItMoves() {
        var state = shown([.window(9, 1), .window(5, 2609), .window(7, 3)])
        _ = state.handle(.move(by: 1), at: 0.3)
        #expect(state.selectedItem == .window(7, 3))
        #expect(state.handle(.refresh(items: [.window(7, 3), .window(5, 2603), .window(9, 1)]), at: 0.9)
            == [.reload(items: [.window(7, 3), .window(5, 2603), .window(9, 1)], selection: 0)])
    }

    @Test func anItemWhoseAppIsGoneKeepsTheSamePlace() {
        var state = shown([.window(9, 1), .window(5, 2609), .window(7, 3)])
        #expect(state.handle(.refresh(items: [.window(9, 1), .window(7, 3)]), at: 0.9)
            == [.reload(items: [.window(9, 1), .window(7, 3)], selection: 1)])
        #expect(SwitcherState.selection(after: [.app(1), .app(2), .app(3)], selected: 2, in: [.app(4)]) == 0)
    }

    @Test func aReadThatFindsNothingKeepsTheSession() {
        var state = shown([.window(9, 1), .window(5, 2609)])
        #expect(state.handle(.refresh(items: []), at: 0.9) == [])
        #expect(state.items == [.window(9, 1), .window(5, 2609)])
        #expect(state.isActive)
    }

    // Before the panel shows (the hold-back), the items change quietly; the show uses them.
    @Test func beforeThePanelShowsTheItemsChangeQuietly() {
        var state = opened([.window(9, 1), .window(5, 2609)], frontmost: .window(9, 1))
        #expect(state.handle(.refresh(items: [.window(9, 1), .window(5, 2603)]), at: 0.05) == [])
        #expect(state.selectedItem == .window(5, 2603))
    }

    // A commit after the refresh goes to the real window.
    @Test func aCommitAfterTheRefreshActivatesTheRealWindow() {
        var state = shown([.window(9, 1), .window(5, 2609)])
        _ = state.handle(.refresh(items: [.window(9, 1), .window(5, 2603)]), at: 0.9)
        #expect(state.handle(.tick(commandDown: false), at: 1.0).first == .activate(.window(5, 2603)))
    }
}
