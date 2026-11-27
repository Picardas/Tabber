import Foundation
import Testing
@testable import Tabber

@Suite struct BackwardShortcutTests {
    @Test func defaultShortcutIsCommandGraveOnly() {
        #expect(BackwardShortcut.default == .key(.init(keyCode: 50)))
        #expect(BackwardShortcut.default.rawValue == "cmd+50")
        #expect(BackwardShortcut.disabled.rawValue == "none")
    }

    @Test func rawValueRoundTripsAllModifierCombinations() {
        let combinations = [
            (false, false, false),
            (true, false, false),
            (false, true, false),
            (false, false, true),
            (true, true, false),
            (true, false, true),
            (false, true, true),
            (true, true, true),
        ]
        for code: UInt32 in [0, 10, 50, 123, 127] {
            for (shift, option, control) in combinations {
                let shortcut = BackwardShortcut.key(.init(keyCode: code, shift: shift, option: option, control: control))
                #expect(BackwardShortcut(rawValue: shortcut.rawValue) == shortcut)
            }
        }
        #expect(BackwardShortcut(rawValue: "none") == .disabled)
    }

    @Test func rawValueRejectsMalformedOrDisallowedStrings() {
        let invalid = [
            "",
            "50",
            "shift+50",
            "option+50",
            "control+50",
            "cmd",
            "cmd+",
            "cmd+050",
            "cmd+-1",
            "cmd+128",
            "cmd+255",
            "cmd+4294967295",
            "cmd+abc",
            "cmd+shift+option+50",
            "cmd+shift+shift+50",
            "cmd+meta+50",
            "cmd+48",
            "cmd+53",
            "cmd+54",
            "cmd+55",
            "cmd+63",
            "none+50",
            "Always",
        ]
        for raw in invalid {
            #expect(BackwardShortcut(rawValue: raw) == nil, "should reject \(raw)")
        }
    }

    @Test func outOfRangeKeyCodesAreAlwaysDisallowed() {
        #expect(BackwardShortcut.maxKeyCode == 128)
        #expect(!BackwardShortcut.isAlwaysDisallowedKeyCode(0))
        #expect(!BackwardShortcut.isAlwaysDisallowedKeyCode(BackwardShortcut.maxKeyCode - 1))
        for code: UInt32 in [BackwardShortcut.maxKeyCode, 129, 255, .max] {
            #expect(BackwardShortcut.isAlwaysDisallowedKeyCode(code))
            #expect(BackwardShortcut.isReserved(.init(keyCode: code)))
            #expect(BackwardShortcut.isReserved(.init(keyCode: code, control: true)))
        }
    }

    @Test func preferenceInitializerFallsBackToDefault() {
        #expect(BackwardShortcut(preference: nil) == .default)
        #expect(BackwardShortcut(preference: "garbage") == .default)
        #expect(BackwardShortcut(preference: "none") == .disabled)
        #expect(BackwardShortcut(preference: "cmd+10") == .key(.init(keyCode: 10)))
    }

    @Test func reservedKeyValidationBlocksConflicts() {
        let layoutReserved: Set<UInt32> = [12, 4, 13, 43, 46] // Q, H, W, `,`, M

        #expect(!BackwardShortcut.isReserved(.init(keyCode: 50), reservedLayoutKeyCodes: layoutReserved))
        #expect(!BackwardShortcut.isReserved(.init(keyCode: 10), reservedLayoutKeyCodes: layoutReserved))

        // Tab, Escape, and pure modifier keys are always reserved even with Control.
        for code: UInt32 in [48, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63] {
            #expect(BackwardShortcut.isReserved(.init(keyCode: code), reservedLayoutKeyCodes: layoutReserved))
            #expect(BackwardShortcut.isReserved(.init(keyCode: code, control: true),
                                                reservedLayoutKeyCodes: layoutReserved))
        }

        // Fixed arrow keys and layout session keys are reserved without Control, allowed with Control.
        for code: UInt32 in [123, 124, 125, 126, 12, 4, 13, 43, 46] {
            #expect(BackwardShortcut.isReserved(.init(keyCode: code), reservedLayoutKeyCodes: layoutReserved))
            #expect(BackwardShortcut.isReserved(.init(keyCode: code, shift: true, option: true),
                                                reservedLayoutKeyCodes: layoutReserved))
            #expect(!BackwardShortcut.isReserved(.init(keyCode: code, control: true),
                                                 reservedLayoutKeyCodes: layoutReserved))
        }
    }
}
