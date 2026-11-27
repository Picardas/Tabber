import CoreFoundation
import CoreGraphics
import Foundation

/// One batched read of window tags: a query for a list of window IDs, then an iterator over its
/// result giving each window's ID and tags (SkyLight's `SLSWindowQueryWindows` and its iterator;
/// resolved in `WindowTags+SkyLight.swift`). The calls are
/// injected, so the read path (its type checks, its releases and its deadline) runs in the unit
/// tests with fakes.
///
/// Measured on macOS 27.2.1: per-window `SLSGetWindowTags` returns 0 for other apps without
/// Screen Recording, whereas this batched query is unfiltered. The iterator returns windows in
/// requested order, omitting missing IDs; both result and iterator are caller-owned (+1 retain).
nonisolated extension WindowTags {
    /// What one batched read gave.
    struct Batch: Sendable, Equatable {
        enum Status: String, Sendable {
            /// The iterator ran to its end.
            case read
            /// The deadline passed first: what was read is thrown away.
            case late
            /// No result, an unexpected type, or an iterator that ran past the windows asked for.
            case failed
            /// A call isn't there on this macOS.
            case missingSymbol
        }

        var status: Status
        /// Each window's tags, for the windows asked for that the iterator gave.
        var tags: [CGWindowID: UInt64] = [:]
        /// What failed, for the log: a result's type by the name seen, never a window.
        var note: String?
    }

    /// The Core Foundation type names of the query's result and its iterator (27.2.1).
    static let resultTypeName = "SLSWindowQueryResult"
    static let iteratorTypeName = "SLSWindowIterator"

    /// The batched read's calls. Both results are taken as any CF type and checked by their type's
    /// name (`typeName`) before use: `dlsym` finding a symbol doesn't prove its signature.
    struct BatchCalls: Sendable {
        /// `SLSWindowQueryWindows` on the connection: the windows (CFNumbers) and their count.
        var query: @Sendable (_ windows: CFArray, _ count: Int32) -> Unmanaged<CFTypeRef>?
        /// `SLSWindowQueryResultCopyWindows`: an iterator over the result.
        var copyWindows: @Sendable (CFTypeRef) -> Unmanaged<CFTypeRef>?
        /// `SLSWindowIteratorAdvance`: false at the end.
        var advance: @Sendable (CFTypeRef) -> Bool
        /// `SLSWindowIteratorGetWindowID`.
        var windowID: @Sendable (CFTypeRef) -> UInt32
        /// `SLSWindowIteratorGetTags`.
        var tags: @Sendable (CFTypeRef) -> UInt64
        /// The object's Core Foundation type name (`CFCopyTypeIDDescription`).
        var typeName: @Sendable (CFTypeRef) -> String
    }

    /// The tags of `ids` in one query, given up once `deadline` passes. Read-only. The result
    /// and the iterator are taken retained, so they're released on every path out.
    static func batchRead(_ ids: [CGWindowID], deadline: ContinuousClock.Instant, calls: BatchCalls) -> Batch {
        guard !ids.isEmpty else { return Batch(status: .read) }
        guard ContinuousClock.now < deadline else { return Batch(status: .late) }
        let numbers = ids.map { NSNumber(value: $0) } as CFArray
        guard let result = calls.query(numbers, Int32(ids.count))?.takeRetainedValue() else {
            return Batch(status: .failed)
        }
        if let mismatch = mismatch(result, expected: resultTypeName, calls) { return mismatch }
        guard let iterator = calls.copyWindows(result)?.takeRetainedValue() else { return Batch(status: .failed) }
        if let mismatch = mismatch(iterator, expected: iteratorTypeName, calls) { return mismatch }
        let asked = Set(ids)
        var tags: [CGWindowID: UInt64] = [:]
        var steps = 0
        while calls.advance(iterator) {
            steps += 1
            // It gives each window asked for at most once; more, or one twice, isn't the iterator measured.
            guard steps <= ids.count else { return Batch(status: .failed, note: "the iterator ran past the windows asked for") }
            guard ContinuousClock.now < deadline else { return Batch(status: .late) }
            let id = calls.windowID(iterator)
            guard asked.contains(id) else { continue }
            guard tags[id] == nil else { return Batch(status: .failed, note: "the iterator gave a window twice") }
            tags[id] = calls.tags(iterator)
        }
        return Batch(status: .read, tags: tags)
    }

    /// A failed read naming the type seen, if `object` isn't of the type `expected`.
    private static func mismatch(_ object: CFTypeRef, expected: String, _ calls: BatchCalls) -> Batch? {
        let seen = calls.typeName(object)
        return seen == expected ? nil : Batch(status: .failed, note: "expected a \(expected), got a \(seen)")
    }
}
