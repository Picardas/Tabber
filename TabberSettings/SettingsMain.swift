import AppKit

/// The entry point: an agent app (no Dock icon) run by `SettingsAppDelegate`. A bare executable in
/// Tabber's `Contents/Helpers`, so Launch Services never registers it: it finds its Tabber first,
/// for its strings and icon, and quits cleanly if that isn't this build's (`SettingsHost`).
@main
enum SettingsMain {
    /// Held here: `NSApplication.delegate` is weak.
    private static let delegate = SettingsAppDelegate()

    static func main() {
        guard SettingsHost.resolve() else { exit(0) }
        let app = NSApplication.shared
        // No bundle, so no LSUIElement: no Dock icon, set here before anything shows.
        app.setActivationPolicy(.accessory)
        app.applicationIconImage = SettingsHost.icon
        app.delegate = delegate
        app.run()
    }
}
