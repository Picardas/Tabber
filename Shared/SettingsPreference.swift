/// The preferences Settings shows and changes, each by its stored key (`PrefKey`): the
/// one list both processes use. Settings binds its controls through it, and Tabber
/// accepts a change (`MessageToTabber.set`) only for these keys, each with its own type.
/// Everything else Tabber stores (kill switches, crash latches, one-time state) stays
/// out of Settings' reach.
nonisolated enum SettingsPreference: String, CaseIterable, Sendable {
    /// *Minimized windows* (`PrefKey.showMinimized`).
    case showMinimized = "switcher.showMinimised"
    /// *Hidden apps* (`PrefKey.showHidden`).
    case showHidden = "switcher.showHidden"
    /// *Apps on all desktops* (`PrefKey.allDesktops`).
    case allDesktops = "switcher.allDesktops"
    /// *Full-screen apps* (`PrefKey.showFullScreen`).
    case showFullScreen = "switcher.showFullScreen"
    /// *Switch between* (`PrefKey.allWindows`): windows rather than apps.
    case allWindows = "switcher.allWindows"
    /// *Include windowless apps* unchecked (`PrefKey.hideAppsWithoutWindows`): Apps mode
    /// leaves out apps with no window at all.
    case hideAppsWithoutWindows = "switcher.hideAppsWithoutWindows"
    /// *Restore windows* (`PrefKey.restoreOnSwitch`).
    case restoreOnSwitch = "switcher.restoreOnSwitch"
    /// *Windows layout* (`PrefKey.windowsLayout`): icons or vertical list.
    case windowsLayout = "switcher.windowsLayout"
    /// *Cycle backward* (`PrefKey.backwardShortcut`): shortcut to step backward while open.
    case backwardShortcut = "switcher.backwardShortcut"
    /// *Show menu bar icon* (`PrefKey.showMenuBarIcon`).
    case showMenuBarIcon = "app.showMenuBarIcon"

    /// The type of value each one takes.
    enum Kind: Sendable {
        case bool
        case restoreMode
        case windowsLayout
        case backwardShortcut
    }

    var kind: Kind {
        switch self {
        case .showMinimized, .showHidden, .allDesktops, .showFullScreen, .allWindows,
             .hideAppsWithoutWindows, .showMenuBarIcon:
            .bool
        case .restoreOnSwitch:
            .restoreMode
        case .windowsLayout:
            .windowsLayout
        case .backwardShortcut:
            .backwardShortcut
        }
    }
}

/// A value for a `SettingsPreference`, of its kind.
nonisolated enum SettingsValue: Equatable, Sendable {
    case bool(Bool)
    case restoreMode(RestoreMode)
    case windowsLayout(WindowsLayoutStyle)
    case backwardShortcut(BackwardShortcut)

    /// Whether this is the kind of value `preference` takes.
    func fits(_ preference: SettingsPreference) -> Bool {
        switch (self, preference.kind) {
        case (.bool, .bool), (.restoreMode, .restoreMode), (.windowsLayout, .windowsLayout),
             (.backwardShortcut, .backwardShortcut):
            true
        default: false
        }
    }

    /// As stored in the preferences: a `Bool`, or the mode/layout/shortcut raw string.
    var stored: Any {
        switch self {
        case let .bool(value): value
        case let .restoreMode(mode): mode.rawValue
        case let .windowsLayout(style): style.rawValue
        case let .backwardShortcut(shortcut): shortcut.rawValue
        }
    }

    // MARK: - Coding

    /// The value under `key`, decoded as the kind `preference` takes: a JSON Boolean, or
    /// a raw string for `RestoreMode` / `WindowsLayoutStyle` / `BackwardShortcut`. Anything else throws.
    static func decode<Key: CodingKey>(for preference: SettingsPreference, from container: KeyedDecodingContainer<Key>,
                                       forKey key: Key) throws -> SettingsValue {
        switch preference.kind {
        case .bool:
            return .bool(try container.decode(Bool.self, forKey: key))
        case .restoreMode:
            let raw = try container.decode(String.self, forKey: key)
            guard let mode = RestoreMode(rawValue: raw) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Unknown mode")
            }
            return .restoreMode(mode)
        case .windowsLayout:
            let raw = try container.decode(String.self, forKey: key)
            guard let style = WindowsLayoutStyle(rawValue: raw) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Unknown layout")
            }
            return .windowsLayout(style)
        case .backwardShortcut:
            let raw = try container.decode(String.self, forKey: key)
            guard let shortcut = BackwardShortcut(rawValue: raw) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Unknown shortcut")
            }
            return .backwardShortcut(shortcut)
        }
    }

    /// Encodes the bare value under `key`.
    func encode<Key: CodingKey>(to container: inout KeyedEncodingContainer<Key>, forKey key: Key) throws {
        switch self {
        case let .bool(value): try container.encode(value, forKey: key)
        case let .restoreMode(mode): try container.encode(mode.rawValue, forKey: key)
        case let .windowsLayout(style): try container.encode(style.rawValue, forKey: key)
        case let .backwardShortcut(shortcut): try container.encode(shortcut.rawValue, forKey: key)
        }
    }
}
