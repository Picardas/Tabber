/// Every `SettingsPreference`'s current value, as Tabber reads them and Settings shows them.
nonisolated struct SettingsPreferences: Equatable, Sendable {
    var showMinimized: Bool
    var showHidden: Bool
    var allDesktops: Bool
    var showFullScreen: Bool
    var allWindows: Bool
    var restoreOnSwitch: RestoreMode
    var hideAppsWithoutWindows = false
    var windowsLayout = WindowsLayoutStyle.icons
    var backwardShortcut = BackwardShortcut.default
    var showMenuBarIcon = false

    /// `preference`'s value.
    subscript(preference: SettingsPreference) -> SettingsValue {
        switch preference {
        case .showMinimized: .bool(showMinimized)
        case .showHidden: .bool(showHidden)
        case .allDesktops: .bool(allDesktops)
        case .showFullScreen: .bool(showFullScreen)
        case .allWindows: .bool(allWindows)
        case .restoreOnSwitch: .restoreMode(restoreOnSwitch)
        case .hideAppsWithoutWindows: .bool(hideAppsWithoutWindows)
        case .windowsLayout: .windowsLayout(windowsLayout)
        case .backwardShortcut: .backwardShortcut(backwardShortcut)
        case .showMenuBarIcon: .bool(showMenuBarIcon)
        }
    }

    /// Whether Settings lets `preference` be changed now: one that only matters with another
    /// setting is grayed out (disabled) without it, and keeps its stored value meanwhile.
    func isAvailable(_ preference: SettingsPreference) -> Bool {
        switch preference {
        // Only a listed minimized window can be brought back, and Windows mode always brings
        // back the one chosen.
        case .restoreOnSwitch: showMinimized && !allWindows
        // Layout only applies in Windows mode.
        case .windowsLayout: allWindows
        case .showMinimized, .showHidden, .allDesktops, .showFullScreen, .allWindows,
             .hideAppsWithoutWindows, .backwardShortcut, .showMenuBarIcon: true
        }
    }

    /// Sets `preference` to `value`, if it's of the kind `preference` takes; returns whether it was.
    @discardableResult
    mutating func set(_ value: SettingsValue, for preference: SettingsPreference) -> Bool {
        switch (preference, value) {
        case let (.showMinimized, .bool(isOn)): showMinimized = isOn
        case let (.showHidden, .bool(isOn)): showHidden = isOn
        case let (.allDesktops, .bool(isOn)): allDesktops = isOn
        case let (.showFullScreen, .bool(isOn)): showFullScreen = isOn
        case let (.allWindows, .bool(isOn)): allWindows = isOn
        case let (.restoreOnSwitch, .restoreMode(mode)): restoreOnSwitch = mode
        case let (.hideAppsWithoutWindows, .bool(isOn)): hideAppsWithoutWindows = isOn
        case let (.windowsLayout, .windowsLayout(style)): windowsLayout = style
        case let (.backwardShortcut, .backwardShortcut(shortcut)): backwardShortcut = shortcut
        case let (.showMenuBarIcon, .bool(isOn)): showMenuBarIcon = isOn
        default: return false
        }
        return true
    }
}

// MARK: - Coding

/// On the Settings pipe: an object with every preference under its stored key, e.g.
/// `{"switcher.allWindows": false, "switcher.restoreOnSwitch": "withOption", …}`. A key
/// missing, unknown or with the wrong type of value is refused.
nonisolated extension SettingsPreferences: Codable {
    init(from decoder: any Decoder) throws {
        try StrictKeys.check(decoder, allowed: Set(SettingsPreference.allCases.map(\.rawValue)))
        let container = try decoder.container(keyedBy: AnyCodingKey.self)
        self = .init(showMinimized: false, showHidden: false, allDesktops: false, showFullScreen: false,
                     allWindows: false, restoreOnSwitch: .withOption)
        for preference in SettingsPreference.allCases {
            let value = try SettingsValue.decode(for: preference, from: container,
                                                 forKey: AnyCodingKey(preference.rawValue))
            set(value, for: preference)
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: AnyCodingKey.self)
        for preference in SettingsPreference.allCases {
            try self[preference].encode(to: &container, forKey: AnyCodingKey(preference.rawValue))
        }
    }
}
