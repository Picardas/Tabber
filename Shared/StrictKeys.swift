/// Decoding that refuses what it doesn't know. `JSONDecoder` skips unknown keys by
/// default; the Settings pipe (`SettingsProtocol`) refuses a message with one instead,
/// so neither side acts on something it misread.
nonisolated enum StrictKeys {
    /// Throws unless every key of the object `decoder` holds is in `allowed`.
    static func check(_ decoder: any Decoder, allowed: Set<String>) throws {
        let container = try decoder.container(keyedBy: AnyCodingKey.self)
        guard let unknown = container.allKeys.first(where: { !allowed.contains($0.stringValue) }) else { return }
        throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath + [unknown],
                                                debugDescription: "Unknown key"))
    }

    /// Throws unless every key of the object `decoder` holds is one of `keys`.
    static func check<Key: CodingKey & CaseIterable>(_ decoder: any Decoder, _ keys: Key.Type) throws {
        try check(decoder, allowed: Set(Key.allCases.map(\.stringValue)))
    }
}

/// A coding key for any name, so a decoder can list every key an object has.
nonisolated struct AnyCodingKey: CodingKey, Hashable, Sendable {
    var stringValue: String
    var intValue: Int? { nil }

    init(_ stringValue: String) {
        self.stringValue = stringValue
    }

    init?(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        nil
    }
}
