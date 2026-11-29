/// Whether Tabber has ⌘⇥, and if not, why: what Settings tells the user.
nonisolated enum ShortcutStatus: Equatable, Sendable {
    /// Before the first attempt to take ⌘⇥ has a result: nothing to say yet.
    case starting
    case owned
    /// Turning the system switcher off failed, or something turned it back on and kept it.
    case takenElsewhere
    /// `switcher.disableTakeover`: `-switcher.disableTakeover YES` for one launch, or stored in
    /// Tabber's preferences with Tabber quit.
    case switchedOff
    /// The system hot-key numbers for ⌘⇥ were checked only on these macOS versions.
    case untested(major: Int)
    /// Tabber stopped unexpectedly this many times within 10 minutes (`LaunchGuard.window`).
    case safeMode(crashes: Int)
    /// TabberGuard, which gives ⌘⇥ back if Tabber crashes, didn't start, so ⌘⇥ was
    /// left to the system switcher. Tried again a few times (`UnprotectedRetry`).
    case unprotected
    /// Giving ⌘⇥ back to the system switcher (TabberGuard lost for good, or Pause) failed:
    /// turning it back on returned an error. So Tabber keeps answering ⌘⇥, without TabberGuard,
    /// and tries again (`HandBack`, `HandBackRetry`); Try Again tries now. `pausing`: the hand-back
    /// is the user's Pause (ending `.switchedOff`), not a give-back.
    case restoreFailed(pausing: Bool)

    /// Whether the user's latest choice is Pause (Settings' Pause switching, the menu bar's Resume
    /// Tabber): paused, or a Pause still handing ⌘⇥ back.
    var isPaused: Bool {
        switch self {
        case .switchedOff: true
        case let .restoreFailed(pausing): pausing
        case .starting, .owned, .takenElsewhere, .untested, .safeMode, .unprotected: false
        }
    }

    /// Whether Settings offers a button: try again, or (switched off) turn it back on.
    var canRetry: Bool {
        switch self {
        case .takenElsewhere, .safeMode, .switchedOff, .unprotected, .restoreFailed: true
        case .starting, .owned, .untested: false
        }
    }

    /// Whether Settings shows a message about ⌘⇥ (why it isn't Tabber's).
    var hasMessage: Bool {
        switch self {
        case .starting, .owned: false
        case .takenElsewhere, .switchedOff, .untested, .safeMode, .unprotected, .restoreFailed: true
        }
    }
}

// MARK: - Coding

/// On the Settings pipe: `{"case": "safeMode", "crashes": 2}`, `{"case": "untested", "major": 28}`,
/// `{"case": "restoreFailed", "pausing": true}`, or just the case for the rest. A key the case doesn't have is refused.
nonisolated extension ShortcutStatus: Codable {
    private enum CodingKeys: String, CodingKey, CaseIterable {
        case kind = "case"
        case crashes
        case major
        case pausing
    }

    private enum Kind: String, Codable {
        case starting, owned, takenElsewhere, switchedOff, untested, safeMode, unprotected, restoreFailed
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .untested:
            try StrictKeys.check(decoder, allowed: [CodingKeys.kind.rawValue, CodingKeys.major.rawValue])
            self = .untested(major: try Self.count(container, .major))
        case .safeMode:
            try StrictKeys.check(decoder, allowed: [CodingKeys.kind.rawValue, CodingKeys.crashes.rawValue])
            self = .safeMode(crashes: try Self.count(container, .crashes))
        case .restoreFailed:
            try StrictKeys.check(decoder, allowed: [CodingKeys.kind.rawValue, CodingKeys.pausing.rawValue])
            self = .restoreFailed(pausing: try container.decode(Bool.self, forKey: .pausing))
        case .starting, .owned, .takenElsewhere, .switchedOff, .unprotected:
            try StrictKeys.check(decoder, allowed: [CodingKeys.kind.rawValue])
            switch kind {
            case .owned: self = .owned
            case .takenElsewhere: self = .takenElsewhere
            case .switchedOff: self = .switchedOff
            case .unprotected: self = .unprotected
            default: self = .starting
            }
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .starting: try container.encode(Kind.starting, forKey: .kind)
        case .owned: try container.encode(Kind.owned, forKey: .kind)
        case .takenElsewhere: try container.encode(Kind.takenElsewhere, forKey: .kind)
        case .switchedOff: try container.encode(Kind.switchedOff, forKey: .kind)
        case .unprotected: try container.encode(Kind.unprotected, forKey: .kind)
        case let .restoreFailed(pausing):
            try container.encode(Kind.restoreFailed, forKey: .kind)
            try container.encode(pausing, forKey: .pausing)
        case let .untested(major):
            try container.encode(Kind.untested, forKey: .kind)
            try container.encode(major, forKey: .major)
        case let .safeMode(crashes):
            try container.encode(Kind.safeMode, forKey: .kind)
            try container.encode(crashes, forKey: .crashes)
        }
    }

    /// A count or version number: never negative.
    private static func count(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) throws -> Int {
        let value = try container.decode(Int.self, forKey: key)
        guard value >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Negative")
        }
        return value
    }
}
