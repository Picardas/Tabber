/// What TabberCalendarIcon writes on stdout and Tabber reads back: Calendar's
/// dated icon, drawn at each pixel size asked, as raw RGBA frames. Built into
/// both, plain Swift, so the framing is tested without either process.
///
/// The helper is run as `TabberCalendarIcon <seconds since 1970> <pixel sizes…>`.
/// On success it writes, all numbers little-endian `UInt32`:
///
///     magic "TCIF", version, frame count
///     per frame: width, height, bytesPerRow, bitsPerPixel, samplesPerPixel, length, pixels
///
/// Each frame is what an `NSBitmapImageRep` (device RGB, 8 bits per sample,
/// 4 samples with alpha, meshed, premultiplied) holds after drawing the icon
/// at that size, row by row from the top. Anything else exits non-zero with
/// nothing on stdout.
nonisolated enum CalendarIconProtocol {
    /// The pixel sizes Tabber asks for: the panel's icons run from 16 pt to 128 pt, at 1× and 2×.
    static let pixelSizes = [16, 32, 64, 128, 256]
    /// The size of the image the frames make up, in points, as the original icon's.
    static let pointSize = 32
    /// "TCIF": Tabber Calendar Icon Frames.
    static let magic: UInt32 = 0x4649_4354
    static let version: UInt32 = 1
    /// The most either side writes or reads; the five sizes above come to about 350 KB.
    static let maxBytes = 2 * 1024 * 1024
    static let bitsPerSample = 8
    static let samplesPerPixel = 4
    static let bitsPerPixel = bitsPerSample * samplesPerPixel
    /// The header's three numbers.
    static let headerBytes = 12
    /// Each frame's six numbers before its pixels.
    static let frameHeaderBytes = 24
    /// The largest pixel size the helper draws.
    static let maxPixelSize = 1024
    /// How long Tabber waits for the helper's frames and exit before killing it.
    static let timeout: Duration = .seconds(5)
    /// The helper's own limit (`alarm`), so it can't outlive a Tabber that quit while waiting
    /// for it. Longer than `timeout`, so while Tabber waits it's always Tabber that ends it.
    static let lifetime: Duration = .seconds(10)

    /// One size's pixels.
    struct Frame: Equatable, Sendable {
        var width: Int
        var height: Int
        var bytesPerRow: Int
        var pixels: [UInt8]
    }

    // MARK: - Writing

    /// The frames framed for stdout, or nil if any frame is inconsistent (its
    /// pixel count isn't `bytesPerRow × height`, or a row can't hold its width)
    /// or the whole would be over `maxBytes`.
    static func encode(_ frames: [Frame]) -> [UInt8]? {
        var total = headerBytes
        for frame in frames {
            guard isConsistent(width: frame.width, height: frame.height, bytesPerRow: frame.bytesPerRow,
                               length: frame.pixels.count)
            else { return nil }
            total += frameHeaderBytes + frame.pixels.count
            guard total <= maxBytes else { return nil }
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(total)
        append(magic, to: &bytes)
        append(version, to: &bytes)
        append(UInt32(frames.count), to: &bytes)
        for frame in frames {
            for value in [frame.width, frame.height, frame.bytesPerRow, bitsPerPixel, samplesPerPixel,
                          frame.pixels.count] {
                append(UInt32(value), to: &bytes)
            }
            bytes.append(contentsOf: frame.pixels)
        }
        return bytes
    }

    // MARK: - Reading

    /// The frames in `bytes`, one per size in `sizes` and in that order, or nil
    /// unless everything checks out: the cap, magic, version and count; each
    /// frame square at the size asked, 32 bits in 4 samples, rows that hold the
    /// width, `bytesPerRow × height == length`, and no bytes missing or left over.
    static func decode(_ bytes: [UInt8], sizes: [Int]) -> [Frame]? {
        guard bytes.count <= maxBytes, bytes.count >= headerBytes,
              number(in: bytes, at: 0) == magic,
              number(in: bytes, at: 4) == version,
              number(in: bytes, at: 8) == UInt32(clamping: sizes.count)
        else { return nil }
        var offset = headerBytes
        var frames: [Frame] = []
        frames.reserveCapacity(sizes.count)
        for size in sizes {
            guard size > 0, size <= maxPixelSize, bytes.count - offset >= frameHeaderBytes else { return nil }
            let header = (0..<6).map { Int(number(in: bytes, at: offset + 4 * $0)) }
            let (width, height, bytesPerRow, length) = (header[0], header[1], header[2], header[5])
            offset += frameHeaderBytes
            guard width == size, height == size,
                  header[3] == bitsPerPixel, header[4] == samplesPerPixel,
                  isConsistent(width: width, height: height, bytesPerRow: bytesPerRow, length: length),
                  bytes.count - offset >= length
            else { return nil }
            frames.append(Frame(width: width, height: height, bytesPerRow: bytesPerRow,
                                pixels: Array(bytes[offset..<(offset + length)])))
            offset += length
        }
        return offset == bytes.count ? frames : nil
    }

    // MARK: - Arguments

    /// The helper's arguments for drawing the icon for `date` (seconds since 1970) at `sizes`.
    static func arguments(secondsSince1970: Double, sizes: [Int]) -> [String] {
        [String(secondsSince1970)] + sizes.map(String.init)
    }

    /// The date and sizes in the helper's arguments (without the program's path),
    /// or nil unless there's a finite date and 1 to 8 sizes, each 1 to `maxPixelSize`,
    /// that fit in `maxBytes`.
    static func parse(arguments: [String]) -> (secondsSince1970: Double, sizes: [Int])? {
        guard let first = arguments.first, let seconds = Double(first), seconds.isFinite else { return nil }
        let sizes = arguments.dropFirst().compactMap { Int($0) }
        guard sizes.count == arguments.count - 1, (1...8).contains(sizes.count),
              sizes.allSatisfy({ (1...maxPixelSize).contains($0) })
        else { return nil }
        let total = sizes.reduce(headerBytes) { $0 + frameHeaderBytes + $1 * $1 * samplesPerPixel }
        return total <= maxBytes ? (seconds, sizes) : nil
    }

    // MARK: - Private

    private static func isConsistent(width: Int, height: Int, bytesPerRow: Int, length: Int) -> Bool {
        guard width > 0, height > 0, width <= maxPixelSize, height <= maxPixelSize,
              bytesPerRow >= width * samplesPerPixel, bytesPerRow <= maxBytes
        else { return false }
        let (product, overflow) = bytesPerRow.multipliedReportingOverflow(by: height)
        return !overflow && product == length
    }

    private static func append(_ value: UInt32, to bytes: inout [UInt8]) {
        withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
    }

    /// The little-endian `UInt32` at `offset`; the caller checks there are 4 bytes.
    private static func number(in bytes: [UInt8], at offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[offset + $1]) << (8 * UInt32($1)) }
    }
}
