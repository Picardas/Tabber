import Foundation

/// Sets up the preferences at launch.
nonisolated enum Preferences {
    /// Call once at launch, before anything reads the switcher's settings.
    static func registerDefaults(_ defaults: UserDefaults = .standard) {
        // As the native switcher: every app with a window is listed, minimized, hidden, on another
        // desktop or full screen (owner, 22 Nov 2026). Only settings the user changed are stored.
        defaults.register(defaults: [PrefKey.restoreOnSwitch: PrefDefault.restoreOnSwitch.rawValue,
                                     PrefKey.showMinimized: PrefDefault.showMinimized,
                                     PrefKey.showHidden: PrefDefault.showHidden,
                                     PrefKey.allDesktops: PrefDefault.allDesktops,
                                     PrefKey.showFullScreen: PrefDefault.showFullScreen,
                                     PrefKey.allWindows: PrefDefault.allWindows,
                                     PrefKey.hideAppsWithoutWindows: PrefDefault.hideAppsWithoutWindows,
                                     PrefKey.windowsLayout: PrefDefault.windowsLayout.rawValue,
                                     PrefKey.backwardShortcut: PrefDefault.backwardShortcut.rawValue,
                                     PrefKey.showMenuBarIcon: PrefDefault.showMenuBarIcon])
    }
}
