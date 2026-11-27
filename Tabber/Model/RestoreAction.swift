import CoreGraphics

/// What to do, besides activating, when switching to an app.
nonisolated enum RestoreAction: Sendable, Equatable {
    /// Just activate it.
    case activateOnly
    /// Unhide it, which shows all its windows, then activate it.
    case unhide
    /// Un-minimize this window (with Accessibility), then activate the app.
    case unminimize(CGWindowID)
    /// Open the running app through Launch Services, as a Dock click does: its
    /// reopen handling un-minimizes a window when none is showing. The route
    /// without Accessibility; what the app does is up to it.
    case reopen
}
