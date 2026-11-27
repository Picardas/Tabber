import AppKit
import SwiftUI

/// The Settings window. Closing it ends Settings (`onClose`), after activation has gone
/// back to the app that was in front when it opened.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    /// Where the window's frame is kept between runs, in Settings' own preferences.
    private static let frameName = "Settings"

    private let window: NSWindow
    /// The app that was in front when Settings opened gets activation back on close.
    private var previousApp: NSRunningApplication?
    /// Called once the window has closed.
    private let onClose: () -> Void

    init(model: SettingsModel, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let host = NSHostingController(rootView: SettingsView(model: model))
        host.sizingOptions = .preferredContentSize
        window = NSWindow(contentViewController: host)
        super.init()
        window.title = String(localized: "Tabber Settings", table: SettingsHost.table, bundle: SettingsHost.bundle,
                              comment: "The Settings window's title.")
        window.styleMask = [.titled, .closable]
        // Opens on the current desktop rather than switching to where it was last.
        window.collectionBehavior = [.moveToActiveSpace, .auxiliary]
        window.isReleasedWhenClosed = false
        // Settings starts fresh each time: nothing for macOS to reopen.
        window.isRestorable = false
        window.delegate = self
        placeWindow()
    }

    /// Where it was last (only its position: the content decides its size), or centered the first time.
    private func placeWindow() {
        let contentSize = window.contentRect(forFrameRect: window.frame).size
        if window.setFrameUsingName(Self.frameName) {
            let topLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
            window.setContentSize(contentSize)
            window.setFrameTopLeftPoint(topLeft)
        } else {
            window.center()
        }
        window.setFrameAutosaveName(Self.frameName)
    }

    /// Brings the window forward on the current desktop. `previous` (the app in front when
    /// Tabber asked) is kept unless Settings is already active, as it then was before.
    func show(previousApp previous: PreviousApp?) {
        if !NSApp.isActive, let previous, let app = NSRunningApplication(processIdentifier: previous.pid),
           app.bundleIdentifier == previous.bundleIdentifier {
            previousApp = app
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// Settings is ending: activation goes back to the app that was in front, once.
    func handBackActivation() {
        guard let previousApp else { return }
        self.previousApp = nil
        if !previousApp.isTerminated {
            NSApp.yieldActivation(to: previousApp)
            previousApp.activate()
        }
    }

    func windowWillClose(_ notification: Notification) {
        handBackActivation()
        onClose()
    }
}
