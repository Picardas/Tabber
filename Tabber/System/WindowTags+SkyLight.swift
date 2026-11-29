import CoreFoundation
import CoreGraphics
import Darwin
import Foundation

/// The window server's tags through SkyLight's batched window query (`SLSWindowQueryWindows`,
/// `SLSWindowQueryResultCopyWindows`, `SLSWindowIteratorAdvance`, `SLSWindowIteratorGetWindowID`
/// and `SLSWindowIteratorGetTags`), for `WindowSpaces`'
/// second stage. Read-only: it never sets a tag, and never orders, moves or raises a window.
///
/// Guards, in order (`PrivateAPIGate.order`): the kill switch `switcher.disableWindowTags`, checked
/// at each read; then macOS majors outside `WindowTagsGate`, which aren't tried; then the symbols,
/// looked up once at run time and only past those two, any missing one turning the tags off. The
/// query's result and the iterator are type-checked by their Core Foundation type's name before use (a mismatch is logged with the name seen), and both are released
/// (`WindowTags.batchRead`).
nonisolated extension WindowTags {
    /// The batched read's calls, looked up once; nil when any is missing on this macOS.
    private struct Symbols: Sendable {
        typealias QueryWindows = @convention(c) (Int32, CFArray, Int32) -> Unmanaged<CFTypeRef>?
        typealias CopyWindows = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
        typealias Advance = @convention(c) (CFTypeRef) -> Bool
        typealias GetWindowID = @convention(c) (CFTypeRef) -> UInt32
        typealias GetTags = @convention(c) (CFTypeRef) -> UInt64

        let queryWindows: QueryWindows
        let copyWindows: CopyWindows
        let advance: Advance
        let windowID: GetWindowID
        let tags: GetTags

        static let shared: Symbols? = {
            // Already loaded by CoreGraphics; opened by path so the lookup doesn't depend on that.
            let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
                ?? UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
            func symbol<T>(_ name: String, as type: T.Type) -> T? {
                dlsym(handle, name).map { unsafeBitCast($0, to: type) }
            }
            guard let query = symbol("SLSWindowQueryWindows", as: QueryWindows.self),
                  let copy = symbol("SLSWindowQueryResultCopyWindows", as: CopyWindows.self),
                  let advance = symbol("SLSWindowIteratorAdvance", as: Advance.self),
                  let windowID = symbol("SLSWindowIteratorGetWindowID", as: GetWindowID.self),
                  let tags = symbol("SLSWindowIteratorGetTags", as: GetTags.self)
            else { return nil }
            return Symbols(queryWindows: query, copyWindows: copy, advance: advance, windowID: windowID, tags: tags)
        }()
    }

    /// The kill switch, the gate and the symbols, now (`WindowTagsGate.status`).
    static func gateStatus(store: any KeyValueStore = UserDefaults.standard) -> WindowTagsGate.Status {
        WindowTagsGate.status(osMajor: MacOS.major,
                              isDisabled: store.storedBool(forKey: PrefKey.disableWindowTags),
                              hasSymbol: Symbols.shared != nil)
    }

    /// The kill switch, the gate and the symbols, now (`WindowTagsGate.status`).
    static var gateStatus: WindowTagsGate.Status {
        gateStatus()
    }

    /// Whether window tags can be read now (`gateStatus == .available`).
    static func isAvailable(store: any KeyValueStore = UserDefaults.standard) -> Bool {
        gateStatus(store: store) == .available
    }

    static var isAvailable: Bool {
        isAvailable()
    }

    /// The tags of `ids` on `connection` (`SLSMainConnectionID`), in one query.
    static func read(_ ids: [CGWindowID], deadline: ContinuousClock.Instant, connection: Int32) -> Batch {
        guard let symbols = Symbols.shared else { return Batch(status: .missingSymbol) }
        guard connection != 0 else { return Batch(status: .failed) }
        let calls = BatchCalls(
            query: { symbols.queryWindows(connection, $0, $1) },
            copyWindows: { symbols.copyWindows($0) },
            advance: { symbols.advance($0) },
            windowID: { symbols.windowID($0) },
            tags: { symbols.tags($0) },
            typeName: { (CFCopyTypeIDDescription(CFGetTypeID($0)) as String?) ?? "type without a name" })
        return batchRead(ids, deadline: deadline, calls: calls)
    }
}
