import Foundation

/// Why a recorded key combination was rejected while configuring the backward shortcut.
nonisolated enum ShortcutValidationError: Equatable, Sendable {
    case missingCommand
    case reserved
}

/// Modifier flags tracked during shortcut recording, independent of AppKit.
nonisolated struct ShortcutModifiers: OptionSet, Hashable, Sendable {
    let rawValue: UInt

    static let control = ShortcutModifiers(rawValue: 1 << 0)
    static let option = ShortcutModifiers(rawValue: 1 << 1)
    static let shift = ShortcutModifiers(rawValue: 1 << 2)
    static let command = ShortcutModifiers(rawValue: 1 << 3)
}

/// Pure state machine for capturing a backward shortcut while the recorder is active.
nonisolated struct ShortcutCaptureState: Equatable, Sendable {
    enum Event: Equatable, Sendable {
        case start
        case stop
        case resignedFirstResponder
        case removedFromWindow
        case windowResignedKey
        case mouseDown(insideView: Bool)
        case flagsChanged(ShortcutModifiers)
        case keyDown(keyCode: UInt32, modifiers: ShortcutModifiers, isRepeat: Bool,
                     reservedLayoutKeyCodes: Set<UInt32>)
    }

    enum Effect: Equatable, Sendable {
        case startMonitoring
        case stopMonitoring
        case liveModifiersChanged(ShortcutModifiers)
        case recorded(BackwardShortcut)
        case validationError(ShortcutValidationError)
        case cancelled
        case endedRecording
    }

    struct Transition: Equatable, Sendable {
        var wasActive: Bool
        var consumeEvent: Bool
        var effects: [Effect]
    }

    private(set) var isActive = false
    private(set) var liveModifiers: ShortcutModifiers = []

    @discardableResult
    mutating func handle(_ event: Event) -> Transition {
        switch event {
        case .start:
            guard !isActive else {
                return Transition(wasActive: true, consumeEvent: false, effects: [])
            }
            isActive = true
            liveModifiers = []
            return Transition(wasActive: false, consumeEvent: false, effects: [.startMonitoring])

        case .stop:
            guard isActive else {
                return Transition(wasActive: false, consumeEvent: false, effects: [])
            }
            isActive = false
            liveModifiers = []
            return Transition(wasActive: true, consumeEvent: false,
                              effects: [.stopMonitoring, .liveModifiersChanged([])])

        case .resignedFirstResponder, .removedFromWindow, .windowResignedKey:
            return cancelTransition(consumeEvent: false)

        case let .mouseDown(insideView):
            return cancelTransition(consumeEvent: insideView)

        case let .flagsChanged(modifiers):
            guard isActive else {
                return Transition(wasActive: false, consumeEvent: false, effects: [])
            }
            liveModifiers = modifiers
            return Transition(wasActive: true, consumeEvent: false,
                              effects: [.liveModifiersChanged(modifiers)])

        case let .keyDown(keyCode, modifiers, isRepeat, reservedLayoutKeyCodes):
            return handleKeyDown(keyCode: keyCode, modifiers: modifiers, isRepeat: isRepeat,
                                 reservedLayoutKeyCodes: reservedLayoutKeyCodes)
        }
    }

    private mutating func cancelTransition(consumeEvent: Bool) -> Transition {
        guard isActive else {
            return Transition(wasActive: false, consumeEvent: false, effects: [])
        }
        isActive = false
        liveModifiers = []
        return Transition(wasActive: true, consumeEvent: consumeEvent,
                          effects: [.stopMonitoring, .liveModifiersChanged([]), .cancelled, .endedRecording])
    }

    private mutating func handleKeyDown(
        keyCode: UInt32,
        modifiers: ShortcutModifiers,
        isRepeat: Bool,
        reservedLayoutKeyCodes: Set<UInt32>
    ) -> Transition {
        guard isActive else {
            return Transition(wasActive: false, consumeEvent: false, effects: [])
        }
        if isRepeat {
            return Transition(wasActive: true, consumeEvent: true, effects: [])
        }
        if modifiers.isEmpty {
            if keyCode == BackwardShortcut.escapeKeyCode {
                return cancelTransition(consumeEvent: true)
            }
            if keyCode == ShortcutFormatting.deleteKeyCode || keyCode == ShortcutFormatting.forwardDeleteKeyCode {
                isActive = false
                liveModifiers = []
                return Transition(wasActive: true, consumeEvent: true,
                                  effects: [.stopMonitoring, .liveModifiersChanged([]), .recorded(.disabled),
                                            .endedRecording])
            }
        }
        guard modifiers.contains(.command) else {
            return Transition(wasActive: true, consumeEvent: true,
                              effects: [.validationError(.missingCommand)])
        }
        let candidate = BackwardShortcut.Key(
            keyCode: keyCode,
            shift: modifiers.contains(.shift),
            option: modifiers.contains(.option),
            control: modifiers.contains(.control)
        )
        if BackwardShortcut.isReserved(candidate, reservedLayoutKeyCodes: reservedLayoutKeyCodes) {
            return Transition(wasActive: true, consumeEvent: true,
                              effects: [.validationError(.reserved)])
        }
        isActive = false
        liveModifiers = []
        return Transition(wasActive: true, consumeEvent: true,
                          effects: [.stopMonitoring, .liveModifiersChanged([]), .recorded(.key(candidate)),
                                    .endedRecording])
    }
}
