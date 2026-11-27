import AppKit

/// A switcher item for VoiceOver: a button whose press switches to its app.
/// AppKit's accessibility calls arrive on the main thread.
nonisolated final class SwitcherItemElement: NSAccessibilityElement {
    /// Switches to the item's app, as a click does.
    private let press: @MainActor () -> Void

    init(press: @escaping @MainActor () -> Void) {
        self.press = press
        super.init()
    }

    // As the Dock's buttons: enabled, and in no window (the list stands on its own).
    override func isAccessibilityEnabled() -> Bool { true }
    override func accessibilityWindow() -> Any? { nil }

    override func accessibilityPerformPress() -> Bool {
        let press = press
        // As for the hit test: the main thread, without trapping if called from elsewhere.
        if Thread.isMainThread {
            MainActor.assumeIsolated { press() }
        } else {
            Task { @MainActor in press() }
        }
        return true
    }
}
