import CoreGraphics

/// One of an app's windows as Accessibility reports it: from AXWindows (the current desktop's
/// windows, and minimized ones), or found by element ID through a remote token (`isRemote`:
/// windows on other desktops and in full screen, `RemoteWindowScan`).
nonisolated struct AccessibilityWindow: Sendable, Equatable, Codable {
    /// Top-left global coordinates, as window-server bounds are.
    var frame: CGRect
    var isMinimized: Bool
    /// Already cleaned for one line; empty when the window has none.
    var title: String
    /// The window-server ID `_AXUIElementGetWindow` reported, as read: nil when the call
    /// wasn't made (`AXWindowIDGate`) or failed. Never used as it is; see `windowID`.
    var reportedWindowID: CGWindowID? = nil
    /// The reported ID once `AXWindowIDCheck` has accepted it against this ⌘⇥'s window list;
    /// nil until then, and whenever it wasn't. `WindowMatcher` pairs by this alone.
    var windowID: CGWindowID? = nil
    /// Found through a remote token rather than AXWindows. Such an element only ever gives a
    /// title and a window to act on (`AXWindowIDCheck` maps it only to a window shown on some
    /// space); it never decides a window's state (`WindowMatcher.refine`), the tags' AXMinimized
    /// check or the veto.
    var isRemote = false
}
