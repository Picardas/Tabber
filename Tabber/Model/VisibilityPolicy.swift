/// Which windows the switcher lists, from the settings.
nonisolated struct VisibilityPolicy: Sendable, Equatable, Codable {
    var showMinimized = false
    var showHidden = false
    var allDesktops = false
    /// One item per window rather than per app.
    var allWindows = false
    /// Full-screen apps (on their own spaces). The app's setting is on by default;
    /// off here so a bare policy lists only what's on screen.
    var fullScreen = false
    /// When true (*Include windowless apps* unchecked), leaves out an app with no window at all
    /// in Apps mode (`AppFilter.listedApps`) and omits windowless apps in Windows mode
    /// (`SessionOpening.listing`).
    var hideAppsWithoutWindows = false

    /// Whether any off-screen window can be listed: the window server's spaces are read
    /// (`WindowSpaces`) only then.
    var listsOffscreenWindows: Bool { showMinimized || showHidden || allDesktops || fullScreen }

    /// Whether the window list must include off-screen windows: when one can be listed, or when
    /// windowless apps can be listed (Apps mode, or Windows mode with *Include windowless apps*
    /// on), which must distinguish an app with no windows from one whose windows are all left out
    /// (all minimized, say, with *Minimized windows* off).
    var needsOffscreenWindows: Bool { listsOffscreenWindows || !allWindows || !hideAppsWithoutWindows }

    /// Whether the window server's spaces (and the window tags) are read at ⌘⇥: when an
    /// off-screen window can be listed, or when windowless apps can be listed (Apps mode, or
    /// Windows mode with *Include windowless apps* on), where a window an app closed but keeps
    /// would otherwise leave out an app that should be listed with no windows. The read-ahead
    /// follows the same condition.
    var wantsSpaces: Bool { listsOffscreenWindows || !allWindows || !hideAppsWithoutWindows }

    func includes(_ state: WindowState) -> Bool {
        switch state {
        case .visible: true
        case .minimized: showMinimized
        case .otherDesktop: allDesktops
        case .fullScreen: fullScreen
        case .hidden: showHidden
        // Without the spaces the two settings act together.
        case .offscreenUnknown: showMinimized || allDesktops
        case .helper: false
        }
    }
}

/// The Accessibility read a session needs, from the settings.
nonisolated extension VisibilityPolicy {
    /// Titles only in Windows mode. Otherwise a read helps only without the window
    /// server's spaces and when a window it would tell apart can be listed: with
    /// *Minimized windows* or *Apps on all desktops* on. Hidden and full-screen apps
    /// don't need it, so by default no app is read at ⌘⇥.
    func detailsRead(hasSpaces: Bool) -> DetailsRead {
        if allWindows { return .titles }
        return !hasSpaces && (showMinimized || allDesktops) ? .states : .none
    }
}
