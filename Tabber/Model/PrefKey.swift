/// Every key Tabber stores in its preferences, grouped by area. The strings are what's on
/// disk (and what `defaults write` takes), so they never change once shipped.
nonisolated enum PrefKey {
    // MARK: - Settings

    /// Minimized windows count (on by default, as natively). The stored string keeps the
    /// British spelling it shipped with.
    static let showMinimized = "switcher.showMinimised"
    /// Hidden apps count (on by default).
    static let showHidden = "switcher.showHidden"
    /// Windows on other desktops count (on by default).
    static let allDesktops = "switcher.allDesktops"
    /// Full-screen apps count (on by default).
    static let showFullScreen = "switcher.showFullScreen"
    /// List windows rather than apps.
    static let allWindows = "switcher.allWindows"
    /// Apps mode leaves out apps with no window at all (off by default, as natively: Settings
    /// shows it as *Include windowless apps*, checked).
    static let hideAppsWithoutWindows = "switcher.hideAppsWithoutWindows"
    /// "withOption" (the default, as natively) or "always": when switching
    /// un-minimizes a lone minimized window. Hidden apps are always shown.
    static let restoreOnSwitch = "switcher.restoreOnSwitch"
    /// "icons" (the default) or "list": how Windows mode lays out items.
    static let windowsLayout = "switcher.windowsLayout"
    /// "cmd+50" (⌘`, the default), "none", or another canonical shortcut string: cycles
    /// backward while the switcher is open.
    static let backwardShortcut = "switcher.backwardShortcut"
    /// Show the optional menu bar status item (off by default).
    static let showMenuBarIcon = "app.showMenuBarIcon"

    // MARK: - Kill switches

    /// Kill switch for the private window-server reader that tells minimized
    /// windows from ones on other desktops.
    static let disablePrivateSpaces = "switcher.disablePrivateSpaces"
    /// Kill switch for Accessibility's private window IDs (`_AXUIElementGetWindow`). Windows are
    /// matched by ID alone, so with it on no window gets a title, and none is raised, unminimized
    /// or closed: each shows its app's name and a number, and choosing it activates the app.
    static let disableAXWindowID = "switcher.disableAXWindowID"
    /// Kill switch for finding windows beyond AXWindows by remote token
    /// (`_AXUIElementCreateWithRemoteToken`): titles then come from this desktop's windows only.
    static let disableAXRemoteWindows = "switcher.disableAXRemoteWindows"
    /// Kill switch for the window server's window tags (SkyLight's batched window query), which
    /// tell a minimized or hidden window from one its app closed but keeps.
    static let disableWindowTags = "switcher.disableWindowTags"
    /// Kill switch for taking ⌘⇥ over from the system switcher.
    static let disableTakeover = "switcher.disableTakeover"
    /// Kill switch for Calendar's live (dated) icon.
    static let disableCalendarIcon = "switcher.disableCalendarIcon"
    /// Kill switch for the rebuilt Dock glass; the public fallback is used instead.
    static let disableDockGlass = "switcher.disableDockGlass"
    /// Kill switch for the session's scroll tap (an active event tap taking scroll-wheel events
    /// anywhere while the panel shows): then only scrolls over the panel move the selection.
    static let disableScrollTap = "switcher.disableScrollTap"
    /// Kill switch for committing on the shown panel's modifier changes: the 10 ms ⌘ poll then
    /// runs after the show too, as before.
    static let disableModifierCommit = "switcher.disableModifierCommit"

    // MARK: - Crash latches and markers

    /// Crash latch for Calendar's live icon: the macOS and Tabber build being tried.
    static let calendarIconPending = "switcher.calendarIconPending"
    /// Crash latch: the build the Dock glass is being tried on, until a panel has shown.
    static let dockGlassPending = "switcher.dockGlassPending"
    /// The system switcher's hot keys Tabber turned off, kept until each is back on.
    static let savedNativeSwitcherState = "nativeSwitcher.savedState"
    /// Symbolic hot key 27 ("Move focus to next window") Tabber temporarily suspended, kept until it is back on.
    static let savedWindowCycleHotKeyState = "nativeSwitcher.windowCycleSuspended"
    /// Set while Tabber runs and removed on a normal quit (`LaunchGuard`).
    static let appRunning = "app.running"
    /// When recent runs ended without a normal quit, in seconds since 1970 (`LaunchGuard`).
    static let recentCrashes = "app.recentCrashes"

    // MARK: - One-time state

    /// Set once Tabber has run, so Settings opens by itself only the first time.
    static let hasLaunched = "app.hasLaunched"
    /// The macOS major version the user was last told Tabber doesn't support yet.
    static let notifiedUntestedMajor = "app.notifiedUntestedMajor"
    /// Accessibility has been asked for once, so macOS won't show its alert again.
    /// The stored name says "switcher" although it's app-wide; renaming it would forget it.
    static let accessRequested = "switcher.accessRequested"
}
