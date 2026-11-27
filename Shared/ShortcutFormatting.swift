import Foundation

/// Formats backward shortcuts and virtual key codes without AppKit or Carbon dependencies.
nonisolated enum ShortcutFormatting {
    /// Virtual key codes for Space, Delete, and Forward Delete (`kVK_Space`, `kVK_Delete`,
    /// `kVK_ForwardDelete` in Carbon's `Events.h`).
    static let spaceKeyCode: UInt32 = 0x31
    static let deleteKeyCode: UInt32 = 0x33
    static let forwardDeleteKeyCode: UInt32 = 0x75

    /// Fallback keycap labels when a keyboard layout returns no printable character.
    static let fallbackKeyLabels: [UInt32: String] = [
        BackwardShortcut.ansiGraveKeyCode: "`",
        BackwardShortcut.isoSectionKeyCode: "§",
    ]

    /// Display string for `shortcut`, using caller-provided localized strings and layout lookup.
    static func displayString(
        for shortcut: BackwardShortcut,
        noneLabel: String,
        spaceLabel: String,
        layoutCharacter: (UInt32) -> String?,
        fallbackLabel: (UInt32) -> String
    ) -> String {
        switch shortcut {
        case .disabled:
            noneLabel
        case let .key(key):
            modifierSymbols(for: key)
                + keyLabel(for: key.keyCode, spaceLabel: spaceLabel,
                           layoutCharacter: layoutCharacter, fallbackLabel: fallbackLabel)
        }
    }

    /// Apple's standard modifier symbol ordering for a stored backward shortcut: ⌃ ⌥ ⇧ ⌘.
    static func modifierSymbols(for key: BackwardShortcut.Key) -> String {
        modifierSymbols(shift: key.shift, option: key.option, control: key.control, command: true)
    }

    /// Apple's standard modifier symbol ordering for captured modifiers: ⌃ ⌥ ⇧ ⌘.
    static func modifierSymbols(for modifiers: ShortcutModifiers) -> String {
        modifierSymbols(shift: modifiers.contains(.shift), option: modifiers.contains(.option),
                        control: modifiers.contains(.control), command: modifiers.contains(.command))
    }

    /// Apple's standard symbol ordering: ⌃ ⌥ ⇧ ⌘.
    static func modifierSymbols(shift: Bool, option: Bool, control: Bool, command: Bool) -> String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "")
    }

    /// Human-readable keycap label for virtual `keyCode`.
    static func keyLabel(
        for keyCode: UInt32,
        spaceLabel: String,
        layoutCharacter: (UInt32) -> String?,
        fallbackLabel: (UInt32) -> String
    ) -> String {
        if keyCode == spaceKeyCode { return spaceLabel }
        if let special = specialKeyLabel(for: keyCode) { return special }
        if let text = layoutCharacter(keyCode), isPrintableLayoutCharacter(text) {
            return text.uppercased()
        }
        return fallbackKeyLabels[keyCode] ?? fallbackLabel(keyCode)
    }

    /// Fixed keycap symbols for non-printable and function virtual key codes (`Events.h`).
    static func specialKeyLabel(for keyCode: UInt32) -> String? {
        switch keyCode {
        case 0x24: "↩" // kVK_Return
        case 0x30: "⇥" // kVK_Tab
        case 0x33: "⌫" // kVK_Delete
        case 0x35: "⎋" // kVK_Escape
        case 0x47: "⌧" // kVK_ANSI_KeypadClear
        case 0x4C: "⌤" // kVK_ANSI_KeypadEnter
        case 0x72: "?" // kVK_Help
        case 0x73: "↖" // kVK_Home
        case 0x74: "⇞" // kVK_PageUp
        case 0x75: "⌦" // kVK_ForwardDelete
        case 0x77: "↘" // kVK_End
        case 0x79: "⇟" // kVK_PageDown
        case 0x7B: "←" // kVK_LeftArrow
        case 0x7C: "→" // kVK_RightArrow
        case 0x7D: "↓" // kVK_DownArrow
        case 0x7E: "↑" // kVK_UpArrow
        case 0x66: "英数" // kVK_JIS_Eisu
        case 0x68: "かな" // kVK_JIS_Kana
        case 0x7A: "F1"
        case 0x78: "F2"
        case 0x63: "F3"
        case 0x76: "F4"
        case 0x60: "F5"
        case 0x61: "F6"
        case 0x62: "F7"
        case 0x64: "F8"
        case 0x65: "F9"
        case 0x6D: "F10"
        case 0x67: "F11"
        case 0x6F: "F12"
        case 0x69: "F13"
        case 0x6B: "F14"
        case 0x71: "F15"
        case 0x6A: "F16"
        case 0x40: "F17"
        case 0x4F: "F18"
        case 0x50: "F19"
        case 0x5A: "F20"
        default: nil
        }
    }

    /// Whether `text` from keyboard-layout translation is non-empty and free of ASCII control scalars.
    static func isPrintableLayoutCharacter(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
    }
}
