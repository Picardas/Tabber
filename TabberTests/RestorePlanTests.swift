import CoreGraphics
import Testing
@testable import Tabber

private func classified(_ number: CGWindowID, _ state: WindowState) -> ClassifiedWindow {
    ClassifiedWindow(window: WindowInfo(ownerPID: 1, bounds: CGRect(x: 0, y: 0, width: 400, height: 300),
                                        isOnscreen: state == .visible, number: number),
                     state: state)
}

private func plan(_ windows: [ClassifiedWindow], hidden: Bool = false, mode: RestoreMode = .always,
                  option: Bool = false, ax: Bool = true, target: CGWindowID? = nil) -> RestoreAction {
    RestorePlan.action(windows: windows, isHidden: hidden, mode: mode, optionDown: option, canUnminimize: ax,
                       target: target)
}

@Suite struct RestorePlanTests {
    @Test func aShowingWindowMeansJustActivate() {
        #expect(plan([classified(4, .visible), classified(5, .minimized)]) == .activateOnly)
        // Activating moves to the other desktop's window.
        #expect(plan([classified(4, .otherDesktop), classified(5, .minimized)]) == .activateOnly)
        #expect(plan([]) == .activateOnly)
    }

    @Test func severalMinimizedWindowsAreLeftToTheApp() {
        #expect(plan([classified(5, .minimized), classified(6, .minimized)]) == .reopen)
    }

    @Test func withoutTheSpacesAnOffscreenAppIsOnlyActivated() {
        // It may be on another desktop, where reopening could open a stray window.
        #expect(plan([classified(5, .offscreenUnknown)]) == .activateOnly)
        #expect(plan([classified(5, .offscreenUnknown)], mode: .withOption) == .activateOnly)
        #expect(plan([classified(5, .offscreenUnknown), classified(6, .minimized)]) == .unminimize(6))
        #expect(plan([classified(5, .offscreenUnknown), classified(6, .minimized)], ax: false) == .reopen)
    }

    @Test func aMinimizedWindowWithoutANumberCantBePicked() {
        #expect(plan([classified(0, .minimized)]) == .reopen)
    }

    @Test func aChosenWindowIsRestoredItself() {
        let windows = [classified(4, .visible), classified(5, .minimized), classified(6, .otherDesktop)]
        #expect(plan(windows, target: 5) == .unminimize(5))
        #expect(plan(windows, ax: false, target: 5) == .reopen)
        #expect(plan(windows, target: 4) == .activateOnly)
        #expect(plan(windows, target: 6) == .activateOnly)
        #expect(plan([classified(7, .offscreenUnknown)], target: 7) == .activateOnly)
        // An unknown target falls back to the app's rule.
        #expect(plan([classified(5, .minimized)], target: 99) == .unminimize(5))
    }

    @Test func aChosenMinimizedWindowComesBackWithoutOption() {
        let windows = [classified(4, .visible), classified(5, .minimized)]
        #expect(plan(windows, mode: .withOption, target: 5) == .unminimize(5))
        #expect(plan(windows, mode: .withOption, ax: false, target: 5) == .reopen)
        // A chosen visible window just comes forward, and an app chosen without ⌥ still isn't restored.
        #expect(plan(windows, mode: .withOption, target: 4) == .activateOnly)
        #expect(plan([classified(5, .minimized)], mode: .withOption, target: 99) == .activateOnly)
    }

    @Test func withOptionSingleAndMultipleMinimizedFollowOptionKey() {
        let single = [classified(5, .minimized)]
        #expect(plan(single, mode: .withOption, option: false) == .activateOnly)
        #expect(plan(single, mode: .withOption, option: true) == .unminimize(5))
        #expect(plan(single, mode: .withOption, option: true, ax: false) == .reopen)
        #expect(plan([classified(0, .minimized)], mode: .withOption, option: true) == .reopen)

        let multiple = [classified(5, .minimized), classified(6, .minimized)]
        #expect(plan(multiple, mode: .withOption, option: false) == .activateOnly)
        #expect(plan(multiple, mode: .withOption, option: true) == .reopen)
    }

    @Test func hiddenAppAlwaysUnhidesRegardlessOfModeOptionOrTarget() {
        for mode in [RestoreMode.always, .withOption] {
            for option in [false, true] {
                #expect(plan([], hidden: true, mode: mode, option: option) == .unhide)
                #expect(plan([classified(5, .minimized)], hidden: true, mode: mode, option: option) == .unhide)
                #expect(plan([classified(4, .visible)], hidden: true, mode: mode, option: option, target: 4) == .unhide)
            }
        }
    }

    @Test func fullScreenWindowJustActivatesRegardlessOfModeOptionOrTarget() {
        let fullScreenOnly = [classified(4, .fullScreen)]
        let fullScreenAndMinimized = [classified(4, .fullScreen), classified(5, .minimized)]
        for mode in [RestoreMode.always, .withOption] {
            for option in [false, true] {
                #expect(plan(fullScreenOnly, mode: mode, option: option) == .activateOnly)
                #expect(plan(fullScreenAndMinimized, mode: mode, option: option) == .activateOnly)
            }
        }
        #expect(plan(fullScreenOnly, mode: .withOption, target: 4) == .activateOnly)
        #expect(plan(fullScreenAndMinimized, mode: .withOption, target: 5) == .unminimize(5))
    }

    @Test func theStoredModeReadsBack() {
        #expect(RestoreMode(preference: "always") == .always)
        #expect(RestoreMode(preference: "withOption") == .withOption)
        #expect(RestoreMode(preference: nil) == .withOption)
        #expect(RestoreMode(preference: "sometimes") == .withOption)
    }
}
