/// Settings' preferences as Tabber stores them.
nonisolated extension SettingsPreferences {
    /// Each setting's default (`PrefDefault`), as `Preferences.registerDefaults` registers them.
    static let defaults = SettingsPreferences(
        showMinimized: PrefDefault.showMinimized, showHidden: PrefDefault.showHidden,
        allDesktops: PrefDefault.allDesktops, showFullScreen: PrefDefault.showFullScreen,
        allWindows: PrefDefault.allWindows, restoreOnSwitch: PrefDefault.restoreOnSwitch,
        hideAppsWithoutWindows: PrefDefault.hideAppsWithoutWindows,
        windowsLayout: PrefDefault.windowsLayout, backwardShortcut: PrefDefault.backwardShortcut,
        showMenuBarIcon: PrefDefault.showMenuBarIcon)

    /// What's stored, read as the switcher reads it: through `bool` and `string`, which in
    /// the app are `UserDefaults.standard`'s (so the registered defaults and launch
    /// arguments count). An unknown restore mode, layout style, or shortcut reads as the default.
    init(bool: (String) -> Bool, string: (String) -> String?) {
        self = .defaults
        for preference in SettingsPreference.allCases {
            switch preference.kind {
            case .bool: set(.bool(bool(preference.rawValue)), for: preference)
            case .restoreMode: set(.restoreMode(RestoreMode(preference: string(preference.rawValue))), for: preference)
            case .windowsLayout: set(.windowsLayout(WindowsLayoutStyle(preference: string(preference.rawValue))), for: preference)
            case .backwardShortcut: set(.backwardShortcut(BackwardShortcut(preference: string(preference.rawValue))), for: preference)
            }
        }
    }

    /// Stores `value` for `preference` in `store`; returns whether it was of the kind
    /// `preference` takes (otherwise nothing is stored).
    @discardableResult
    static func store(_ value: SettingsValue, for preference: SettingsPreference, in store: any KeyValueStore) -> Bool {
        guard value.fits(preference) else { return false }
        store.set(value.stored, forKey: preference.rawValue)
        return true
    }
}
