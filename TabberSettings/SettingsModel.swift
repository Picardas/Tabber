import Observation
#if canImport(Tabber) && !SWIFT_PACKAGE
@testable import Tabber
#endif

/// What Settings shows, fed by Tabber's state (`MessageToSettings.state`), and the way its
/// controls change things: every change is a message to Tabber, which owns the preferences,
/// the Accessibility grant and the login item. Settings reads and writes no preferences.
@Observable final class SettingsModel {
    /// Tabber's latest state, with this side's own changes laid over it until Tabber has
    /// applied them, so a control never jumps back while its change is on the way.
    private(set) var state: SettingsState
    /// The shortcut status Settings shows in the warning banner: keeps the previous settled
    /// status while a retry or unpause is `.starting`, so the banner doesn't collapse and
    /// re-expand the window.
    private(set) var displayedShortcut: ShortcutStatus

    /// Sends a message to Tabber.
    @ObservationIgnored private let send: (MessageToTabber) -> Void
    /// Messages sent so far: Tabber's state says how many it has read (`SettingsState.received`).
    @ObservationIgnored private var sent = 0
    /// Callers waiting for Tabber to have read their message, by its number.
    @ObservationIgnored private var waiting: [(number: Int, continuation: CheckedContinuation<Void, Never>)] = []

    init(state: SettingsState, send: @escaping (MessageToTabber) -> Void) {
        self.state = state
        self.displayedShortcut = state.shortcut
        self.send = send
    }

    /// A new state from Tabber.
    func update(_ new: SettingsState) {
        var shown = new
        if new.received < sent {
            // A change of ours is still on the way: keep showing it.
            shown.preferences = state.preferences
            shown.openAtLogin = state.openAtLogin
            shown.shortcut = state.shortcut
        }
        state = shown
        if shown.shortcut != .starting {
            displayedShortcut = shown.shortcut
        }
        let answered = waiting.filter { $0.number <= new.received }
        waiting.removeAll { $0.number <= new.received }
        for waiter in answered { waiter.continuation.resume() }
    }

    // MARK: - Changes

    /// Changes `preference`, shown at once, stored by Tabber.
    func set(_ value: SettingsValue, for preference: SettingsPreference) {
        guard state.preferences[preference] != value, state.preferences.set(value, for: preference) else { return }
        post(.set(preference, value))
    }

    /// Turns *Open at login* on or off; the toggle then shows what macOS reports.
    func setOpenAtLogin(_ enabled: Bool) {
        state.openAtLogin = enabled ? .enabled : .notRegistered
        post(.setOpenAtLogin(enabled))
    }

    /// Pauses or resumes taking ⌘⇥ (`PrefKey.disableTakeover`).
    func setPaused(_ paused: Bool) {
        if paused {
            state.shortcut = .switchedOff
            displayedShortcut = .switchedOff
        } else {
            state.shortcut = .starting
        }
        post(.setPaused(paused))
    }

    /// Tells Tabber whether Settings is listening for a new backward-cycling shortcut.
    func setRecordingShortcut(_ recording: Bool) {
        post(.setRecordingShortcut(recording))
    }

    /// *Quit Tabber*: Tabber quits, and Settings with it (its pipe closes).
    func quitTabber() {
        post(.quitTabber)
    }

    /// Answers Tabber's `show` once the window is ordered front, so Tabber knows Settings
    /// is alive. Counted like any message (`received`).
    func shown() {
        post(.shown)
    }

    /// Sends `message` and returns once Tabber has acted on it and its state since is in.
    func request(_ message: MessageToTabber) async {
        let number = post(message)
        guard state.received < number else { return }
        await withCheckedContinuation { waiting.append((number, $0)) }
    }

    /// Sends `message`; returns its number.
    @discardableResult
    private func post(_ message: MessageToTabber) -> Int {
        sent += 1
        send(message)
        return sent
    }
}
