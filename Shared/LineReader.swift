/// Splits what's read from a pipe into lines, holding a partial line until the rest
/// comes. A line longer than `limit` (without its newline) is an error, so a peer that
/// never sends a newline can't make it grow without end.
nonisolated struct LineReader: Sendable {
    /// A line went past `limit`.
    struct TooLong: Error, Equatable {}

    /// The longest line accepted, without its newline.
    let limit: Int
    /// The bytes after the last newline.
    private var partial: [UInt8] = []

    init(limit: Int = SettingsProtocol.maxLineBytes) {
        self.limit = limit
    }

    /// Adds `bytes` and returns the lines they complete, without their newlines.
    mutating func append(_ bytes: some Collection<UInt8>) throws(TooLong) -> [[UInt8]] {
        var lines: [[UInt8]] = []
        for byte in bytes {
            if byte == SettingsProtocol.newline {
                lines.append(partial)
                partial.removeAll(keepingCapacity: true)
            } else {
                guard partial.count < limit else { throw TooLong() }
                partial.append(byte)
            }
        }
        return lines
    }
}
