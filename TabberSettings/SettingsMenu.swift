import AppKit
#if canImport(Tabber) && !SWIFT_PACKAGE
@testable import Tabber
#endif

/// Agents never show a main menu, but its key equivalents still work while
/// Settings is key: ⌘W closes it, ⌘Q quits Settings (Tabber keeps running).
enum SettingsMenu {
    /// The app menu with Quit, and the Window menu with Close.
    static func make() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu(title: String(localized: "Tabber Settings",
                                           table: SettingsHost.table, bundle: SettingsHost.bundle,
                                           comment: "The Settings window's title."))
        appMenu.addItem(withTitle: String(localized: "Quit Tabber Settings",
                                          table: SettingsHost.table, bundle: SettingsHost.bundle,
                                          comment: "Menu item for ⌘Q while Settings is open: closes Settings; Tabber keeps running."),
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenuItem(appMenu))

        let windowMenu = NSMenu(title: String(localized: "Window",
                                              table: SettingsHost.table, bundle: SettingsHost.bundle,
                                              comment: "The menu that holds Close (⌘W), active while Settings is open; Tabber shows no menu bar."))
        windowMenu.addItem(withTitle: String(localized: "Close", table: SettingsHost.table, bundle: SettingsHost.bundle,
                                             comment: "Window menu item: closes Settings (⌘W)."),
                           action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(submenuItem(windowMenu))
        return main
    }

    /// A menu bar item holding `menu`.
    private static func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}
