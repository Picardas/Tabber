import AppKit
import Carbon.HIToolbox
import Dispatch
import Foundation
import SwiftUI
#if canImport(Tabber) && !SWIFT_PACKAGE
@testable import Tabber
#endif

/// Formats virtual key codes on the active keyboard layout and resolves reserved session keys.
enum ShortcutLayout {
    /// Display string for a configured `BackwardShortcut` (e.g. `"⌘`"` or `"⌘§"`).
    static func displayString(for shortcut: BackwardShortcut) -> String {
        ShortcutFormatting.displayString(
            for: shortcut,
            noneLabel: String(localized: "None", table: SettingsHost.table, bundle: SettingsHost.bundle,
                              comment: "Shown in the Cycle backward shortcut button when no extra backward shortcut is set."),
            spaceLabel: spaceLabel,
            layoutCharacter: layoutCharacter(for:),
            fallbackLabel: {
                String(localized: "Key \(Int($0))", table: SettingsHost.table, bundle: SettingsHost.bundle,
                       comment: "Fallback keycap label when a virtual key code has no layout character; the argument is the key code.")
            }
        )
    }

    /// Layout-resolved virtual key codes for Tabber's own session letters/punctuation (Q, H, W, `,`, M).
    static func reservedLayoutKeyCodes() -> Set<UInt32> {
        let translators = layoutTranslators(action: UInt16(kUCKeyActionDown))
        let characters: [Character] = ["q", "h", "w", ",", "m"]
        var codes = Set<UInt32>()
        for character in characters {
            let wanted = String(character).lowercased()
            if let code = translators.lazy.compactMap({ translate in
                (0..<BackwardShortcut.maxKeyCode).first { translate($0)?.lowercased() == wanted }
            }).first {
                codes.insert(code)
            }
        }
        return codes
    }

    /// Human-readable keycap label for virtual `keyCode`.
    static func keyLabel(for keyCode: UInt32) -> String {
        ShortcutFormatting.keyLabel(
            for: keyCode,
            spaceLabel: spaceLabel,
            layoutCharacter: layoutCharacter(for:),
            fallbackLabel: {
                String(localized: "Key \(Int($0))", table: SettingsHost.table, bundle: SettingsHost.bundle,
                       comment: "Fallback keycap label when a virtual key code has no layout character; the argument is the key code.")
            }
        )
    }

    private static var spaceLabel: String {
        String(localized: "Space", table: SettingsHost.table, bundle: SettingsHost.bundle,
               comment: "Key label for the Space key in a shortcut.")
    }

    private static func layoutCharacter(for keyCode: UInt32) -> String? {
        for translate in layoutTranslators(action: UInt16(kUCKeyActionDisplay)) {
            guard let text = translate(keyCode), ShortcutFormatting.isPrintableLayoutCharacter(text) else {
                continue
            }
            return text
        }
        return nil
    }

    private static func layoutTranslators(action: UInt16) -> [(UInt32) -> String?] {
        let sources = [TISCopyCurrentKeyboardLayoutInputSource,
                       TISCopyCurrentASCIICapableKeyboardLayoutInputSource]
        return sources.compactMap { copySource -> ((UInt32) -> String?)? in
            guard let source = copySource()?.takeRetainedValue(),
                  let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
            else { return nil }
            let layoutData = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
            let keyboardType = UInt32(LMGetKbdType())
            return { keyCode in
                layoutData.withUnsafeBytes { bytes -> String? in
                    guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self)
                    else { return nil }
                    var deadKeyState: UInt32 = 0
                    var characters = [UniChar](repeating: 0, count: 4)
                    var length = 0
                    let status = UCKeyTranslate(layout, UInt16(keyCode), action,
                                                UInt32((cmdKey >> 8) & 0xFF), keyboardType,
                                                OptionBits(1 << kUCKeyTranslateNoDeadKeysBit),
                                                &deadKeyState, characters.count, &length, &characters)
                    guard status == noErr, length > 0 else { return nil }
                    return String(utf16CodeUnits: characters, count: length)
                }
            }
        }
    }
}

/// Interactive shortcut recorder pill matching native macOS Settings controls.
struct ShortcutRecorder: View {
    let shortcut: BackwardShortcut
    let onChange: (BackwardShortcut) -> Void
    let onRecordingChange: (Bool) -> Void
    let onValidationError: (ShortcutValidationError?) -> Void

    @State private var isRecording = false
    @State private var liveModifiers: ShortcutModifiers = []
    @State private var layoutRevision = 0
    @State private var inputSourceObserver: NSObjectProtocol?

    var body: some View {
        HStack(spacing: 6) {
            if shortcut != .default {
                Button {
                    stopRecording()
                    onValidationError(nil)
                    onChange(.default)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .contentShape(Circle())
                .help(String(localized: "Reset to default", table: SettingsHost.table, bundle: SettingsHost.bundle,
                             comment: "Tooltip and VoiceOver label: resets the backward-cycling shortcut to ⌘`."))
                .accessibilityLabel(String(localized: "Reset to default",
                                           table: SettingsHost.table, bundle: SettingsHost.bundle,
                                           comment: "Tooltip and VoiceOver label: resets the backward-cycling shortcut to ⌘`."))
            }
            Button {
                toggleRecording()
            } label: {
                Text(buttonLabel)
                    .monospacedDigit()
                    .foregroundStyle(isRecording || shortcut != .disabled ? .primary : .secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .frame(minWidth: 74)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isRecording ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.14))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(isRecording ? Color.accentColor : Color.secondary.opacity(0.28),
                                          lineWidth: isRecording ? 1.5 : 0.5)
                    )
            }
            .buttonStyle(.borderless)
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .background(
                ShortcutCaptureBridge(
                    isRecording: $isRecording,
                    onRecord: { newShortcut in
                        onValidationError(nil)
                        onChange(newShortcut)
                    },
                    onCancel: {
                        onValidationError(nil)
                    },
                    onValidationError: onValidationError,
                    onLiveModifiersChange: { liveModifiers = $0 }
                )
            )
            .accessibilityLabel(String(localized: "Cycle backward shortcut",
                                       table: SettingsHost.table, bundle: SettingsHost.bundle,
                                       comment: "VoiceOver label for the Cycle backward shortcut button."))
            .accessibilityValue(accessibilityValue)
            .accessibilityHint(isRecording
                               ? String(localized: "Press a key combination with ⌘, or Delete to clear",
                                        table: SettingsHost.table, bundle: SettingsHost.bundle,
                                        comment: "VoiceOver hint for the Cycle backward shortcut button while recording.")
                               : "")
        }
        .onChange(of: isRecording) { _, recording in
            if !recording { liveModifiers = [] }
            onRecordingChange(recording)
        }
        .onAppear {
            let center = DistributedNotificationCenter.default()
            inputSourceObserver = center.addObserver(
                forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated { layoutRevision &+= 1 }
            }
        }
        .onDisappear {
            if let inputSourceObserver {
                DistributedNotificationCenter.default().removeObserver(inputSourceObserver)
                self.inputSourceObserver = nil
            }
            if isRecording {
                isRecording = false
                liveModifiers = []
                onRecordingChange(false)
            }
        }
    }

    private var buttonLabel: String {
        _ = layoutRevision
        if isRecording {
            return liveModifiers.isEmpty
                ? String(localized: "Type shortcut", table: SettingsHost.table, bundle: SettingsHost.bundle,
                         comment: "Shown in the Cycle backward shortcut button while listening for a new shortcut.")
                : ShortcutFormatting.modifierSymbols(for: liveModifiers) + "…"
        }
        return ShortcutLayout.displayString(for: shortcut)
    }

    private var accessibilityValue: String {
        isRecording
            ? String(localized: "Type shortcut", table: SettingsHost.table, bundle: SettingsHost.bundle,
                     comment: "Shown in the Cycle backward shortcut button while listening for a new shortcut.")
            : ShortcutLayout.displayString(for: shortcut)
    }

    private func toggleRecording() {
        onValidationError(nil)
        isRecording.toggle()
    }

    private func stopRecording() {
        if isRecording { isRecording = false }
        liveModifiers = []
    }
}

/// Hosts an `NSView` responder and local event monitor while `isRecording` is true so key
/// presses (including ⌘Q / ⌘W / ⎋) are captured before menu equivalents or window actions.
private struct ShortcutCaptureBridge: NSViewRepresentable {
    @Binding var isRecording: Bool
    let onRecord: (BackwardShortcut) -> Void
    let onCancel: () -> Void
    let onValidationError: (ShortcutValidationError?) -> Void
    let onLiveModifiersChange: (ShortcutModifiers) -> Void

    func makeNSView(context: Context) -> ShortcutCaptureNSView {
        let view = ShortcutCaptureNSView()
        syncCallbacks(on: view)
        return view
    }

    func updateNSView(_ nsView: ShortcutCaptureNSView, context: Context) {
        syncCallbacks(on: nsView)
        nsView.setRecording(isRecording)
    }

    private func syncCallbacks(on view: ShortcutCaptureNSView) {
        view.onRecord = onRecord
        view.onCancel = onCancel
        view.onValidationError = onValidationError
        view.onLiveModifiersChange = onLiveModifiersChange
        view.onEndRecording = { [self] in
            if isRecording { isRecording = false }
        }
    }
}

final class ShortcutCaptureNSView: NSView {
    var onRecord: ((BackwardShortcut) -> Void)?
    var onCancel: (() -> Void)?
    var onValidationError: ((ShortcutValidationError?) -> Void)?
    var onLiveModifiersChange: ((ShortcutModifiers) -> Void)?
    var onEndRecording: (() -> Void)?

    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var capture = ShortcutCaptureState()

    var isRecordingActive: Bool { capture.isActive }
    var hasActiveMonitor: Bool { monitor != nil || resignObserver != nil }

    override var acceptsFirstResponder: Bool { capture.isActive }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            let transition = capture.handle(.removedFromWindow)
            apply(transition, deferCallbacks: true)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func resignFirstResponder() -> Bool {
        let transition = capture.handle(.resignedFirstResponder)
        apply(transition, deferCallbacks: true)
        return super.resignFirstResponder()
    }

    func setRecording(_ recording: Bool) {
        let transition = capture.handle(recording ? .start : .stop)
        if recording && !transition.wasActive {
            guard let window, window.makeFirstResponder(self) else {
                let rollback = capture.handle(.resignedFirstResponder)
                apply(rollback, deferCallbacks: true)
                return
            }
        }
        apply(transition, deferCallbacks: !recording)
    }

    private func installMonitoring() {
        removeMonitoring()
        if let window {
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let transition = self.capture.handle(.windowResignedKey)
                    self.apply(transition)
                }
            }
        }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            self?.handle(event) ?? event
        }
    }

    private func removeMonitoring() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
    }

    @discardableResult
    func handle(_ event: NSEvent) -> NSEvent? {
        guard capture.isActive else { return event }
        let transition: ShortcutCaptureState.Transition
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            let inside = if let window, event.window === window {
                bounds.contains(convert(event.locationInWindow, from: nil))
            } else {
                false
            }
            transition = capture.handle(.mouseDown(insideView: inside))

        case .flagsChanged:
            transition = capture.handle(.flagsChanged(ShortcutModifiers(event.modifierFlags)))

        case .keyDown:
            transition = capture.handle(.keyDown(
                keyCode: UInt32(event.keyCode),
                modifiers: ShortcutModifiers(event.modifierFlags),
                isRepeat: event.isARepeat,
                reservedLayoutKeyCodes: ShortcutLayout.reservedLayoutKeyCodes()
            ))

        default:
            return event
        }
        apply(transition)
        return transition.consumeEvent ? nil : event
    }

    private func apply(_ transition: ShortcutCaptureState.Transition, deferCallbacks: Bool = false) {
        var deferred: [ShortcutCaptureState.Effect] = []
        for effect in transition.effects {
            switch effect {
            case .startMonitoring:
                installMonitoring()
            case .stopMonitoring:
                removeMonitoring()
            case .validationError:
                NSSound.beep()
                if deferCallbacks {
                    deferred.append(effect)
                } else {
                    dispatchCallback(effect)
                }
            case .liveModifiersChanged, .recorded, .cancelled, .endedRecording:
                if deferCallbacks {
                    deferred.append(effect)
                } else {
                    dispatchCallback(effect)
                }
            }
        }
        if !deferred.isEmpty {
            let onRecord = self.onRecord
            let onCancel = self.onCancel
            let onValidationError = self.onValidationError
            let onLiveModifiersChange = self.onLiveModifiersChange
            let onEndRecording = self.onEndRecording
            DispatchQueue.main.async {
                for effect in deferred {
                    Self.dispatchCallback(
                        effect,
                        onRecord: onRecord,
                        onCancel: onCancel,
                        onValidationError: onValidationError,
                        onLiveModifiersChange: onLiveModifiersChange,
                        onEndRecording: onEndRecording
                    )
                }
            }
        }
    }

    private func dispatchCallback(_ effect: ShortcutCaptureState.Effect) {
        Self.dispatchCallback(
            effect,
            onRecord: onRecord,
            onCancel: onCancel,
            onValidationError: onValidationError,
            onLiveModifiersChange: onLiveModifiersChange,
            onEndRecording: onEndRecording
        )
    }

    private static func dispatchCallback(
        _ effect: ShortcutCaptureState.Effect,
        onRecord: ((BackwardShortcut) -> Void)?,
        onCancel: (() -> Void)?,
        onValidationError: ((ShortcutValidationError?) -> Void)?,
        onLiveModifiersChange: ((ShortcutModifiers) -> Void)?,
        onEndRecording: (() -> Void)?
    ) {
        switch effect {
        case let .liveModifiersChanged(modifiers):
            onLiveModifiersChange?(modifiers)
        case let .recorded(shortcut):
            onRecord?(shortcut)
        case let .validationError(error):
            onValidationError?(error)
        case .cancelled:
            onCancel?()
        case .endedRecording:
            onEndRecording?()
        case .startMonitoring, .stopMonitoring:
            break
        }
    }
}

private extension ShortcutModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        var result: ShortcutModifiers = []
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.command) { result.insert(.command) }
        self = result
    }
}
