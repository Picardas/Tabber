import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import Tabber

/// The controller's Q and W (`SwitcherController.quit`, `close`) on a fake host: the session's effects
/// go to `SessionActions`, as the controller sends them, and each press is answered (or not) by hand.
@MainActor private final class ActionsRig {
    let rig = RunnerRig()
    var actions = SessionActions()
    /// Presses sent to the background, in order.
    var presses: [String] = []
    var beeps: [SessionActions.Refusal] = []
    var trusted = true
    /// Bundle IDs by pid, for Q (none by default).
    var bundleIDs: [pid_t: String] = [:]

    /// A shown session on `items`, Q, H and W reaching it.
    init(_ items: [SwitcherItemID]) {
        _ = rig.open(items, frontmost: items.first)
        rig.runner.send(.tabUp)
        rig.tick(after: 0.2)
        #expect(rig.runner.state.phase == .shown)
    }

    /// Sends `event` and carries out its Q or W as the controller does; `listed` says whether W's window
    /// is one of the session's.
    func send(_ event: SwitcherState.Event, listed: Bool = true) {
        let before = rig.host.applied.count
        rig.runner.send(event)
        for effect in rig.host.applied[before...] {
            switch effect {
            case let .quit(pid):
                switch actions.quit(pid, hasQuit: false, isSwitchable: true, bundleID: bundleIDs[pid]) {
                case .press: presses.append("Q \(pid)")
                case let .refuse(reason): beeps.append(reason)
                case .alreadyPressing, .gone: break
                }
            case let .close(item):
                switch actions.close(item, listed: listed, trusted: trusted) {
                case .press: presses.append("W \(item.windowID ?? 0)")
                case let .refuse(reason): beeps.append(reason)
                case .alreadyPressing, .gone: break
                }
            default: break
            }
        }
    }
}

@Suite struct SessionActionsQuitTests {
    /// A stopped app never answers Q's press, which runs in the background with its own timeouts: the
    /// session goes on (selection, ticks, the commit), Q held or pressed again sends nothing more, and the
    /// press coming back late, after the session, beeps nothing and lets a later Q through.
    @Test @MainActor func qOnAStoppedAppDoesntHoldTabberUp() {
        let rig = ActionsRig([.app(1), .app(2), .app(3)])
        rig.send(.quitSelected)
        #expect(rig.presses == ["Q 2"])
        // Not answered: the session is still up, and the next Q on it presses nothing.
        for _ in 0..<5 { rig.send(.quitSelected) }
        #expect(rig.presses == ["Q 2"])
        #expect(rig.actions.quitsInFlight == [2])
        #expect(rig.rig.runner.isActive && rig.rig.runner.state.items == [.app(1), .app(2), .app(3)])
        // Stepping on and switching still work.
        rig.send(.tabDown(backward: false))
        #expect(rig.rig.runner.state.selection == 2)
        // Before the show, a release commits on its second read (N5).
        rig.rig.tick(after: 0.05, commandDown: false)
        rig.rig.tick(after: 0.01, commandDown: false)
        #expect(rig.rig.activations == [.app(3)])
        rig.rig.expectIdle()
        // The press comes back after the session, dropped as stale: no beep, and Q works again.
        #expect(rig.actions.quitFinished(2, .stale) == nil)
        #expect(rig.actions.quitsInFlight.isEmpty)
        #expect(rig.actions.quit(2, hasQuit: false, isSwitchable: true, bundleID: nil) == .press)
        #expect(rig.beeps.isEmpty)
    }

    @Test func qIsRefusedForAnAppThatIsntSwitchable() {
        var actions = SessionActions()
        #expect(actions.quit(5, hasQuit: false, isSwitchable: false, bundleID: nil) == .refuse(.quitNotRegular))
        // Not regular still wins over Finder.
        #expect(actions.quit(6, hasQuit: false, isSwitchable: false, bundleID: "com.apple.finder") == .refuse(.quitNotRegular))
        #expect(actions.quitsInFlight.isEmpty)
    }

    /// As macOS: Finder isn't asked to quit, and nothing is under way for it, so each Q beeps again.
    @Test func qIsRefusedForFinderBeforeAnythingIsSent() {
        var actions = SessionActions()
        for _ in 0..<2 {
            #expect(actions.quit(4, hasQuit: false, isSwitchable: true, bundleID: "com.apple.finder") == .refuse(.quitNotAllowed))
        }
        #expect(actions.quitsInFlight.isEmpty)
        #expect(actions.quit(5, hasQuit: false, isSwitchable: true, bundleID: "com.apple.Safari") == .press)
    }

    @Test(arguments: ["com.apple.finder", "com.apple.Finder", "COM.APPLE.FINDER"])
    func finderIsRefusedWhateverTheCaseOfItsBundleID(bundleID: String) {
        #expect(!SessionActions.mayQuit(bundleID: bundleID))
    }

    /// Only Finder: its helper apps, a look-alike and an app with no bundle ID may be asked to quit.
    @Test(arguments: ["com.apple.Safari", "com.apple.Preview", "com.apple.finder.Open-AirDrop",
                      "com.apple.findmy", nil] as [String?])
    func everyOtherAppMayBeAskedToQuit(bundleID: String?) {
        #expect(SessionActions.mayQuit(bundleID: bundleID))
    }

    /// Q on Finder beeps and changes nothing: it stays listed and selected, the session goes on, H still
    /// hides it, and releasing ⌘ switches to it.
    @Test @MainActor func qOnFinderBeepsAndLeavesItListedAndSwitchable() {
        let rig = ActionsRig([.app(1), .app(2), .app(3)])
        rig.bundleIDs = [1: "com.apple.Safari", 2: "com.apple.finder", 3: "com.apple.mail"]
        rig.send(.quitSelected)
        rig.send(.quitSelected)
        #expect(rig.presses.isEmpty)
        #expect(rig.beeps == [.quitNotAllowed, .quitNotAllowed])
        #expect(rig.rig.runner.isActive && rig.rig.runner.state.items == [.app(1), .app(2), .app(3)])
        #expect(rig.rig.runner.state.selectedItem == .app(2))
        rig.send(.hideSelected)
        #expect(rig.rig.host.applied.last == .hide(2))
        #expect(rig.beeps.count == 2)
        rig.rig.tick(after: 0.05, commandDown: false)
        rig.rig.tick(after: 0.01, commandDown: false)
        #expect(rig.rig.activations == [.app(2)])
    }

    /// In Windows mode W still closes a Finder window; Q on it still doesn't quit Finder.
    @Test @MainActor func wStillClosesAFinderWindowWhileQIsRefused() {
        let items: [SwitcherItemID] = [.window(1, 11), .window(2, 21), .window(2, 22)]
        let rig = ActionsRig(items)
        rig.bundleIDs = [1: "com.apple.Safari", 2: "com.apple.finder"]
        rig.send(.closeSelected)
        rig.send(.quitSelected)
        #expect(rig.presses == ["W 21"])
        #expect(rig.beeps == [.quitNotAllowed])
        #expect(rig.rig.runner.state.items == items)
    }

    /// An app that has just quit, before its item leaves, gets no beep: nothing to send, as when QuitRequest
    /// finds it gone.
    @Test func qOnAnAppThatHasJustQuitIsSilent() {
        var actions = SessionActions()
        #expect(actions.quit(3, hasQuit: true, isSwitchable: false, bundleID: nil) == .gone)
        #expect(actions.quit(3, hasQuit: true, isSwitchable: false, bundleID: "com.apple.finder") == .gone)
        #expect(actions.quitsInFlight.isEmpty)
    }

    /// What a quit's answer means: sent or stale beeps nothing; failure beeps once with its reason.
    @Test func qsAnswerBeepsOnlyWhenNothingWasSent() {
        var actions = SessionActions()
        let cases: [(SessionActions.Outcome, SessionActions.Refusal?)] = [
            (.pressed, nil), (.stale, nil), (.failed, .quitFailed),
        ]
        for (outcome, refusal) in cases {
            #expect(actions.quit(7, hasQuit: false, isSwitchable: true, bundleID: nil) == .press)
            #expect(actions.quitFinished(7, outcome) == refusal, "\(outcome)")
        }
    }
}

@Suite struct SessionActionsCloseTests {
    /// W presses the close button; the item stays listed until the window server drops the window (a
    /// window asking about saving stays), then leaves, and the selection takes the next item.
    @Test @MainActor func wRemovesTheItemOnceTheWindowServerDropsIt() {
        let items: [SwitcherItemID] = [.window(1, 11), .window(2, 21), .window(2, 22)]
        let rig = ActionsRig(items)
        rig.send(.closeSelected)
        #expect(rig.presses == ["W 21"])
        rig.send(.closeSelected)
        #expect(rig.presses == ["W 21"])
        // The press went: watch for the window's going.
        let (refusal, watch) = rig.actions.closeFinished(21, .pressed, stale: false)
        #expect(refusal == nil && watch)
        // Still in the window server's list (asking to save, say): it stays, and is looked at again.
        for _ in 0..<3 {
            #expect(SessionActions.watch(windowExists: true, sameSession: true) == .checkAgain)
            #expect(rig.rig.runner.state.items == items)
        }
        // Gone: its item leaves, the next takes its place.
        #expect(SessionActions.watch(windowExists: false, sameSession: true) == .closed)
        rig.send(.windowClosed(21))
        #expect(rig.rig.runner.state.items == [.window(1, 11), .window(2, 22)])
        #expect(rig.rig.runner.state.selectedItem == .window(2, 22))
        #expect(rig.rig.host.applied.last == .reload(items: [.window(1, 11), .window(2, 22)], selection: 1))
        // A later session never hears about it.
        #expect(SessionActions.watch(windowExists: false, sameSession: false) == .stop)
        #expect(SessionActions.watch(windowExists: true, sameSession: false) == .stop)
        #expect(SessionActions.closeCheckInterval == .milliseconds(100))
    }

    @Test func wIsRefusedWithoutAccessibilityOrForAWindowNotListed() {
        var actions = SessionActions()
        #expect(actions.close(.window(1, 11), listed: true, trusted: false) == .refuse(.closeNoAccess))
        #expect(actions.close(.window(1, 11), listed: false, trusted: true) == .refuse(.closeNoWindow))
        #expect(actions.close(.app(1), listed: true, trusted: true) == .refuse(.closeNoWindow))
        #expect(actions.closesInFlight.isEmpty)
    }

    /// What W's answer means: only a press is watched; stale returns nothing without watching; the rest beep with their reason.
    @Test func wsAnswerWatchesOnlyAPressedWindow() {
        var actions = SessionActions()
        let cases: [(SessionActions.Outcome, Bool, SessionActions.Refusal?, Bool)] = [
            (.pressed, false, nil, true), (.stale, false, nil, false), (.stale, true, nil, false),
            (.notFound, false, .closeNotFound, false), (.noButton, false, .closeNoButton, false),
            (.failed, false, .closeFailed, false), (.failed, true, .closeStale, false),
        ]
        for (outcome, stale, refusal, watch) in cases {
            #expect(actions.close(.window(1, 11), listed: true, trusted: true) == .press)
            let answer = actions.closeFinished(11, outcome, stale: stale)
            #expect(answer.refusal == refusal && answer.watch == watch, "\(outcome)")
        }
    }

    @Test func axPressNoReplyMapsToPressedAndWatchesWithoutBeeping() {
        var actions = SessionActions()
        for error in [AXError.success, .cannotComplete] {
            #expect(actions.close(.window(1, 11), listed: true, trusted: true) == .press)
            let outcome = AXPressOutcome.outcome(error).sessionOutcome
            #expect(outcome == .pressed)
            let answer = actions.closeFinished(11, outcome, stale: false)
            #expect(answer.refusal == nil && answer.watch)
        }
        #expect(actions.close(.window(1, 11), listed: true, trusted: true) == .press)
        let failed = AXPressOutcome.outcome(.failure).sessionOutcome
        #expect(failed == .failed)
        let answer = actions.closeFinished(11, failed, stale: false)
        #expect(answer.refusal == .closeFailed && !answer.watch)
    }
}

@Suite struct SessionLaunchTests {
    /// As natively: an app opening while the switcher is up isn't added to it, and
    /// isn't input (the idle timeout still runs); at the next ⌘⇥ it's listed, at the end.
    @Test @MainActor func anAppOpeningMidSessionJoinsTheNextCommandTabAtTheEnd() {
        let rig = RunnerRig()
        _ = rig.open([.app(1), .app(2)], frontmost: .app(1))
        rig.runner.send(.tabUp)
        rig.tick(after: 0.2)
        let applied = rig.host.applied.count
        rig.runner.send(.appLaunched(9))
        #expect(rig.runner.state.items == [.app(1), .app(2)])
        #expect(rig.host.applied.count == applied)

        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let frame = CGRect(x: 100, y: 100, width: 800, height: 600)
        let apps = [AppInfo(pid: 1, launchDate: now - 600), AppInfo(pid: 2, launchDate: now - 300),
                    AppInfo(pid: 9, launchDate: now - 1)]
        let windows = [WindowInfo(ownerPID: 1, bounds: frame, number: 11), WindowInfo(ownerPID: 9, bounds: frame, number: 91),
                       WindowInfo(ownerPID: 2, bounds: frame, number: 21)]
        let next = SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: apps[0], mru: MRUList(seed: [1, 2]),
                                         screens: [frame], policy: VisibilityPolicy(), spaces: nil, ownPID: 99, now: now)
        #expect(next.items == [1, 2, 9])
    }
}
