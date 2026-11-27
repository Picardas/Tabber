/// Each setting's default, declared once: `Preferences.registerDefaults` registers these and
/// `SettingsPreferences.defaults` starts from them, so the two can't disagree.
nonisolated enum PrefDefault {
    static let showMinimized = true
    static let showHidden = true
    static let allDesktops = true
    static let showFullScreen = true
    static let allWindows = false
    static let hideAppsWithoutWindows = false
    static let restoreOnSwitch = RestoreMode.withOption
    static let windowsLayout = WindowsLayoutStyle.icons
    static let backwardShortcut = BackwardShortcut.default
    static let showMenuBarIcon = false
}
