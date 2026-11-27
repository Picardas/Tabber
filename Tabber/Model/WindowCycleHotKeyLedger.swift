import Foundation

/// Why symbolic hot key 27 ("Move focus to next window") is currently suspended.
nonisolated enum WindowCycleSuspensionReason: Sendable, Hashable {
    case session
    case recording
}

/// Bookkeeping for temporarily suspending macOS's "Move focus to next window"
/// symbolic hot key (27).
///
/// Disabling a symbolic hot key outlives Tabber across a crash or force quit, so
/// a marker is written and `TabberGuard` is armed before disabling, and both stay
/// until re-enabling succeeds. Restoring never gates on `TakeoverGate` so a
/// crash marker left before an OS upgrade still restores hot key 27.
final class WindowCycleHotKeyLedger {
    /// CGSSymbolicHotKey value for "Move focus to next window" (⌘` / ⌘§).
    static let hotKeyID: UInt32 = ShortcutGuardProtocol.windowCycleHotKeyID

    private let isEnabled: (UInt32) -> Bool
    private let setEnabled: (UInt32, Bool) -> Int32
    private let store: any KeyValueStore
    private let key: String

    /// Notifies `TabberGuard` whether hot key 27 is armed for crash recovery.
    var onGuardArmedChange: (Bool) -> Void
    /// Called when enabling (`enabling == true`) or disabling (`enabling == false`) fails.
    var onError: ((_ enabling: Bool, _ error: Int32) -> Void)?

    /// Active suspension reasons currently holding hot key 27 off.
    private(set) var reasons: Set<WindowCycleSuspensionReason> = []

    init(
        isEnabled: @escaping (UInt32) -> Bool,
        setEnabled: @escaping (UInt32, Bool) -> Int32,
        store: any KeyValueStore,
        key: String,
        onGuardArmedChange: @escaping (Bool) -> Void = { _ in },
        onError: ((_ enabling: Bool, _ error: Int32) -> Void)? = nil
    ) {
        self.isEnabled = isEnabled
        self.setEnabled = setEnabled
        self.store = store
        self.key = key
        self.onGuardArmedChange = onGuardArmedChange
        self.onError = onError
    }

    /// Whether a crash marker is saved, so hot key 27 may still be suspended.
    var hasMarker: Bool { store.object(forKey: key) != nil }

    /// Temporarily suspends hot key 27 for `reason` if `osSupported` and hot key 27
    /// is currently enabled (or already suspended by this ledger). Returns `false`
    /// without writing a marker or arming the guard when `osSupported` is `false` or
    /// hot key 27 is already disabled.
    @discardableResult
    func suspend(for reason: WindowCycleSuspensionReason, osSupported: Bool) -> Bool {
        guard osSupported else { return false }
        if !reasons.isEmpty, hasMarker {
            reasons.insert(reason)
            return true
        }
        guard isEnabled(Self.hotKeyID) else { return false }
        store.set(true, forKey: key)
        onGuardArmedChange(true)
        let error = setEnabled(Self.hotKeyID, false)
        if error != 0 || isEnabled(Self.hotKeyID) {
            onError?(false, error)
            _ = restoreAll()
            return false
        }
        reasons.insert(reason)
        return true
    }

    /// Ends suspension for `reason`, re-enabling hot key 27 once no reason remains.
    /// Returns the `CGError` if re-enabling failed, or `nil` otherwise.
    @discardableResult
    func restore(for reason: WindowCycleSuspensionReason) -> Int32? {
        reasons.remove(reason)
        guard reasons.isEmpty else { return nil }
        return restoreIfMarked()
    }

    /// Clears all active reasons and re-enables hot key 27 if a crash marker is saved.
    /// Not gated on `TakeoverGate`: always restores a leftover marker.
    @discardableResult
    func restoreAll() -> Int32? {
        reasons.removeAll()
        return restoreIfMarked()
    }

    private func restoreIfMarked() -> Int32? {
        guard hasMarker else { return nil }
        let error = setEnabled(Self.hotKeyID, true)
        guard error == 0 else {
            onError?(true, error)
            return error
        }
        store.removeObject(forKey: key)
        if !hasMarker {
            onGuardArmedChange(false)
        }
        return nil
    }
}
