import AppKit
import os

/// Tabber Settings: started by Tabber when Settings is to show, and ended when its window
/// closes, on ⌘Q, or when Tabber goes (EOF on stdin). It shows only what Tabber sends.
final class SettingsAppDelegate: NSObject, NSApplicationDelegate {
    private static let log = Logger(category: "SettingsAppDelegate")
    private var link: TabberLink?
    /// Made from Tabber's first state, with the window.
    private var model: SettingsModel?
    private var window: SettingsWindowController?
    /// A `show` that came before the first state (Tabber sends the state first, so never in practice).
    private var pendingShow: PreviousApp??

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The kit checks the bare executable still identifies itself (the embedded Info.plist's bundle
        // ID) and found its Tabber (`SettingsHost`): the build's IDs, no user data.
        Self.log.info("""
            Tabber Settings started: bundle \(Bundle.main.bundleIdentifier ?? "none", privacy: .public), \
            strings from \(SettingsHost.bundle.bundleIdentifier ?? "none", privacy: .public)
            """)
        NSApp.mainMenu = SettingsMenu.make()
        link = TabberLink(onMessage: { [weak self] in self?.handle($0) },
                          onEnd: { NSApp.terminate(nil) })
        // Opened some other way than by Tabber (no pipe to take over): there's nothing to show.
        if link == nil { NSApp.terminate(nil) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        window?.handBackActivation()
        link?.close()
    }

    /// Any window state macOS restores is decoded securely (Apple's advice since macOS 14).
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    private func handle(_ message: MessageToSettings) {
        switch message {
        case let .state(state):
            if let model {
                model.update(state)
            } else {
                let model = SettingsModel(state: state) { [weak self] in self?.link?.send($0) }
                self.model = model
                window = SettingsWindowController(model: model) {
                    // After the close has finished, so the window is gone first.
                    DispatchQueue.main.async { NSApp.terminate(nil) }
                }
                if let previous = pendingShow {
                    pendingShow = nil
                    window?.show(previousApp: previous)
                    model.shown()
                }
            }
        case let .show(previous):
            guard let window else {
                pendingShow = .some(previous)
                return
            }
            window.show(previousApp: previous)
            model?.shown()
        }
    }
}
