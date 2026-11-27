import Testing
@testable import Tabber

@Suite struct TextSanitizerTests {
    @Test(arguments: [
        ("Safari", "Safari"),
        ("  Visual\tStudio \n Code  ", "Visual Studio Code"),
        ("Line\r\nBreak\u{2028}Para\u{2029}End", "Line Break Para End"),
        ("No\u{00A0}Break\u{3000}Wide", "No Break Wide"),
        ("Evil\u{202E}ppA\u{202C}", "EvilppA"),
        ("Iso\u{2066}late\u{2069}", "Isolate"),
        ("Zero\u{200B}Width\u{FEFF}", "ZeroWidth"),
        ("Bell\u{07}Null\u{00}", "Bell Null"),
        ("\u{3164}\u{115F}\u{1160}\u{FFA0}\u{2800}", ""),
        ("Filler\u{3164}Name", "FillerName"),
        ("", ""),
        ("   \n\t ", ""),
    ])
    func cleansToOneLine(text: String, expected: String) {
        #expect(TextSanitizer.line(text) == expected)
    }

    @Test func joinersAndDirectionMarksAreKept() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        #expect(TextSanitizer.line(family) == family)
        #expect(TextSanitizer.line("\u{05E9}\u{200F}1") == "\u{05E9}\u{200F}1")
        #expect(TextSanitizer.line("a\u{200C}b") == "a\u{200C}b")
    }

    @Test func aNameAtTheLimitIsKept() {
        let name = String(repeating: "a", count: TextSanitizer.maximumLength)
        #expect(TextSanitizer.line(name) == name)
        #expect(TextSanitizer.line(name + "   ") == name)
    }

    @Test func aLongNameIsCappedWithAnEllipsis() {
        let line = TextSanitizer.line(String(repeating: "a", count: 300))
        #expect(line == String(repeating: "a", count: TextSanitizer.maximumLength) + "…")
    }

    @Test func aSpaceIsNeverLeftBeforeTheEllipsis() {
        let text = String(repeating: "a", count: TextSanitizer.maximumLength - 1) + " b"
        #expect(TextSanitizer.line(text) == String(repeating: "a", count: TextSanitizer.maximumLength - 1) + "…")
    }

    @Test func leadingSpacesAndDroppedCharactersDontUseUpTheCap() {
        let filler = String(repeating: " ", count: 300) + String(repeating: "\u{200B}", count: 300)
        #expect(TextSanitizer.line(filler + "Mail") == "Mail")
    }

    @Test func atMostEightTimesTheLimitIsRead() {
        let filler = String(repeating: "\u{200B}", count: 8 * TextSanitizer.maximumLength)
        #expect(TextSanitizer.line("Mail" + filler + "Later") == "Mail…")
        #expect(TextSanitizer.line(filler + "Mail") == "…")
        #expect(TextSanitizer.line(String(filler.dropLast(4)) + "Mail") == "Mail")
    }

    @Test func heavyCombiningMarksAreCutBeforeTheWholeCharacter() {
        let line = TextSanitizer.line("Mail" + String(repeating: "\u{0301}", count: 5000))
        #expect(line == "Mai…")
        let zalgo = String(repeating: "a" + String(repeating: "\u{0301}", count: 1000), count: 50)
        #expect(TextSanitizer.line(zalgo) == "…")
    }

    @Test func aCutNeverSplitsAnEmojiSequence() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        for limit in 1...9 {
            let line = TextSanitizer.line(family + family, limit: limit)
            #expect(line.hasSuffix("…"))
            let kept = line.dropLast()
            #expect(kept.allSatisfy { $0 == Character(family) }, "limit \(limit): \(line.unicodeScalars.map(\.value))")
            #expect(kept.unicodeScalars.last != "\u{200D}")
        }
        #expect(TextSanitizer.line(family + family, limit: 10) == family + family)
    }

    @Test func aCutNeverSplitsAFlag() {
        let flags = "\u{1F1EB}\u{1F1F7}\u{1F1E9}\u{1F1EA}"
        #expect(TextSanitizer.line(flags, limit: 3) == "\u{1F1EB}\u{1F1F7}…")
        #expect(TextSanitizer.line(flags, limit: 1) == "…")
    }

    @Test func aCutDropsTrailingSpacesAndJoiners() {
        #expect(TextSanitizer.line("abc\u{200D}\u{200C}def", limit: 5) == "abc…")
        #expect(TextSanitizer.line("abc  def", limit: 4) == "abc…")
    }

    @Test(arguments: [1, 5, 20])
    func aCustomLimitIsHonored(limit: Int) {
        let line = TextSanitizer.line("abcdefghijklmnopqrstuvwxyz", limit: limit)
        #expect(line.unicodeScalars.count == limit + 1)
        #expect(line.hasSuffix("…"))
    }
}
