import Foundation

/// What Settings needs to know about the switcher's window readers, read in Tabber, where they run.
extension SettingsCapabilities {
    static var current: SettingsCapabilities {
        SettingsCapabilities(canSeparateMinimized: WindowSpaces.isAvailable,
                             privateSpacesDisabled: UserDefaults.standard.bool(forKey: PrefKey.disablePrivateSpaces))
    }
}
