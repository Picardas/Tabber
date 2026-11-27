import Testing
@testable import Tabber

/// Frames like the helper's: square, 4 bytes a pixel, rows padded by `padding` bytes.
private func frames(_ sizes: [Int], padding: Int = 0) -> [CalendarIconProtocol.Frame] {
    sizes.map { size in
        let bytesPerRow = size * 4 + padding
        let pixels = (0..<(bytesPerRow * size)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ size) }
        return CalendarIconProtocol.Frame(width: size, height: size, bytesPerRow: bytesPerRow, pixels: pixels)
    }
}

/// Overwrites the little-endian `UInt32` at `offset`.
private func setting(_ value: UInt32, at offset: Int, in bytes: [UInt8]) -> [UInt8] {
    var bytes = bytes
    for index in 0..<4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * UInt32(index))) }
    return bytes
}

@Suite struct CalendarIconFramingTests {
    private let sizes = [1, 2, 3]

    @Test func framesSurviveTheRoundTrip() throws {
        let original = frames(sizes)
        let bytes = try #require(CalendarIconProtocol.encode(original))
        #expect(CalendarIconProtocol.decode(bytes, sizes: sizes) == original)
    }

    @Test func paddedRowsSurviveTheRoundTrip() throws {
        let original = frames(sizes, padding: 12)
        let bytes = try #require(CalendarIconProtocol.encode(original))
        #expect(CalendarIconProtocol.decode(bytes, sizes: sizes) == original)
    }

    @Test func theFiveRealSizesFitTheCap() throws {
        let sizes = CalendarIconProtocol.pixelSizes
        let bytes = try #require(CalendarIconProtocol.encode(frames(sizes)))
        #expect(bytes.count <= CalendarIconProtocol.maxBytes)
        #expect(CalendarIconProtocol.decode(bytes, sizes: sizes)?.map(\.width) == sizes)
    }

    @Test func theHeaderStartsWithTheMagicAndVersion() throws {
        let bytes = try #require(CalendarIconProtocol.encode(frames([1])))
        #expect(Array(bytes[0..<4]) == Array("TCIF".utf8))
        #expect(Array(bytes[4..<12]) == [1, 0, 0, 0, 1, 0, 0, 0])
    }

    @Test func everyTruncationIsRejected() throws {
        let bytes = try #require(CalendarIconProtocol.encode(frames(sizes)))
        for length in 0..<bytes.count {
            #expect(CalendarIconProtocol.decode(Array(bytes[..<length]), sizes: sizes) == nil)
        }
    }

    @Test func extraBytesAreRejected() throws {
        let bytes = try #require(CalendarIconProtocol.encode(frames(sizes)))
        #expect(CalendarIconProtocol.decode(bytes + [0], sizes: sizes) == nil)
    }

    @Test func inputOverTheCapIsRejected() {
        let tooMuch = [UInt8](repeating: 0, count: CalendarIconProtocol.maxBytes + 1)
        #expect(CalendarIconProtocol.decode(tooMuch, sizes: sizes) == nil)
    }

    @Test func aFrameClaimingMoreThanIsThereIsRejected() throws {
        let bytes = try #require(CalendarIconProtocol.encode(frames([1])))
        // The frame's length, after the header and five numbers.
        let lengthOffset = CalendarIconProtocol.headerBytes + 20
        #expect(CalendarIconProtocol.decode(setting(UInt32.max, at: lengthOffset, in: bytes), sizes: [1]) == nil)
    }

    @Test func encodingOverTheCapFails() {
        // Two 512-pixel frames come to 2 MB of pixels, plus the headers.
        #expect(CalendarIconProtocol.encode(frames([512, 512])) == nil)
    }

    @Test func anInconsistentFrameIsNotEncoded() {
        var frame = frames([2])[0]
        frame.pixels.removeLast()
        #expect(CalendarIconProtocol.encode([frame]) == nil)
    }

    @Test func aWrongMagicIsRejected() throws {
        let bytes = try #require(CalendarIconProtocol.encode(frames(sizes)))
        #expect(CalendarIconProtocol.decode(setting(0x4649_4355, at: 0, in: bytes), sizes: sizes) == nil)
    }

    @Test func anotherVersionIsRejected() throws {
        let bytes = try #require(CalendarIconProtocol.encode(frames(sizes)))
        #expect(CalendarIconProtocol.decode(setting(2, at: 4, in: bytes), sizes: sizes) == nil)
    }

    @Test func aCountOtherThanTheSizesAskedIsRejected() throws {
        let bytes = try #require(CalendarIconProtocol.encode(frames(sizes)))
        #expect(CalendarIconProtocol.decode(bytes, sizes: [1, 2]) == nil)
        #expect(CalendarIconProtocol.decode(bytes, sizes: [1, 2, 3, 4]) == nil)
        #expect(CalendarIconProtocol.decode(setting(2, at: 8, in: bytes), sizes: sizes) == nil)
    }

    @Test func aFrameAtAnotherSizeIsRejected() throws {
        let bytes = try #require(CalendarIconProtocol.encode(frames(sizes)))
        #expect(CalendarIconProtocol.decode(bytes, sizes: [1, 3, 2]) == nil)
    }

    @Test func aBytesPerRowMismatchIsRejected() throws {
        let bytes = try #require(CalendarIconProtocol.encode(frames([2])))
        let bytesPerRowOffset = CalendarIconProtocol.headerBytes + 8
        // 2 pixels × 4 bytes is 8: 12 no longer matches the length, and 4 can't hold a row.
        #expect(CalendarIconProtocol.decode(setting(12, at: bytesPerRowOffset, in: bytes), sizes: [2]) == nil)
        #expect(CalendarIconProtocol.decode(setting(4, at: bytesPerRowOffset, in: bytes), sizes: [2]) == nil)
    }

    @Test func otherPixelFormatsAreRejected() throws {
        let bytes = try #require(CalendarIconProtocol.encode(frames([2])))
        let bitsPerPixelOffset = CalendarIconProtocol.headerBytes + 12
        #expect(CalendarIconProtocol.decode(setting(24, at: bitsPerPixelOffset, in: bytes), sizes: [2]) == nil)
        #expect(CalendarIconProtocol.decode(setting(3, at: bitsPerPixelOffset + 4, in: bytes), sizes: [2]) == nil)
    }

    @Test func garbageIsRejected() {
        var generator = SystemRandomNumberGenerator()
        for length in [0, 3, 12, 40, 1000] {
            let garbage = (0..<length).map { _ in UInt8.random(in: 0...255, using: &generator) }
            #expect(CalendarIconProtocol.decode(garbage, sizes: sizes) == nil)
        }
    }
}

@Suite struct CalendarIconArgumentTests {
    @Test func argumentsSurviveTheRoundTrip() throws {
        let arguments = CalendarIconProtocol.arguments(secondsSince1970: 1_795_000_000.5,
                                                       sizes: CalendarIconProtocol.pixelSizes)
        let parsed = try #require(CalendarIconProtocol.parse(arguments: arguments))
        #expect(parsed.secondsSince1970 == 1_795_000_000.5)
        #expect(parsed.sizes == CalendarIconProtocol.pixelSizes)
    }

    @Test func aShellDateParses() {
        #expect(CalendarIconProtocol.parse(arguments: ["1795000000", "16"])?.sizes == [16])
    }

    @Test func badArgumentsAreRefused() {
        #expect(CalendarIconProtocol.parse(arguments: []) == nil)
        #expect(CalendarIconProtocol.parse(arguments: ["1795000000"]) == nil)
        #expect(CalendarIconProtocol.parse(arguments: ["today", "16"]) == nil)
        #expect(CalendarIconProtocol.parse(arguments: ["nan", "16"]) == nil)
        #expect(CalendarIconProtocol.parse(arguments: ["1795000000", "16", "x"]) == nil)
        #expect(CalendarIconProtocol.parse(arguments: ["1795000000", "0"]) == nil)
        #expect(CalendarIconProtocol.parse(arguments: ["1795000000", "4096"]) == nil)
        #expect(CalendarIconProtocol.parse(arguments: ["1795000000"] + Array(repeating: "16", count: 9)) == nil)
    }

    @Test func sizesOverTheCapAreRefused() {
        #expect(CalendarIconProtocol.parse(arguments: ["1795000000", "1024"]) == nil)
    }
}
