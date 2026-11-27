import Testing
@testable import Tabber

@Suite struct LineReaderTests {
    @Test func linesComeOutWhole() throws {
        var reader = LineReader(limit: 16)
        let first = try reader.append(Array("ab".utf8))
        let second = try reader.append(Array("c\nde\n\nf".utf8))
        let third = try reader.append(Array("g\n".utf8))
        #expect(first == [])
        #expect(second == [Array("abc".utf8), Array("de".utf8), []])
        #expect(third == [Array("fg".utf8)])
    }

    @Test func aLineAtTheLimitIsAccepted() throws {
        var reader = LineReader(limit: 4)
        let lines = try reader.append(Array("abcd\n".utf8))
        #expect(lines == [Array("abcd".utf8)])
    }

    @Test func aLineOverTheLimitIsAnError() {
        var reader = LineReader(limit: 4)
        #expect(throws: LineReader.TooLong.self) { try reader.append(Array("abcde\n".utf8)) }
        var slow = LineReader(limit: 4)
        #expect(throws: LineReader.TooLong.self) {
            for byte in Array("abcde".utf8) { _ = try slow.append([byte]) }
        }
    }

    @Test func theDefaultLimitIsTheProtocols() {
        #expect(LineReader().limit == SettingsProtocol.maxLineBytes)
    }
}
