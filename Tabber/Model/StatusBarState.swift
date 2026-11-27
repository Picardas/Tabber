/// What `StatusBarController` shows, derived from the menu-bar preference, `ShortcutStatus`,
/// and lifecycle state so visibility, pause, and icon appearance are tested without AppKit.
nonisolated struct StatusBarState: Equatable, Sendable {
    enum PauseAction: Equatable, Sendable {
        case pause
        case resume
    }

    var isVisible: Bool
    var isPaused: Bool
    var appearsDisabled: Bool
    var pauseAction: PauseAction

    init(showMenuBarIcon: Bool, status: ShortcutStatus, stopped: Bool = false) {
        let paused = status == .switchedOff
        self.isVisible = showMenuBarIcon && !stopped
        self.isPaused = paused
        self.appearsDisabled = paused
        self.pauseAction = paused ? .resume : .pause
    }

    /// The `paused` flag sent to `onSetPaused` when the menu item is clicked.
    var toggledPaused: Bool { !isPaused }
}
