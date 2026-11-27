/// The app that was in front when Settings was asked to show, which gets activation
/// back when Settings closes. The bundle identifier guards against a reused pid.
nonisolated struct PreviousApp: Equatable, Sendable {
    var pid: Int32
    var bundleIdentifier: String?
}

// MARK: - Coding

nonisolated extension PreviousApp: Codable {
    private enum CodingKeys: String, CodingKey, CaseIterable {
        case pid, bundleIdentifier
    }

    init(from decoder: any Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.self)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pid = try container.decode(Int32.self, forKey: .pid)
        bundleIdentifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        guard pid > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .pid, in: container, debugDescription: "Not a pid")
        }
    }
}
