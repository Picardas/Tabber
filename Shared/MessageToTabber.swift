/// What Settings asks of Tabber, one per line on Settings' stdout (`SettingsProtocol`).
/// Tabber owns the preferences, the Accessibility grant and the login item, so every
/// change goes through it.
nonisolated enum MessageToTabber: Equatable, Sendable {
    /// Store `value` for `preference`: only `SettingsPreference`'s keys, each with its own type.
    case set(SettingsPreference, SettingsValue)
    /// *Try Again* or *Turn On*: take ⌘⇥ again.
    case retry
    /// *Allow Access…* or *Open Settings…*: Tabber asks macOS for Accessibility access,
    /// with its alert (`AXIsProcessTrustedWithOptions` with the prompt).
    case requestAccess
    /// *Open at login*: register or unregister Tabber's login item.
    case setOpenAtLogin(Bool)
    /// *Pause switching*: pause or resume taking ⌘⇥ (`PrefKey.disableTakeover`).
    case setPaused(Bool)
    /// Settings is recording a new backward-cycling shortcut (suspends symbolic hot key 27
    /// while listening, when `WindowCycleGate` allows it, so ⌘` / ⌘§ reach the recorder).
    case setRecordingShortcut(Bool)
    /// *Quit Tabber*.
    case quitTabber
    /// The answer to every `show`, once the window is ordered front: Settings' main thread
    /// is alive, so Tabber doesn't restart it (`ShowWatch`).
    case shown
}

// MARK: - Coding

/// `{"version": 1, "type": "set", "key": "switcher.allWindows", "value": true}`,
/// `{"version": 1, "type": "setOpenAtLogin", "enabled": true}`,
/// `{"version": 1, "type": "setPaused", "paused": true}`,
/// `{"version": 1, "type": "setRecordingShortcut", "recording": true}`, or the type alone for
/// the rest (`{"version": 1, "type": "shown"}`).
nonisolated extension MessageToTabber: Codable {
    private enum CodingKeys: String, CodingKey, CaseIterable {
        case version, type, key, value, enabled, paused, recording
    }

    private enum Kind: String, Codable {
        case set, retry, requestAccess, setOpenAtLogin, setPaused, setRecordingShortcut, quitTabber, shown
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try SettingsProtocol.checkVersion(container, key: .version)
        switch try container.decode(Kind.self, forKey: .type) {
        case .set:
            try StrictKeys.check(decoder, allowed: Self.keys(.version, .type, .key, .value))
            let key = try container.decode(String.self, forKey: .key)
            guard let preference = SettingsPreference(rawValue: key) else {
                throw DecodingError.dataCorruptedError(forKey: .key, in: container, debugDescription: "Not a Settings key")
            }
            self = .set(preference, try SettingsValue.decode(for: preference, from: container, forKey: .value))
        case .setOpenAtLogin:
            try StrictKeys.check(decoder, allowed: Self.keys(.version, .type, .enabled))
            self = .setOpenAtLogin(try container.decode(Bool.self, forKey: .enabled))
        case .setPaused:
            try StrictKeys.check(decoder, allowed: Self.keys(.version, .type, .paused))
            self = .setPaused(try container.decode(Bool.self, forKey: .paused))
        case .setRecordingShortcut:
            try StrictKeys.check(decoder, allowed: Self.keys(.version, .type, .recording))
            self = .setRecordingShortcut(try container.decode(Bool.self, forKey: .recording))
        case .retry:
            try StrictKeys.check(decoder, allowed: Self.keys(.version, .type))
            self = .retry
        case .requestAccess:
            try StrictKeys.check(decoder, allowed: Self.keys(.version, .type))
            self = .requestAccess
        case .quitTabber:
            try StrictKeys.check(decoder, allowed: Self.keys(.version, .type))
            self = .quitTabber
        case .shown:
            try StrictKeys.check(decoder, allowed: Self.keys(.version, .type))
            self = .shown
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(SettingsProtocol.version, forKey: .version)
        switch self {
        case let .set(preference, value):
            try container.encode(Kind.set, forKey: .type)
            try container.encode(preference.rawValue, forKey: .key)
            try value.encode(to: &container, forKey: .value)
        case .retry:
            try container.encode(Kind.retry, forKey: .type)
        case .requestAccess:
            try container.encode(Kind.requestAccess, forKey: .type)
        case let .setOpenAtLogin(enabled):
            try container.encode(Kind.setOpenAtLogin, forKey: .type)
            try container.encode(enabled, forKey: .enabled)
        case let .setPaused(paused):
            try container.encode(Kind.setPaused, forKey: .type)
            try container.encode(paused, forKey: .paused)
        case let .setRecordingShortcut(recording):
            try container.encode(Kind.setRecordingShortcut, forKey: .type)
            try container.encode(recording, forKey: .recording)
        case .quitTabber:
            try container.encode(Kind.quitTabber, forKey: .type)
        case .shown:
            try container.encode(Kind.shown, forKey: .type)
        }
    }

    private static func keys(_ keys: CodingKeys...) -> Set<String> {
        Set(keys.map(\.rawValue))
    }
}
