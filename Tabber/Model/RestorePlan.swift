import CoreGraphics

/// Decides what switching to an app restores, from its windows' states and the setting.
nonisolated enum RestorePlan {
    /// The restore for an app with `windows` (its listed windows and their states, from the
    /// session's snapshot). `target` is the window chosen in the all-windows mode, nil for an
    /// app; `canUnminimize` says whether Tabber may set a window's minimized state (Accessibility).
    static func action(
        windows: [ClassifiedWindow],
        isHidden: Bool,
        mode: RestoreMode,
        optionDown: Bool,
        canUnminimize: Bool,
        target: CGWindowID? = nil
    ) -> RestoreAction {
        // A hidden app is shown whatever the mode, as the native switcher does.
        if isHidden { return .unhide }

        // A window chosen by name (the all-windows mode) is what the user asked for:
        // it comes back whatever the mode. ⌥ only governs switching to an app.
        if let target, let chosen = windows.first(where: { $0.window.number == target }) {
            switch chosen.state {
            case .minimized: return canUnminimize ? .unminimize(target) : .reopen
            default: return .activateOnly
            }
        }
        guard mode == .always || optionDown else { return .activateOnly }

        // Activating is enough when something will show: a window here, or on
        // another desktop (activating moves there).
        let shows: Set<WindowState> = [.visible, .otherDesktop, .fullScreen]
        if windows.contains(where: { shows.contains($0.state) }) { return .activateOnly }
        let minimized = windows.filter { $0.state == .minimized }
        if minimized.count == 1, canUnminimize, minimized[0].window.number != 0 {
            return .unminimize(minimized[0].window.number)
        }
        // Minimized but not one to pick: the app's own reopen handling decides,
        // as when it's clicked in the Dock. A window off screen without the window
        // server's lists to say where may be on another desktop, where reopening
        // could open a stray new window: just activate.
        if !minimized.isEmpty { return .reopen }
        return .activateOnly
    }
}
