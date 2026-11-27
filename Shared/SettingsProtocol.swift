import Foundation

/// The pipe between Tabber and Tabber Settings, its on-demand Settings app
/// (`Contents/Helpers/Tabber Settings`, a bare executable). Built into both.
///
/// Tabber starts Settings as its child and keeps the other ends of the child's stdin
/// and stdout. Each message is one line of JSON (`MessageToSettings` down stdin,
/// `MessageToTabber` up stdout), at most `maxLineBytes` long, carrying `version`. A
/// line that doesn't decode, has a key it shouldn't, names a type or preference not
/// listed, or carries another version is refused; a longer line ends the connection.
/// EOF on stdin means Tabber is gone, and Settings quits; EOF on stdout means Settings
/// has closed.
nonisolated enum SettingsProtocol {
    /// Carried by every message; a message with another is refused.
    static let version = 1
    /// The longest line either side writes or reads, without its newline. A state is about 600 bytes.
    static let maxLineBytes = 64 * 1024
    /// Ends each message. JSON escapes it inside strings, so it can't appear in one.
    static let newline: UInt8 = 0x0A
    /// Settings' executable in Tabber's bundle. A bare executable with its Info.plist embedded, not a
    /// bundle: Launch Services registers any app bundle when it's launched (`.app` or `.helper`), and
    /// never a bare executable. Opened alone it quits cleanly (no pipe from Tabber). Its strings and
    /// icon come from Tabber's bundle.
    static let executablePath = "Contents/Helpers/Tabber Settings"
    /// Settings' bundle identifier (its embedded Info.plist's): Tabber's with this suffix, in every build.
    static let bundleIdentifierSuffix = ".Settings"

    /// `message` as one line, newline included, or nil if it doesn't encode within `maxLineBytes`.
    static func line(_ message: some Encodable) -> [UInt8]? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(message), data.count <= maxLineBytes, !data.contains(newline) else {
            return nil
        }
        return Array(data) + [newline]
    }

    /// The message in `line` (without its newline). Throws unless it's within
    /// `maxLineBytes` and decodes strictly (see the type's coding).
    static func decode<Message: Decodable>(_ type: Message.Type, line: some Collection<UInt8>) throws -> Message {
        guard line.count <= maxLineBytes else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Line too long"))
        }
        return try JSONDecoder().decode(type, from: Data(line))
    }

    /// Why a line was refused, safe to log publicly: the kind of error and where in the
    /// message it was (the coding path's key names, cleaned and capped), never a value or
    /// the decoder's description, which can quote the line.
    static func refusal(_ error: any Error) -> String {
        guard let error = error as? DecodingError else { return "notDecoded" }
        let (kind, path): (String, [any CodingKey]) = switch error {
        case let .typeMismatch(_, context): ("typeMismatch", context.codingPath)
        case let .valueNotFound(_, context): ("valueNotFound", context.codingPath)
        case let .keyNotFound(key, context): ("keyNotFound", context.codingPath + [key])
        case let .dataCorrupted(context): ("dataCorrupted", context.codingPath)
        @unknown default: ("decodingError", [])
        }
        return path.isEmpty ? kind : "\(kind) at \(refusalPath(path))"
    }

    /// Longest key name, and most keys, in a refusal's path; a name comes from the line.
    private static let refusalKeyLength = 40
    private static let refusalPathKeys = 6

    /// The path's key names joined by dots, an index as `[n]`; any character outside
    /// letters, digits, `.`, `_` and `-` as `?`.
    private static func refusalPath(_ path: [any CodingKey]) -> String {
        let keys = path.suffix(refusalPathKeys).map { key -> String in
            if let index = key.intValue { return "[\(index)]" }
            let cleaned = key.stringValue.prefix(refusalKeyLength).map { character -> Character in
                character.isASCII && (character.isLetter || character.isNumber || "._-".contains(character))
                    ? character : "?"
            }
            return String(cleaned) + (key.stringValue.count > refusalKeyLength ? "…" : "")
        }
        return (path.count > refusalPathKeys ? "…." : "") + keys.joined(separator: ".")
    }

    /// Throws unless `key` holds this version.
    static func checkVersion<Key: CodingKey>(_ container: KeyedDecodingContainer<Key>, key: Key) throws {
        guard try container.decode(Int.self, forKey: key) == version else {
            throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Another version")
        }
    }
}
