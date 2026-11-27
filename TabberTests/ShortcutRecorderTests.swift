import Foundation
import Testing
@testable import Tabber

@Suite struct ShortcutRecorderTests {
    @Test func modifierSymbolOrderingMatchesAppleConvention() {
        #expect(ShortcutFormatting.modifierSymbols(shift: false, option: false, control: false, command: true) == "⌘")
        #expect(ShortcutFormatting.modifierSymbols(shift: true, option: true, control: true, command: true) == "⌃⌥⇧⌘")
        #expect(ShortcutFormatting.modifierSymbols(for: ShortcutModifiers([.command, .shift, .control])) == "⌃⇧⌘")
        #expect(ShortcutFormatting.modifierSymbols(for: .init(keyCode: 50, shift: true, option: true, control: false))
                == "⌥⇧⌘")
    }

    @Test func formattingResolvesSpecialFallbackAndLayoutLabels() {
        #expect(ShortcutFormatting.specialKeyLabel(for: 0x24) == "↩")
        #expect(ShortcutFormatting.specialKeyLabel(for: 0x7A) == "F1")
        #expect(ShortcutFormatting.specialKeyLabel(for: 0x5A) == "F20")
        #expect(ShortcutFormatting.specialKeyLabel(for: 50) == nil)

        #expect(!ShortcutFormatting.isPrintableLayoutCharacter(""))
        #expect(!ShortcutFormatting.isPrintableLayoutCharacter("\u{1B}"))
        #expect(!ShortcutFormatting.isPrintableLayoutCharacter("\u{7F}"))
        #expect(ShortcutFormatting.isPrintableLayoutCharacter("`"))
        #expect(ShortcutFormatting.isPrintableLayoutCharacter("a"))

        // Space uses caller's localized label even if a layout translator has a character.
        #expect(ShortcutFormatting.keyLabel(
            for: ShortcutFormatting.spaceKeyCode,
            spaceLabel: "Space",
            layoutCharacter: { _ in " " },
            fallbackLabel: { "Key \($0)" }
        ) == "Space")

        // Printable layout character is uppercased.
        #expect(ShortcutFormatting.keyLabel(
            for: 0,
            spaceLabel: "Space",
            layoutCharacter: { _ in "a" },
            fallbackLabel: { "Key \($0)" }
        ) == "A")

        // Non-printable layout result falls back to known grave/section symbols, then fallbackLabel.
        #expect(ShortcutFormatting.keyLabel(
            for: BackwardShortcut.ansiGraveKeyCode,
            spaceLabel: "Space",
            layoutCharacter: { _ in "\u{00}" },
            fallbackLabel: { "Key \($0)" }
        ) == "`")
        #expect(ShortcutFormatting.keyLabel(
            for: BackwardShortcut.isoSectionKeyCode,
            spaceLabel: "Space",
            layoutCharacter: { _ in nil },
            fallbackLabel: { "Key \($0)" }
        ) == "§")
        #expect(ShortcutFormatting.keyLabel(
            for: 95,
            spaceLabel: "Space",
            layoutCharacter: { _ in nil },
            fallbackLabel: { "Key \($0)" }
        ) == "Key 95")
    }

    @Test func displayStringFormatsDisabledAndKeyShortcuts() {
        let format: (BackwardShortcut) -> String = { shortcut in
            ShortcutFormatting.displayString(
                for: shortcut,
                noneLabel: "None",
                spaceLabel: "Space",
                layoutCharacter: { $0 == 50 ? "`" : nil },
                fallbackLabel: { "Key \($0)" }
            )
        }
        #expect(format(.disabled) == "None")
        #expect(format(.default) == "⌘`")
        #expect(format(.key(.init(keyCode: 10, shift: true, option: false, control: true))) == "⌃⇧⌘§")
    }

    @Test func startAndStopManageMonitoringAndIdempotency() {
        var state = ShortcutCaptureState()
        #expect(!state.isActive)

        let started = state.handle(.start)
        #expect(state.isActive)
        #expect(started == .init(wasActive: false, consumeEvent: false, effects: [.startMonitoring]))

        let redundantStart = state.handle(.start)
        #expect(redundantStart == .init(wasActive: true, consumeEvent: false, effects: []))

        let stopped = state.handle(.stop)
        #expect(!state.isActive)
        #expect(state.liveModifiers.isEmpty)
        #expect(stopped == .init(wasActive: true, consumeEvent: false,
                                 effects: [.stopMonitoring, .liveModifiersChanged([])]))

        let redundantStop = state.handle(.stop)
        #expect(redundantStop == .init(wasActive: false, consumeEvent: false, effects: []))
    }

    @Test(arguments: [
        ShortcutCaptureState.Event.resignedFirstResponder,
        .removedFromWindow,
        .windowResignedKey,
    ])
    func deactivationLifecycleEventsCancelOnlyWhenActive(_ event: ShortcutCaptureState.Event) {
        var state = ShortcutCaptureState()
        let whileInactive = state.handle(event)
        #expect(!state.isActive)
        #expect(whileInactive == .init(wasActive: false, consumeEvent: false, effects: []))

        state.handle(.start)
        state.handle(.flagsChanged([.command, .option]))
        let whileActive = state.handle(event)
        #expect(!state.isActive)
        #expect(state.liveModifiers.isEmpty)
        #expect(whileActive == .init(wasActive: true, consumeEvent: false,
                                     effects: [.stopMonitoring, .liveModifiersChanged([]), .cancelled, .endedRecording]))
    }

    @Test func mouseDownCancelsAndConsumesOnlyInsideView() {
        var state = ShortcutCaptureState()
        #expect(state.handle(.mouseDown(insideView: true)) == .init(wasActive: false, consumeEvent: false, effects: []))

        state.handle(.start)
        let inside = state.handle(.mouseDown(insideView: true))
        #expect(!state.isActive)
        #expect(inside == .init(wasActive: true, consumeEvent: true,
                                effects: [.stopMonitoring, .liveModifiersChanged([]), .cancelled, .endedRecording]))

        state.handle(.start)
        let outside = state.handle(.mouseDown(insideView: false))
        #expect(!state.isActive)
        #expect(outside == .init(wasActive: true, consumeEvent: false,
                                 effects: [.stopMonitoring, .liveModifiersChanged([]), .cancelled, .endedRecording]))
    }

    @Test func keyDownHandlesRepeatEscapeDeleteValidationAndValidShortcuts() {
        let reserved: Set<UInt32> = [12, 4, 13, 43, 46]
        var state = ShortcutCaptureState()

        // Inactive ignores key events.
        #expect(state.handle(.keyDown(keyCode: 50, modifiers: [.command], isRepeat: false,
                                      reservedLayoutKeyCodes: reserved))
                == .init(wasActive: false, consumeEvent: false, effects: []))

        state.handle(.start)

        // Key repeat is consumed without changing state.
        #expect(state.handle(.keyDown(keyCode: 50, modifiers: [.command], isRepeat: true,
                                      reservedLayoutKeyCodes: reserved))
                == .init(wasActive: true, consumeEvent: true, effects: []))
        #expect(state.isActive)

        // Missing Command reports validation error and keeps listening.
        let noCommand = state.handle(.keyDown(keyCode: 50, modifiers: [.shift], isRepeat: false,
                                              reservedLayoutKeyCodes: reserved))
        #expect(state.isActive)
        #expect(noCommand == .init(wasActive: true, consumeEvent: true,
                                   effects: [.validationError(.missingCommand)]))

        // Shift+Escape lacks Command, so it reports missingCommand rather than cancelling.
        let shiftEscape = state.handle(.keyDown(keyCode: BackwardShortcut.escapeKeyCode, modifiers: [.shift],
                                                isRepeat: false, reservedLayoutKeyCodes: reserved))
        #expect(state.isActive)
        #expect(shiftEscape == .init(wasActive: true, consumeEvent: true,
                                     effects: [.validationError(.missingCommand)]))

        // Reserved layout key without Control reports reserved.
        let reservedKey = state.handle(.keyDown(keyCode: 12, modifiers: [.command], isRepeat: false,
                                                reservedLayoutKeyCodes: reserved))
        #expect(state.isActive)
        #expect(reservedKey == .init(wasActive: true, consumeEvent: true,
                                     effects: [.validationError(.reserved)]))

        // Out-of-range key code reports reserved even with Control.
        let outOfRange = state.handle(.keyDown(keyCode: BackwardShortcut.maxKeyCode,
                                               modifiers: [.command, .control], isRepeat: false,
                                               reservedLayoutKeyCodes: reserved))
        #expect(state.isActive)
        #expect(outOfRange == .init(wasActive: true, consumeEvent: true,
                                    effects: [.validationError(.reserved)]))

        // Plain Escape cancels.
        let escape = state.handle(.keyDown(keyCode: BackwardShortcut.escapeKeyCode, modifiers: [],
                                           isRepeat: false, reservedLayoutKeyCodes: reserved))
        #expect(!state.isActive)
        #expect(escape == .init(wasActive: true, consumeEvent: true,
                                effects: [.stopMonitoring, .liveModifiersChanged([]), .cancelled, .endedRecording]))

        // Delete and Forward Delete record .disabled.
        for deleteCode in [ShortcutFormatting.deleteKeyCode, ShortcutFormatting.forwardDeleteKeyCode] {
            state.handle(.start)
            let cleared = state.handle(.keyDown(keyCode: deleteCode, modifiers: [], isRepeat: false,
                                                reservedLayoutKeyCodes: reserved))
            #expect(!state.isActive)
            #expect(cleared == .init(wasActive: true, consumeEvent: true,
                                     effects: [.stopMonitoring, .liveModifiersChanged([]), .recorded(.disabled),
                                               .endedRecording]))
        }

        // Valid shortcut records and ends recording.
        state.handle(.start)
        state.handle(.flagsChanged([.command, .control]))
        let recorded = state.handle(.keyDown(keyCode: 12, modifiers: [.command, .control, .shift], isRepeat: false,
                                             reservedLayoutKeyCodes: reserved))
        #expect(!state.isActive)
        #expect(state.liveModifiers.isEmpty)
        #expect(recorded == .init(
            wasActive: true,
            consumeEvent: true,
            effects: [
                .stopMonitoring,
                .liveModifiersChanged([]),
                .recorded(.key(.init(keyCode: 12, shift: true, option: false, control: true))),
                .endedRecording,
            ]
        ))
    }

    @Test func validationErrorCasesAreDistinct() {
        #expect(ShortcutValidationError.missingCommand != ShortcutValidationError.reserved)
    }
}
