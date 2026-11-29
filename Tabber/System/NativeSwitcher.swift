import Darwin
import Foundation
import os

/// Turns the system ⌘⇥ switcher off and back on through private CoreGraphics
/// calls, resolved at run time so a missing symbol only disables the takeover.
/// The bookkeeping is `NativeSwitcherLedger`'s and `WindowCycleHotKeyLedger`'s.
nonisolated enum NativeSwitcher {
    /// CGSSymbolicHotKey value for "Move focus to next window" (⌘` / ⌘§).
    static let moveFocusToNextWindowHotKeyID: UInt32 = ShortcutGuardProtocol.windowCycleHotKeyID

    private typealias SetEnabled = @convention(c) (UInt32, Bool) -> Int32
    private typealias IsEnabled = @convention(c) (UInt32) -> Bool
    private typealias GetValue = @convention(c) (UInt32, UnsafeMutablePointer<UInt16>, UnsafeMutablePointer<UInt16>,
                                                 UnsafeMutablePointer<UInt32>) -> Int32

    private static let setEnabled: SetEnabled? = symbol("CGSSetSymbolicHotKeyEnabled")
    private static let isEnabled: IsEnabled? = symbol("CGSIsSymbolicHotKeyEnabled")
    private static let getValue: GetValue? = symbol("CGSGetSymbolicHotKeyValue")
    private static let log = Logger(category: "NativeSwitcher")

    @MainActor private static var windowCycleGuard: (Bool) -> Void = { _ in }
    /// Whether ⌘⇥ is Tabber's and a ready TabberGuard would turn hot key 27 back on if Tabber died.
    /// False until `setWindowCycleGuard` connects it, so nothing is suspended without a guard.
    @MainActor private static var windowCycleIsGuarded: () -> Bool = { false }
    @MainActor private static let windowCycleLedger: WindowCycleHotKeyLedger? = {
        guard functionsFound, let setEnabled, let isEnabled else { return nil }
        return WindowCycleHotKeyLedger(
            isEnabled: { isEnabled($0) },
            setEnabled: { setEnabled($0, $1) },
            store: UserDefaults.standard,
            key: PrefKey.savedWindowCycleHotKeyState,
            onGuardArmedChange: { armed in windowCycleGuard(armed) },
            onError: { enabling, error in
                let action = enabling ? "Restoring" : "Disabling"
                log.error("""
                    \(action, privacy: .public) symbolic hot key \(moveFocusToNextWindowHotKeyID, privacy: .public) \
                    failed: \(error, privacy: .public)
                    """)
            }
        )
    }()

    /// Connects `TabberGuard` so it arms/disarms crash recovery for symbolic hot key 27, and
    /// `isGuarded`, which says whether a ready guard is behind an owned ⌘⇥ (`WindowCycleGate`).
    @MainActor static func setWindowCycleGuard(_ handler: @escaping (Bool) -> Void,
                                               isGuarded: @escaping () -> Bool) {
        windowCycleGuard = handler
        windowCycleIsGuarded = isGuarded
        if let windowCycleLedger, windowCycleLedger.hasMarker {
            handler(true)
        }
    }

    /// Returns whether the native switcher is now off.
    static func disable() -> Bool {
        guard let ledger else { return false }
        if let failure = ledger.takeOver() {
            log.error("""
                Disabling symbolic hot key \(failure.id, privacy: .public) failed: \(failure.error, privacy: .public)
                """)
            logRollback(failure)
            return false
        }
        return true
    }

    /// Returns whether Tabber still owns ⌘⇥, taking it back if something
    /// turned the system switcher on again.
    static func reassert() -> Bool {
        guard let ledger else { return false }
        if let failure = ledger.reassert() {
            log.error("""
                Retaking symbolic hot key \(failure.id, privacy: .public) failed: \(failure.error, privacy: .public)
                """)
            logRollback(failure)
            return false
        }
        return true
    }

    /// Whether the system switcher has the pressed shortcut now: ⌘⇥ (hot key 1), or with `backward`
    /// ⌘⇧⇥ (hot key 2), as a half-done restore may leave one on and not the other; nil when the
    /// function is missing. Read while TabberGuard restarts or ⌘⇥ is being given back, when Tabber
    /// doesn't take ⌘⇥ back but must not answer it twice.
    static func systemSwitcherIsOn(backward: Bool) -> Bool? {
        isEnabled.map { $0(NativeSwitcherLedger.hotKeyID(backward: backward)) }
    }

    /// Current virtual key code and CGS modifier flags for symbolic hot key 27
    /// ("Move focus to next window"), or nil if unavailable, switched off (`switcher.disableTakeover`)
    /// or on an untested macOS (`WindowCycleGate.readBlock`).
    /// Queries `CGSGetSymbolicHotKeyValue` regardless of whether hot key 27 is enabled.
    static func windowCycleHotKey() -> (keyCode: UInt32, modifiers: UInt32)? {
        guard WindowCycleGate.readBlock(osMajor: MacOS.major, isDisabled: takeoverSwitchedOff,
                                        hasSymbol: getValue != nil) == nil,
              let getValue
        else { return nil }
        var character: UInt16 = 0
        var keyCode: UInt16 = 0
        var modifiers: UInt32 = 0
        let error = getValue(moveFocusToNextWindowHotKeyID, &character, &keyCode, &modifiers)
        guard error == 0, keyCode != 0xFFFF else { return nil }
        return (UInt32(keyCode), modifiers)
    }

    /// Temporarily disables macOS's "Move focus to next window" symbolic hot key (27) for
    /// `reason` (an active switcher session whose backward shortcut overlaps it, or Settings
    /// recording a new shortcut whose recorder could capture 27's key), only when
    /// `WindowCycleGate.decide` says so: the kill switch off (not paused), a checked macOS, the
    /// symbols there, and a ready TabberGuard behind an owned ⌘⇥ to turn it back on if Tabber
    /// dies. Returns whether symbolic hot key 27 is currently suspended by Tabber (and thus must
    /// be restored when `reason` finishes).
    @MainActor
    static func suspendWindowCycleHotKeyIfNeeded(
        for reason: WindowCycleSuspensionReason = .session,
        matching bindings: [SessionKeys.Binding]? = nil
    ) -> Bool {
        let decision = WindowCycleGate.decide(for: reason, osMajor: MacOS.major,
                                              isDisabled: takeoverSwitchedOff,
                                              hasSymbols: windowCycleLedger != nil,
                                              isGuarded: windowCycleIsGuarded(),
                                              backwardBindings: bindings,
                                              windowCycleHotKey: windowCycleHotKey())
        guard decision == .suspend, let windowCycleLedger else {
            let outcome = String(describing: decision)
            switch reason {
            case .recording:
                log.info("""
                    Leaving symbolic hot key \(moveFocusToNextWindowHotKeyID, privacy: .public) on while \
                    recording: \(outcome, privacy: .public)
                    """)
            case .session where decision != .noOverlap:
                log.debug("""
                    Leaving symbolic hot key \(moveFocusToNextWindowHotKeyID, privacy: .public) on for the \
                    session: \(outcome, privacy: .public)
                    """)
            case .session:
                break
            }
            return false
        }
        return windowCycleLedger.suspend(for: reason, osSupported: true)
    }

    /// The takeover's kill switch (`switcher.disableTakeover`), which Pause also sets, read now.
    private static var takeoverSwitchedOff: Bool {
        UserDefaults.standard.bool(forKey: PrefKey.disableTakeover)
    }

    /// Re-enables symbolic hot key 27 once no active reason remains (or all reasons on `nil`).
    @MainActor
    static func restoreWindowCycleHotKey(for reason: WindowCycleSuspensionReason? = nil) {
        if let reason {
            _ = windowCycleLedger?.restore(for: reason)
        } else {
            _ = windowCycleLedger?.restoreAll()
        }
    }

    /// Safe to call from any exit path, any number of times: the markers stay until
    /// every hot key is back on, so a later call tries again. Returns whether both
    /// markers are gone, so nothing is left for TabberGuard to restore.
    ///
    /// Not behind `TakeoverGate`, on purpose: it only ever turns hot keys back on, and a gate would
    /// leave them off after a macOS upgrade with a marker left over. The symbols are looked up
    /// at run time; a miss means no restore, and the markers stay for the next try.
    @discardableResult
    @MainActor
    static func restore() -> Bool {
        restoreReport().everythingBack
    }

    /// `restore()`, with ⌘⇥'s hot keys (1 and 2) told apart from hot key 27, so giving ⌘⇥ back
    /// depends only on ⌘⇥'s own restore (`HandBack`). Decided by the calls' errors alone: the state
    /// isn't read back, so a misreading can never keep Tabber's hot key beside a working system switcher.
    @MainActor
    static func restoreReport() -> NativeSwitcherRestore {
        _ = windowCycleLedger?.restoreAll()
        let windowCycleBack = !(windowCycleLedger?.hasMarker ?? false)
        guard let ledger else { return NativeSwitcherRestore(shortcutBack: false, windowCycleBack: windowCycleBack) }
        for failure in ledger.restore() {
            log.error("""
                Restoring symbolic hot key \(failure.id, privacy: .public) failed: \(failure.error, privacy: .public)
                """)
        }
        return NativeSwitcherRestore(shortcutBack: !ledger.hasMarker, windowCycleBack: windowCycleBack)
    }

    /// A failed takeover turns ⌘⇥ straight back on; if that failed too it may be off
    /// until the next restore (at quit, or TabberGuard's if Tabber dies).
    private static func logRollback(_ failure: NativeSwitcherLedger.Failure) {
        for undo in failure.rollback {
            log.error("""
                Turning symbolic hot key \(undo.id, privacy: .public) back on after a failed takeover \
                failed: \(undo.error, privacy: .public)
                """)
        }
    }

    /// Whether both functions resolved. A static let, so a miss is logged once per launch
    /// rather than at every ⌘⇥.
    private static let functionsFound: Bool = {
        guard setEnabled != nil, isEnabled != nil else {
            log.error("Symbolic hot key functions not found")
            return false
        }
        return true
    }()

    /// The bookkeeping over the resolved functions; nil when either is missing.
    private static var ledger: NativeSwitcherLedger? {
        guard functionsFound, let setEnabled, let isEnabled else { return nil }
        return NativeSwitcherLedger(isEnabled: { isEnabled($0) }, setEnabled: { setEnabled($0, $1) },
                                    store: UserDefaults.standard, key: PrefKey.savedNativeSwitcherState)
    }

    private static func symbol<T>(_ name: String) -> T? {
        // RTLD_DEFAULT: search every image already loaded; CoreGraphics re-exports these.
        guard let pointer = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }
}
