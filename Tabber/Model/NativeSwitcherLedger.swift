import Foundation

/// Bookkeeping for turning the system ⌘⇥ switcher off and back on.
///
/// The off state outlives Tabber for the whole login session, so a marker is
/// saved before disabling and outlives a crash. Any marker, whatever its value,
/// means "turn ⌘⇥ back on"; restoring never reads the current state and never
/// turns a hot key off.
nonisolated struct NativeSwitcherLedger {
    /// CGSSymbolicHotKey values for ⌘⇥ and ⌘⇧⇥.
    static let hotKeyIDs: [UInt32] = [1, 2]

    /// The system hot key a press of Tabber's ⌘⇥ (or, `backward`, ⌘⇧⇥) hot key competes with:
    /// each is checked on its own, as a half-done restore may leave one on and not the other.
    static func hotKeyID(backward: Bool) -> UInt32 {
        hotKeyIDs[backward ? 1 : 0]
    }

    /// A hot key call that failed.
    struct Failure: Equatable {
        /// The hot key (`hotKeyIDs`).
        var id: UInt32
        /// The CGError, or 0 when the call succeeded but the hot key stayed on.
        var error: Int32
        /// A failed takeover's own failures turning ⌘⇥ back on. The marker stays
        /// while there are any, so the next `restore()` tries again.
        var rollback: [Failure] = []
    }

    /// Checks that disabling took, and lets `reassert()` notice something turning it back on.
    var isEnabled: (UInt32) -> Bool
    /// Returns a CGError; 0 is success.
    var setEnabled: (UInt32, Bool) -> Int32
    var store: any KeyValueStore
    var key: String

    /// Turns the system switcher off. On failure it's restored and the first
    /// failure is returned, with any failure of that restore.
    func takeOver() -> Failure? {
        store.set(true, forKey: key)
        for id in Self.hotKeyIDs {
            let error = setEnabled(id, false)
            if error != 0 || isEnabled(id) {
                return Failure(id: id, error: error, rollback: restore())
            }
        }
        return nil
    }

    /// Takes the system switcher over again if something turned it back on.
    /// One attempt; on failure it's restored, as in `takeOver()`.
    func reassert() -> Failure? {
        guard Self.hotKeyIDs.allSatisfy({ !isEnabled($0) }) else { return takeOver() }
        // Still off, but without a marker quitting wouldn't turn it back on.
        if store.object(forKey: key) == nil { store.set(true, forKey: key) }
        return nil
    }

    /// Turns ⌘⇥ and ⌘⇧⇥ back on if a marker is saved. The marker is kept until
    /// every call succeeds, so calling again retries. Returns the failures.
    func restore() -> [Failure] {
        guard store.object(forKey: key) != nil else { return [] }
        let failures = Self.hotKeyIDs.compactMap { id in
            let error = setEnabled(id, true)
            return error == 0 ? nil : Failure(id: id, error: error)
        }
        if failures.isEmpty { store.removeObject(forKey: key) }
        return failures
    }

    /// Whether a marker is saved, so ⌘⇥ may still be off and `restore()` has work
    /// to do. Read after restoring: only its absence proves the restore done.
    var hasMarker: Bool { store.object(forKey: key) != nil }

    /// The instance that may own the ledger: the earliest launched, then the
    /// lowest pid. Every instance computes the same answer.
    static func owner(of instances: [(pid: pid_t, launched: Date?)]) -> pid_t? {
        instances.min { a, b in
            let (dateA, dateB) = (a.launched ?? .distantFuture, b.launched ?? .distantFuture)
            return dateA != dateB ? dateA < dateB : a.pid < b.pid
        }?.pid
    }
}
