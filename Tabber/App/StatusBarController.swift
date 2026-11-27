import AppKit
import Dispatch
import Foundation
import Observation

/// Optional menu bar status item, shown while `PrefKey.showMenuBarIcon` is on and synced
/// with whether Tabber is paused (`ShortcutStatus.switchedOff`).
final class StatusBarController: NSObject, NSMenuDelegate {
    private let shortcut: ShortcutState
    private let defaults: UserDefaults
    private let onOpenSettings: () -> Void
    private let onSetPaused: (Bool) -> Void
    private let onQuit: () -> Void

    private(set) var statusItem: NSStatusItem?
    let menu = NSMenu()
    let pauseItem = NSMenuItem()
    private var defaultsObserver: NSObjectProtocol?
    private var stopped = false

    init(
        shortcut: ShortcutState,
        defaults: UserDefaults = .standard,
        onOpenSettings: @escaping () -> Void,
        onSetPaused: @escaping (Bool) -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.shortcut = shortcut
        self.defaults = defaults
        self.onOpenSettings = onOpenSettings
        self.onSetPaused = onSetPaused
        self.onQuit = onQuit
        super.init()

        pauseItem.target = self
        pauseItem.action = #selector(togglePause)

        let settingsItem = NSMenuItem(
            title: String(localized: "Settings…", comment: "Menu bar item: opens Tabber Settings."),
            action: #selector(openSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self

        let quitItem = NSMenuItem(
            title: String(localized: "Quit", comment: "Menu bar item: quits Tabber."),
            action: #selector(quit),
            keyEquivalent: "q"
        )
        quitItem.target = self

        menu.delegate = self
        menu.addItem(pauseItem)
        menu.addItem(.separator())
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        menu.addItem(quitItem)

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
        observeShortcut()
        sync()
    }

    isolated deinit {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
        }
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
            self.defaultsObserver = nil
        }
        removeStatusItem()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        syncMenu()
    }

    private var state: StatusBarState {
        StatusBarState(
            showMenuBarIcon: defaults.bool(forKey: PrefKey.showMenuBarIcon),
            status: shortcut.status,
            stopped: stopped
        )
    }

    private func sync() {
        guard !stopped else { return }
        let state = self.state
        if state.isVisible {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                let image = NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: "Tabber")
                image?.isTemplate = true
                item.button?.image = image
                item.menu = menu
                statusItem = item
            }
            if statusItem?.button?.appearsDisabled != state.appearsDisabled {
                statusItem?.button?.appearsDisabled = state.appearsDisabled
            }
            syncMenu(for: state)
        } else {
            removeStatusItem()
        }
    }

    private func syncMenu(for state: StatusBarState? = nil) {
        let state = state ?? self.state
        switch state.pauseAction {
        case .resume:
            pauseItem.title = String(localized: "Resume Tabber",
                                     comment: "Menu bar item: resumes Tabber taking over Command-Tab.")
        case .pause:
            pauseItem.title = String(localized: "Pause Tabber",
                                     comment: "Menu bar item: pauses Tabber and returns Command-Tab to macOS.")
        }
    }

    private func removeStatusItem() {
        guard let item = statusItem else { return }
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
    }

    private func observeShortcut() {
        withObservationTracking {
            _ = shortcut.status
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.stopped else { return }
                    self.sync()
                    self.observeShortcut()
                }
            }
        }
    }

    @objc private func togglePause() {
        onSetPaused(state.toggledPaused)
    }

    @objc private func openSettings() {
        onOpenSettings()
    }

    @objc private func quit() {
        onQuit()
    }
}
