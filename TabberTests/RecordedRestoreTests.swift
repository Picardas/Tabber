import CoreGraphics
import Foundation
import Testing
@testable import Tabber

/// What switching to an app restores (`RestorePlan`), from the windows and states a recorded
/// ⌘⇥ gives it: the toggles scene's Windower A (visible), B (its only window minimized) and C
/// (hidden). Tests the plan only, without performing the Accessibility restore actions.
@Suite(.needsRecordedSessions) struct RecordedRestoreTests {
    /// The plan for the app with `bundleID` in the toggles scene, as `SwitcherController.restoreAction`
    /// makes it; `grant` is the Accessibility grant (Tabber may unminimize), `target` a window chosen
    /// in Windows mode.
    private static func plan(_ bundleID: String, scene: String = "toggles-apps", mode: RestoreMode,
                             option: Bool = false, grant: Bool = true, target: CGWindowID? = nil) throws -> RestoreAction {
        let session = try RecordedSession.scene(scene)
        let pid = try #require(session.pid(bundleID))
        let app = try #require(session.inputs.apps.first { $0.pid == pid })
        return RestorePlan.action(windows: session.take().windows.filter { $0.window.ownerPID == pid },
                                  isHidden: app.isHidden, mode: mode, optionDown: option, canUnminimize: grant,
                                  target: target)
    }

    private static var minimized: CGWindowID {
        get throws {
            try #require(RecordedSession.scene("toggles-apps").windows(of: Scenes.windower("B")).first).number
        }
    }

    /// Always, or Only with ⌥ with ⌥ held: the lone minimized window is unminimized. Only with ⌥
    /// released without it: the app just comes forward, its window left in the Dock.
    @Test(arguments: [RestoreMode.always, .withOption], [false, true])
    func theLoneMinimizedWindowIsUnminimizedWhenTheModeSaysSo(mode: RestoreMode, option: Bool) throws {
        let expected: RestoreAction = mode == .always || option ? .unminimize(try Self.minimized) : .activateOnly
        #expect(try Self.plan(Scenes.windower("B"), mode: mode, option: option) == expected)
    }

    /// Without the grant Tabber can't unminimize: it reopens the app, which decides.
    @Test func withoutTheGrantTheLoneMinimizedWindowsAppIsReopened() throws {
        #expect(try Self.plan(Scenes.windower("B"), mode: .always, grant: false) == .reopen)
        #expect(try Self.plan(Scenes.windower("B"), mode: .withOption, option: true, grant: false) == .reopen)
    }

    /// A hidden app is shown whatever the mode, ⌥ and the grant, as natively.
    @Test(arguments: [RestoreMode.always, .withOption], [false, true])
    func aHiddenAppIsUnhiddenWhateverTheMode(mode: RestoreMode, option: Bool) throws {
        for grant in [false, true] {
            #expect(try Self.plan(Scenes.windower("C"), mode: mode, option: option, grant: grant) == .unhide)
        }
    }

    /// An app with a window on screen just comes forward.
    @Test func aVisibleAppJustComesForward() throws {
        #expect(try Self.plan(Scenes.windower("A"), mode: .always, option: true) == .activateOnly)
    }

    /// An app with a visible window just comes forward, its other window left minimized (the
    /// restore-apps scene: Windower E with one of each), whatever the mode and ⌥.
    @Test(arguments: [RestoreMode.always, .withOption], [false, true])
    func aVisibleWindowKeepsItsSiblingMinimized(mode: RestoreMode, option: Bool) throws {
        let session = try RecordedSession.scene("restore-apps")
        let pid = try #require(session.pid(Scenes.windower("E")))
        #expect(session.take().windows.filter { $0.window.ownerPID == pid }.map(\.state).sorted { "\($0)" > "\($1)" }
            == [.visible, .minimized])
        #expect(try Self.plan(Scenes.windower("E"), scene: "restore-apps", mode: mode, option: option) == .activateOnly)
    }

    /// Windows mode: a minimized window chosen by name comes back whatever the mode.
    @Test func aChosenMinimizedWindowIsUnminimizedInWindowsMode() throws {
        let window = try Self.minimized
        #expect(try Self.plan(Scenes.windower("B"), scene: "toggles-windows", mode: .withOption, target: window)
            == .unminimize(window))
    }
}
