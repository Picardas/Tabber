import Foundation

/// The 20-byte remote token Accessibility's private `_AXUIElementCreateWithRemoteToken` takes:
/// an element of another process named by its pid and
/// the process's own element ID, so its windows on other desktops and in full screen, which
/// AXWindows doesn't list, can be reached. Little-endian, built with appends: the element ID
/// sits at offset 12, unaligned for a UInt64.
///
/// | Offset | Size | Value |
/// |---|---|---|
/// | 0 | 4 | pid |
/// | 4 | 4 | 0 |
/// | 8 | 4 | 0x636f636f ("coco") |
/// | 12 | 8 | element ID |
nonisolated enum AXRemoteToken {
    static let length = 20
    static let magic: UInt32 = 0x636f_636f

    static func make(pid: pid_t, element: UInt64) -> Data {
        var data = Data(capacity: length)
        append(&data, UInt32(bitPattern: pid))
        append(&data, UInt32(0))
        append(&data, magic)
        append(&data, element)
        return data
    }

    private static func append<Value: FixedWidthInteger>(_ data: inout Data, _ value: Value) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
}
