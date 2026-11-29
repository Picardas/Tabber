import Foundation

/// The keys that work while the switcher is open. Each is taken with ⌘ and with
/// ⌘⇧, so nothing leaks to the frontmost app while ⇧ is still down after ⌘⇧⇥
/// (⌘⇧Q there is Log Out), and with ⌥ added too, because ⌥ is held to restore a
/// window on release. Esc is never taken with ⌥: ⌘⌥Esc stays Force Quit.
///
/// Some keys are only swallowed: the native switcher keeps ⌘↑/⌘↓ (in icons mode;
/// in Windows list mode they move selection up and down) and ⌘M from the app in
/// front, so they do nothing here either. W is taken in every mode: it closes the
/// selected window in the all-windows mode, and `SwitcherState` ignores it on an
/// app's item (every item in the per-app mode).
///
/// The configurable backward shortcut (`BackwardShortcut`, defaulting to ⌘` only — key code 50)
/// steps backward, as ⇧⇥ does: taken as a session key, it no longer reaches the app in front,
/// which would cycle its own windows during the hold-back. `HotKeys` temporarily suspends the
/// system's "Move focus to next window" shortcut (symbolic hot key 27) when it overlaps with
/// the configured backward shortcut.
///
/// ⌘, closes the session and opens Settings.
nonisolated enum SessionKeys {
    /// What a session key does.
    enum Action: Sendable, Hashable, CaseIterable {
        /// ⇥ and ⇧⇥ with ⌥ held (plain ⌘⇥ is the switcher's own shortcut).
        case next, previous
        case left, right, up, down, escape, quit, hide, close, settings
        /// Taken so it doesn't reach the app in front, and ignored.
        case swallow
    }

    /// One registration: a key with ⌘ and, as given, ⇧, ⌥ and ⌃.
    struct Binding: Sendable, Hashable {
        var action: Action
        var keyCode: UInt32
        var shift: Bool
        var option: Bool = false
        var control: Bool = false
    }

    /// Virtual key codes (kVK_Tab, kVK_ANSI_Grave, kVK_ISO_Section, kVK_LeftArrow,
    /// kVK_RightArrow, kVK_Escape, kVK_UpArrow, kVK_DownArrow); these don't move between layouts.
    static let tabKeyCode: UInt32 = BackwardShortcut.tabKeyCode
    static let ansiGraveKeyCode: UInt32 = BackwardShortcut.ansiGraveKeyCode
    static let isoSectionKeyCode: UInt32 = BackwardShortcut.isoSectionKeyCode
    static let fixedKeyCodes: [Action: UInt32] = [
        .left: BackwardShortcut.leftArrowKeyCode,
        .right: BackwardShortcut.rightArrowKeyCode,
        .up: BackwardShortcut.upArrowKeyCode,
        .down: BackwardShortcut.downArrowKeyCode,
        .escape: BackwardShortcut.escapeKeyCode,
    ]
    static let swallowedKeyCodes: [UInt32] = [BackwardShortcut.upArrowKeyCode, BackwardShortcut.downArrowKeyCode]

    /// The letters and punctuation looked up on the current layout.
    static let quitCharacter: Character = "q"
    static let hideCharacter: Character = "h"
    static let closeCharacter: Character = "w"
    static let settingsCharacter: Character = ","
    /// Minimize: swallowed, as natively. It follows the layout.
    static let swallowedCharacters: [Character] = ["m"]

    /// CGSModifierFlags bits (matching `CGEventFlags` / `NSEvent.ModifierFlags` raw values).
    static let cgsShiftMask: UInt32 = 1 << 17
    static let cgsControlMask: UInt32 = 1 << 18
    static let cgsOptionMask: UInt32 = 1 << 19
    static let cgsCommandMask: UInt32 = 1 << 20
    static let cgsRelevantModifierMask: UInt32 = cgsShiftMask | cgsControlMask | cgsOptionMask | cgsCommandMask

    /// Session bindings for the configured backward shortcut (`BackwardShortcut`).
    /// Any `shift` or `option` modifier not required by the shortcut may also be held
    /// (for ⌘⇧⇥ hold-over or ⌥-restore) without leaking to the frontmost app.
    static func backwardBindings(for shortcut: BackwardShortcut) -> [Binding] {
        guard case let .key(key) = shortcut else { return [] }
        let shifts = key.shift ? [true] : [false, true]
        let options = key.option ? [true] : [false, true]
        return shifts.flatMap { shift in
            options.map { option in
                Binding(action: .previous, keyCode: key.keyCode, shift: shift, option: option, control: key.control)
            }
        }
    }

    /// Whether a session `binding` matches macOS's symbolic hot key `(keyCode, modifiers)`
    /// (or its Shift-reversed variant, since macOS reserves both `hk` and `⇧ + hk` for window cycling).
    static func binding(_ binding: Binding, matchesSymbolicHotKey keyCode: UInt32, modifiers: UInt32) -> Bool {
        guard binding.keyCode == keyCode else { return false }
        let known = modifiers & cgsRelevantModifierMask
        guard modifiers == known, (known & cgsCommandMask) != 0 else { return false }
        let hkShift = (known & cgsShiftMask) != 0
        let hkOption = (known & cgsOptionMask) != 0
        let hkControl = (known & cgsControlMask) != 0
        return binding.option == hkOption && binding.control == hkControl
            && (binding.shift == hkShift || (!hkShift && binding.shift))
    }

    /// Whether symbolic hot key 27 should be suspended for the active session's
    /// non-Tab backward bindings (`backwardBindings`), given `windowCycleHotKey`.
    static func shouldSuspendWindowCycle(
        backwardBindings: [Binding],
        windowCycleHotKey: (keyCode: UInt32, modifiers: UInt32)?
    ) -> Bool {
        guard !backwardBindings.isEmpty else { return false }
        guard let windowCycleHotKey else { return true }
        return backwardBindings.contains {
            binding($0, matchesSymbolicHotKey: windowCycleHotKey.keyCode, modifiers: windowCycleHotKey.modifiers)
        }
    }

    /// Whether Settings' shortcut recorder could capture symbolic hot key 27's key, so 27 has to
    /// be suspended for it to reach the recorder: ⌘ with only ⇧, ⌥ and ⌃ besides, as a
    /// `BackwardShortcut` always is. An unknown binding (nil) counts as one it could.
    static func recorderMayCapture(windowCycleHotKey: (keyCode: UInt32, modifiers: UInt32)?) -> Bool {
        guard let windowCycleHotKey else { return true }
        let modifiers = windowCycleHotKey.modifiers
        return modifiers == modifiers & cgsRelevantModifierMask && (modifiers & cgsCommandMask) != 0
    }

    /// Whether registering `binding` as a Carbon session key may fall back to shared
    /// registration (`kEventHotKeyExclusive == false`) when macOS holds the key.
    /// Non-Tab `.previous` bindings matching symbolic hot key 27 allow shared registration
    /// even when `suspendedWindowCycle` is `false` (for example, when hot key 27 was
    /// already disabled by the user in System Settings).
    static func allowsSharedRegistration(
        for binding: Binding,
        windowCycleHotKey: (keyCode: UInt32, modifiers: UInt32)?,
        suspendedWindowCycle: Bool
    ) -> Bool {
        guard binding.action == .previous, binding.keyCode != tabKeyCode else { return false }
        if let windowCycleHotKey {
            return Self.binding(binding, matchesSymbolicHotKey: windowCycleHotKey.keyCode,
                                modifiers: windowCycleHotKey.modifiers)
        }
        return suspendedWindowCycle
    }

    /// Q, H, W, `,`, the backward shortcut and the swallowed letters. An unresolved
    /// layout key is left out rather than guessed: a wrong guess would pass ⌘Q to the
    /// frontmost app.
    static func bindings(quitKeyCode: UInt32?, hideKeyCode: UInt32?, closeKeyCode: UInt32? = nil,
                         settingsKeyCode: UInt32? = nil, backwardShortcut: BackwardShortcut = .disabled,
                         layoutStyle: WindowsLayoutStyle = .icons,
                         swallowKeyCodes: [UInt32] = []) -> [Binding] {
        let everyModifier = [(false, false), (true, false), (false, true), (true, true)]
        var result = [
            Binding(action: .next, keyCode: tabKeyCode, shift: false, option: true),
            Binding(action: .previous, keyCode: tabKeyCode, shift: true, option: true),
        ]
        result += [false, true].map { Binding(action: .escape, keyCode: fixedKeyCodes[.escape]!, shift: $0) }
        var keys: [(Action, UInt32?)] = [(.left, fixedKeyCodes[.left]), (.right, fixedKeyCodes[.right]),
                                         (.quit, quitKeyCode), (.hide, hideKeyCode), (.close, closeKeyCode),
                                         (.settings, settingsKeyCode)]
        if layoutStyle == .list {
            keys += [(.up, fixedKeyCodes[.up]), (.down, fixedKeyCodes[.down])]
        }
        for (action, code) in keys {
            guard let code else { continue }
            result += everyModifier.map { Binding(action: action, keyCode: code, shift: $0.0, option: $0.1) }
        }
        result += backwardBindings(for: backwardShortcut)
        let swallowed = layoutStyle == .icons ? swallowedKeyCodes + swallowKeyCodes : swallowKeyCodes
        for code in swallowed {
            result += everyModifier.map { Binding(action: .swallow, keyCode: code, shift: $0.0, option: $0.1) }
        }
        // A layout could put a swallowed letter on Q, H, W or the backward key: the real action wins.
        var seen = Set<[UInt32]>()
        return result.filter { seen.insert([$0.keyCode, $0.shift ? 1 : 0, $0.option ? 1 : 0, $0.control ? 1 : 0]).inserted }
    }

    /// The first virtual key code (0–127) that `translate` maps to
    /// `character`, ignoring case. `translate` is the layout's output with ⌘ held.
    static func keyCode(for character: Character, translate: (UInt32) -> String?) -> UInt32? {
        let wanted = String(character).lowercased()
        return (0..<128).first { translate($0)?.lowercased() == wanted }
    }
}
