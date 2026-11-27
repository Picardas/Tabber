/// What Tabber tells Settings, one per line on Settings' stdin (`SettingsProtocol`).
nonisolated enum MessageToSettings: Equatable, Sendable {
    /// Everything Settings shows: sent when it connects and after every change.
    case state(SettingsState)
    /// Bring the window forward (opening it the first time), on the current desktop.
    /// `previousApp` is the app in front, which gets activation back when Settings
    /// closes; nil keeps the one Settings already has.
    case show(previousApp: PreviousApp?)
}

// MARK: - Coding

/// `{"version": 1, "type": "state", "state": {…}}` or `{"version": 1, "type": "show", "previousApp": {…}}`.
nonisolated extension MessageToSettings: Codable {
    private enum CodingKeys: String, CodingKey, CaseIterable {
        case version, type, state, previousApp
    }

    private enum Kind: String, Codable {
        case state, show
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try SettingsProtocol.checkVersion(container, key: .version)
        switch try container.decode(Kind.self, forKey: .type) {
        case .state:
            try StrictKeys.check(decoder, allowed: Self.keys(.version, .type, .state))
            self = .state(try container.decode(SettingsState.self, forKey: .state))
        case .show:
            try StrictKeys.check(decoder, allowed: Self.keys(.version, .type, .previousApp))
            self = .show(previousApp: try container.decodeIfPresent(PreviousApp.self, forKey: .previousApp))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(SettingsProtocol.version, forKey: .version)
        switch self {
        case let .state(state):
            try container.encode(Kind.state, forKey: .type)
            try container.encode(state, forKey: .state)
        case let .show(previousApp):
            try container.encode(Kind.show, forKey: .type)
            try container.encodeIfPresent(previousApp, forKey: .previousApp)
        }
    }

    private static func keys(_ keys: CodingKeys...) -> Set<String> {
        Set(keys.map(\.rawValue))
    }
}
