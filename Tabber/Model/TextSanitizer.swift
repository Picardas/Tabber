import Foundation

/// Makes an app name safe to show on one line and to hand to VoiceOver: any
/// app can name itself anything.
nonisolated enum TextSanitizer {
    static let maximumLength = 100

    /// Control and line-break characters become spaces and runs of spaces
    /// collapse; bidi overrides and isolates (U+202A–202E, U+2066–2069),
    /// zero-width characters and blank-looking fillers are dropped, except the
    /// joiners and direction marks real text needs (U+200C–200F). The result
    /// is capped at `limit` Unicode scalars, not characters: one character can
    /// stack thousands of combining marks. A cut ends on a whole character,
    /// followed by "…". At most 8 × `limit` scalars of the input are read.
    static func line(_ text: String, limit: Int = maximumLength) -> String {
        var scalars = String.UnicodeScalarView()
        var count = 0
        var pendingSpace = false
        var scanned = 0
        for scalar in text.unicodeScalars {
            scanned += 1
            guard scanned <= 8 * limit else {
                return truncated(scalars, before: pendingSpace ? nil : scalar)
            }
            if isSpace(scalar) {
                pendingSpace = count > 0
                continue
            }
            if isDropped(scalar) { continue }
            let needed = pendingSpace ? 2 : 1
            guard count + needed <= limit else {
                return truncated(scalars, before: pendingSpace ? nil : scalar)
            }
            if pendingSpace { scalars.append(" ") }
            scalars.append(scalar)
            count += needed
            pendingSpace = false
        }
        return String(scalars)
    }

    /// `kept` plus "…", without a character that `next` would have continued
    /// or trailing spaces and joiners.
    private static func truncated(_ kept: String.UnicodeScalarView, before next: Unicode.Scalar?) -> String {
        var text = String(kept)
        if let next {
            var extended = kept
            extended.append(next)
            if String(extended).count == text.count, !text.isEmpty {
                text.removeLast()
            }
        }
        var scalars = text.unicodeScalars
        while let last = scalars.last, last == " " || last == "\u{200C}" || last == "\u{200D}" {
            scalars.removeLast()
        }
        return String(scalars) + "…"
    }

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator: true
        default: scalar.properties.isWhitespace
        }
    }

    private static func isDropped(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x200C...0x200F: false
        // Hangul fillers and the blank Braille pattern: letters that render as nothing.
        case 0x115F, 0x1160, 0x3164, 0xFFA0, 0x2800: true
        default: scalar.properties.generalCategory == .format
        }
    }
}
