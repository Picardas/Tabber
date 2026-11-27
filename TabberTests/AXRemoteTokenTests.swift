import Foundation
import Testing
@testable import Tabber

@Suite struct AXRemoteTokenTests {
    @Test func theTokenIsTwentyLittleEndianBytes() {
        let token = AXRemoteToken.make(pid: 0x0102_0304, element: 0x1122_3344_5566_7788)
        #expect(token.count == AXRemoteToken.length)
        #expect(Array(token) == [0x04, 0x03, 0x02, 0x01,
                                 0, 0, 0, 0,
                                 0x6f, 0x63, 0x6f, 0x63,
                                 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11])
    }

    // "coco" as a 32-bit value, so "ococ" in little-endian memory.
    @Test func theMagicIsCocoAsAValue() {
        let token = AXRemoteToken.make(pid: 1, element: 0)
        #expect(String(decoding: token[8..<12], as: UTF8.self) == "ococ")
        #expect(AXRemoteToken.magic == 0x636f_636f)
    }

    @Test func theElementIDIsReadBackUnaligned() {
        let token = AXRemoteToken.make(pid: 77, element: 65_535)
        var element: UInt64 = 0
        withUnsafeMutableBytes(of: &element) { $0.copyBytes(from: token[12..<20]) }
        #expect(UInt64(littleEndian: element) == 65_535)
        var pid: Int32 = 0
        withUnsafeMutableBytes(of: &pid) { $0.copyBytes(from: token[0..<4]) }
        #expect(Int32(littleEndian: pid) == 77)
    }
}
