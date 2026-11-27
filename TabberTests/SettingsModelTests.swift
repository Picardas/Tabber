import Foundation
import Testing
@testable import Tabber

private func makeState(
    shortcut: ShortcutStatus = .owned,
    isTrusted: Bool = true,
    accessibilityStale: Bool = false,
    accessRequested: Bool = true,
    openAtLogin: LoginItemStatus = .notRegistered,
    preferences: SettingsPreferences = SettingsPreferences(
        showMinimized: true,
        showHidden: true,
        allDesktops: true,
        showFullScreen: true,
        allWindows: false,
        restoreOnSwitch: .withOption
    ),
    capabilities: SettingsCapabilities = SettingsCapabilities(
        canSeparateMinimized: true,
        privateSpacesDisabled: false,
        isInApplicationsFolder: true
    ),
    received: Int = 0
) -> SettingsState {
    SettingsState(
        shortcut: shortcut,
        isTrusted: isTrusted,
        accessibilityStale: accessibilityStale,
        accessRequested: accessRequested,
        openAtLogin: openAtLogin,
        preferences: preferences,
        capabilities: capabilities,
        received: received
    )
}

@Suite struct SettingsModelTests {
    @Test func initialStateMatchesProvidedStateAndDisplayedShortcut() {
        let initial = makeState(shortcut: .takenElsewhere, received: 3)
        let model = SettingsModel(state: initial, send: { _ in })
        #expect(model.state == initial)
        #expect(model.displayedShortcut == .takenElsewhere)
    }

    @Test func setPreferenceUpdatesOptimisticallyAndSkipsNoOpsAndTypeMismatches() {
        var sent: [MessageToTabber] = []
        let model = SettingsModel(state: makeState(), send: { sent.append($0) })

        // Same value -> no-op, nothing sent.
        model.set(.bool(false), for: .allWindows)
        #expect(sent.isEmpty)

        // Mismatched value kind -> rejected, nothing sent.
        model.set(.bool(true), for: .restoreOnSwitch)
        #expect(sent.isEmpty)

        // Valid change updates state immediately and sends `.set`.
        model.set(.bool(true), for: .allWindows)
        #expect(model.state.preferences.allWindows == true)
        #expect(sent == [.set(.allWindows, .bool(true))])

        let customShortcut = BackwardShortcut.key(.init(keyCode: 10, shift: true, control: true))
        model.set(.backwardShortcut(customShortcut), for: .backwardShortcut)
        #expect(model.state.preferences.backwardShortcut == customShortcut)
        #expect(sent.last == .set(.backwardShortcut, .backwardShortcut(customShortcut)))
    }

    @Test func updateOverlaysOptimisticChangesWhileReceivedLagSent() {
        var sent: [MessageToTabber] = []
        let model = SettingsModel(state: makeState(received: 0), send: { sent.append($0) })

        model.set(.bool(true), for: .allWindows) // sent = 1
        model.set(.bool(true), for: .showMenuBarIcon) // sent = 2
        #expect(sent.count == 2)

        // Stale update (received == 1 < sent == 2) must preserve optimistic preferences,
        // openAtLogin, and shortcut, while updating non-overlaid fields like isTrusted/received.
        var stale = makeState(isTrusted: false, received: 1)
        stale.preferences.allWindows = false
        stale.preferences.showMenuBarIcon = false
        model.update(stale)

        #expect(model.state.received == 1)
        #expect(model.state.isTrusted == false)
        #expect(model.state.preferences.allWindows == true)
        #expect(model.state.preferences.showMenuBarIcon == true)

        // Settled update (received == 2 == sent) adopts Tabber's values.
        var settled = makeState(isTrusted: true, received: 2)
        settled.preferences.allWindows = true
        settled.preferences.showMenuBarIcon = false
        model.update(settled)

        #expect(model.state.received == 2)
        #expect(model.state.isTrusted == true)
        #expect(model.state.preferences.allWindows == true)
        #expect(model.state.preferences.showMenuBarIcon == false)
    }

    @Test func displayedShortcutPreservesSettledStatusAcrossStartingAndUpdatesWhenSettled() {
        var sent: [MessageToTabber] = []
        let model = SettingsModel(state: makeState(shortcut: .takenElsewhere), send: { sent.append($0) })
        #expect(model.displayedShortcut == .takenElsewhere)

        // Pausing immediately sets both state.shortcut and displayedShortcut to .switchedOff.
        model.setPaused(true) // sent = 1
        #expect(model.state.shortcut == .switchedOff)
        #expect(model.displayedShortcut == .switchedOff)
        #expect(sent == [.setPaused(true)])

        // Unpausing transitions state.shortcut to .starting while displayedShortcut preserves .switchedOff.
        model.setPaused(false) // sent = 2
        #expect(model.state.shortcut == .starting)
        #expect(model.displayedShortcut == .switchedOff)
        #expect(sent == [.setPaused(true), .setPaused(false)])

        // Settled update reporting .starting keeps displayedShortcut at .switchedOff.
        model.update(makeState(shortcut: .starting, received: 2))
        #expect(model.state.shortcut == .starting)
        #expect(model.displayedShortcut == .switchedOff)

        // Settled update reporting .owned updates displayedShortcut to .owned.
        model.update(makeState(shortcut: .owned, received: 2))
        #expect(model.state.shortcut == .owned)
        #expect(model.displayedShortcut == .owned)
    }

    @Test func setOpenAtLoginUpdatesOptimisticallyAndAdoptsServerStatusOnceSynced() {
        var sent: [MessageToTabber] = []
        let model = SettingsModel(state: makeState(openAtLogin: .notRegistered), send: { sent.append($0) })

        model.setOpenAtLogin(true) // sent = 1
        #expect(model.state.openAtLogin == .enabled)
        #expect(sent == [.setOpenAtLogin(true)])

        // Lagging update preserves optimistic .enabled.
        model.update(makeState(openAtLogin: .notRegistered, received: 0))
        #expect(model.state.openAtLogin == .enabled)

        // Synced update adopts macOS-reported .requiresApproval.
        model.update(makeState(openAtLogin: .requiresApproval, received: 1))
        #expect(model.state.openAtLogin == .requiresApproval)

        model.setOpenAtLogin(false) // sent = 2
        #expect(model.state.openAtLogin == .notRegistered)
        #expect(sent == [.setOpenAtLogin(true), .setOpenAtLogin(false)])
    }

    @Test func actionMessagesForwardExpectedPayloads() {
        var sent: [MessageToTabber] = []
        let model = SettingsModel(state: makeState(), send: { sent.append($0) })

        model.setRecordingShortcut(true)
        model.setRecordingShortcut(false)
        model.shown()
        model.quitTabber()

        #expect(sent == [
            .setRecordingShortcut(true),
            .setRecordingShortcut(false),
            .shown,
            .quitTabber,
        ])
    }

    @Test func requestSuspendsUntilMatchingReceivedArrivesAndResumesInOrder() async {
        var sent: [MessageToTabber] = []
        let model = SettingsModel(state: makeState(received: 0), send: { sent.append($0) })

        var firstDone = false
        var secondDone = false

        let firstTask = Task { @MainActor in
            await model.request(.retry)
            firstDone = true
        }
        let secondTask = Task { @MainActor in
            await model.request(.requestAccess)
            secondDone = true
        }

        await Task.yield()
        #expect(sent == [.retry, .requestAccess])
        #expect(!firstDone)
        #expect(!secondDone)

        model.update(makeState(received: 1))
        await firstTask.value
        #expect(firstDone)
        #expect(!secondDone)

        model.update(makeState(received: 2))
        await secondTask.value
        #expect(secondDone)
    }

    @Test func requestReturnsImmediatelyWhenAlreadySyncedInsideSend() async {
        var model: SettingsModel?
        let instance = SettingsModel(state: makeState(received: 0)) { _ in
            model?.update(makeState(shortcut: .owned, received: 1))
        }
        model = instance

        await instance.request(.retry)
        #expect(instance.state.received == 1)
    }
}
