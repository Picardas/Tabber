/// Everything Settings shows, as Tabber knows it: sent when Settings connects and after
/// every change (`MessageToSettings.state`). Settings reads no preferences of its own.
nonisolated struct SettingsState: Equatable, Sendable {
    /// Whether ⌘⇥ is Tabber's, and if not, why.
    var shortcut: ShortcutStatus
    /// Whether Tabber has Accessibility access (`AXIsProcessTrusted`).
    var isTrusted: Bool
    /// Whether that access looks stale: granted, but macOS refuses Tabber's calls, as after
    /// installing a newly signed copy (`AccessibilityHealth.isStale`).
    var accessibilityStale: Bool
    /// Whether Accessibility has been asked for once (`PrefKey.accessRequested`), so macOS
    /// won't show its alert again.
    var accessRequested: Bool
    /// *Open at login*.
    var openAtLogin: LoginItemStatus
    var preferences: SettingsPreferences
    var capabilities: SettingsCapabilities
    /// How many lines Tabber has read from this Settings so far, valid or not, each
    /// applied before this state was taken. Settings counts what it sends, so it can
    /// tell the state that answers a message from one sent before it.
    var received: Int
}

// MARK: - Coding

nonisolated extension SettingsState: Codable {
    private enum CodingKeys: String, CodingKey, CaseIterable {
        case shortcut, isTrusted, accessibilityStale, accessRequested, openAtLogin, preferences, capabilities, received
    }

    init(from decoder: any Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.self)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        shortcut = try container.decode(ShortcutStatus.self, forKey: .shortcut)
        isTrusted = try container.decode(Bool.self, forKey: .isTrusted)
        accessibilityStale = try container.decode(Bool.self, forKey: .accessibilityStale)
        accessRequested = try container.decode(Bool.self, forKey: .accessRequested)
        openAtLogin = try container.decode(LoginItemStatus.self, forKey: .openAtLogin)
        preferences = try container.decode(SettingsPreferences.self, forKey: .preferences)
        capabilities = try container.decode(SettingsCapabilities.self, forKey: .capabilities)
        received = try container.decode(Int.self, forKey: .received)
        guard received >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: .received, in: container, debugDescription: "Negative")
        }
    }
}
