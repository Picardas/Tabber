import AppKit

/// The entry point: an agent app (no Dock icon) run by `AppDelegate`.
@main
enum TabberMain {
    /// Held here: `NSApplication.delegate` is weak.
    private static let delegate = AppDelegate()

    static func main() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.run()
    }
}
