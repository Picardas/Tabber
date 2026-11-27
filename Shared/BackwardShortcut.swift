import Foundation

/// The shortcut that cycles backward while the switcher is open (in addition to ⌘⇧⇥).
/// Because Tabber sessions stay open only while ⌘ is held, every bound shortcut includes
/// Command. Stored as a canonical string (e.g. `"cmd+50"`, `"cmd+shift+10"`, `"none"`).
nonisolated enum BackwardShortcut: Equatable, Hashable, Sendable, RawRepresentable {
    /// Only ⌘⇧⇥ (and ←) steps backward; no extra backward key is registered.
    case disabled
    /// A virtual key code pressed with Command (and any extra required modifiers) during a session.
    case key(Key)

    struct Key: Equatable, Hashable, Sendable {
        var keyCode: UInt32
        var shift: Bool = false
        var option: Bool = false
        var control: Bool = false
    }

    /// Virtual key codes (`kVK_ANSI_Grave`, `kVK_ISO_Section`, `kVK_Tab`, `kVK_Escape`, arrows,
    /// and pure modifier keys) used by shortcut validation and session key defaults.
    static let ansiGraveKeyCode: UInt32 = 50
    static let isoSectionKeyCode: UInt32 = 10
    static let tabKeyCode: UInt32 = 48
    static let escapeKeyCode: UInt32 = 53
    static let leftArrowKeyCode: UInt32 = 123
    static let rightArrowKeyCode: UInt32 = 124
    static let downArrowKeyCode: UInt32 = 125
    static let upArrowKeyCode: UInt32 = 126
    static let modifierKeyCodes: ClosedRange<UInt32> = 54...63
    /// Virtual key codes on macOS are `0..<128` (`UCKeyTranslate` / `CGKeyCode`).
    static let maxKeyCode: UInt32 = 128

    /// Default backward shortcut: ⌘` only (`kVK_ANSI_Grave`).
    static let `default` = BackwardShortcut.key(Key(keyCode: ansiGraveKeyCode))

    /// The stored preference, or `.default` when missing or unrecognized.
    init(preference: String?) {
        self = preference.flatMap(BackwardShortcut.init(rawValue:)) ?? .default
    }

    init?(rawValue: String) {
        if rawValue == "none" {
            self = .disabled
            return
        }
        let parts = rawValue.split(separator: "+", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.first == "cmd", let codeString = parts.last,
              let code = UInt32(codeString), String(code) == codeString,
              code < Self.maxKeyCode, !Self.isAlwaysDisallowedKeyCode(code)
        else { return nil }

        var control = false
        var option = false
        var shift = false
        for token in parts.dropFirst().dropLast() {
            switch token {
            case "control": control = true
            case "option": option = true
            case "shift": shift = true
            default: return nil
            }
        }
        let parsed = BackwardShortcut.key(Key(keyCode: code, shift: shift, option: option, control: control))
        // Require the exact canonical modifier order with no duplicates.
        guard parsed.rawValue == rawValue else { return nil }
        self = parsed
    }

    var rawValue: String {
        switch self {
        case .disabled:
            "none"
        case let .key(key):
            (["cmd"]
                + (key.control ? ["control"] : [])
                + (key.option ? ["option"] : [])
                + (key.shift ? ["shift"] : [])
                + [String(key.keyCode)])
                .joined(separator: "+")
        }
    }

    /// Key codes that are never valid as a backward shortcut regardless of modifiers.
    static func isAlwaysDisallowedKeyCode(_ keyCode: UInt32) -> Bool {
        keyCode >= maxKeyCode || keyCode == tabKeyCode || keyCode == escapeKeyCode || modifierKeyCodes.contains(keyCode)
    }

    /// Whether `key` conflicts with Tabber's own session shortcuts.
    /// `reservedLayoutKeyCodes` are the layout-resolved codes for Q, H, W, `,`, and M.
    static func isReserved(_ key: Key, reservedLayoutKeyCodes: Set<UInt32> = []) -> Bool {
        if isAlwaysDisallowedKeyCode(key.keyCode) { return true }
        guard !key.control else { return false }
        let fixedSessionCodes: Set<UInt32> = [leftArrowKeyCode, rightArrowKeyCode, downArrowKeyCode, upArrowKeyCode]
        return fixedSessionCodes.contains(key.keyCode) || reservedLayoutKeyCodes.contains(key.keyCode)
    }
}
