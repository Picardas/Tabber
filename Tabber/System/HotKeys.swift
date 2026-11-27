import Carbon.HIToolbox
import CoreFoundation
import Foundation
import os

/// What a registered hot key stands for.
enum HotKeyAction: Hashable {
    /// ⌘⇥ and ⌘⇧⇥.
    case next, previous
    /// A key taken only while the switcher is open (`SessionKeys`).
    case session(SessionKeys.Action)
}

/// Global shortcuts through Carbon hot keys, which need no permission.
/// Carbon doesn't repeat a held hot key; `onRelease` lets the caller do it.
final class HotKeys {
    /// Called on the main thread when a registered key goes down.
    var onPress: ((HotKeyAction) -> Void)?
    /// Called on the main thread when a registered key comes up.
    var onRelease: ((HotKeyAction) -> Void)?

    /// Dependencies injected for testing without touching live Carbon hot keys or global defaults.
    struct Hooks {
        var installEventHandler: (HotKeys) -> Void = { instance in
            var types = [
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
            ]
            // Lives as long as the app, so the unretained pointer stays valid.
            let status = InstallEventHandler(GetEventDispatcherTarget(), hotKeyHandler, types.count, &types,
                                             Unmanaged.passUnretained(instance).toOpaque(), nil)
            if status != noErr { HotKeys.log.error("InstallEventHandler failed: \(status, privacy: .public)") }
        }
        var registerEventHotKey: (
            _ keyCode: UInt32, _ modifiers: UInt32, _ id: EventHotKeyID, _ options: OptionBits
        ) -> (status: OSStatus, ref: EventHotKeyRef?) = { keyCode, modifiers, id, options in
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(keyCode, modifiers, id, GetEventDispatcherTarget(), options, &ref)
            return (status, ref)
        }
        var unregisterEventHotKey: (EventHotKeyRef) -> Void = { UnregisterEventHotKey($0) }
        var windowCycleHotKey: () -> (keyCode: UInt32, modifiers: UInt32)? = {
            NativeSwitcher.windowCycleHotKey()
        }
        var suspendWindowCycleHotKey: (
            _ reason: WindowCycleSuspensionReason, _ bindings: [SessionKeys.Binding]?
        ) -> Bool = { reason, bindings in
            NativeSwitcher.suspendWindowCycleHotKeyIfNeeded(for: reason, matching: bindings)
        }
        var restoreWindowCycleHotKey: (_ reason: WindowCycleSuspensionReason?) -> Void = { reason in
            NativeSwitcher.restoreWindowCycleHotKey(for: reason)
        }
        var layoutTranslators: (() -> [(UInt32) -> String?])?
    }

    /// One registered key: what it stands for, and Carbon's handle to unregister it.
    private struct Registration {
        var action: HotKeyAction
        var ref: EventHotKeyRef
    }

    /// Every registered key, by the ID Carbon passes back.
    private var registered: [UInt32: Registration] = [:]
    /// ⌘⇥ and ⌘⇧⇥'s IDs while registered.
    private var switcherIDs: [UInt32] = []
    /// The session keys' IDs while a session is open.
    private var sessionIDs: [UInt32] = []
    /// The next registration's ID; never reused within a run.
    private var nextID: UInt32 = 1
    /// Session keys found held by another app, reported once each.
    private var reportedFailures: Set<[Int]> = []
    private let store: any KeyValueStore
    private let hooks: Hooks
    static let signature: OSType = 0x5442_4252 // "TBBR"
    private static let log = Logger(category: "HotKeys")

    var registeredCount: Int { registered.count }
    var hasSwitcherRegistration: Bool { !switcherIDs.isEmpty }
    var hasSessionRegistration: Bool { !sessionIDs.isEmpty }

    init(store: any KeyValueStore = UserDefaults.standard, hooks: Hooks = Hooks()) {
        self.store = store
        self.hooks = hooks
        hooks.installEventHandler(self)
    }

    /// ⌘⇥ and ⌘⇧⇥, both or neither.
    func registerSwitcher() -> Bool {
        guard switcherIDs.isEmpty else { return true }
        let ids = [register(.next, keyCode: kVK_Tab, modifiers: cmdKey, allowShared: true),
                   register(.previous, keyCode: kVK_Tab, modifiers: cmdKey | shiftKey, allowShared: true)]
            .compactMap(\.self)
        switcherIDs = ids
        guard ids.count == 2 else {
            unregisterSwitcher()
            return false
        }
        return true
    }

    /// Lets ⌘⇥ and ⌘⇧⇥ go.
    func unregisterSwitcher() {
        unregister(switcherIDs)
        switcherIDs = []
    }

    /// Each key on its own, so one another app holds doesn't cost the others.
    func registerSession(layoutStyle: WindowsLayoutStyle = .icons, store: (any KeyValueStore)? = nil) {
        guard sessionIDs.isEmpty else { return }
        let codes = layoutKeyCodes()
        let activeStore = store ?? self.store
        let backwardShortcut = BackwardShortcut(preference: activeStore.storedString(forKey: PrefKey.backwardShortcut))
        let bindings = SessionKeys.bindings(quitKeyCode: codes.quit, hideKeyCode: codes.hide,
                                            closeKeyCode: codes.close, settingsKeyCode: codes.settings,
                                            backwardShortcut: backwardShortcut,
                                            layoutStyle: layoutStyle,
                                            swallowKeyCodes: codes.swallowed)
        let backwardBindings = bindings.filter { $0.action == .previous && $0.keyCode != SessionKeys.tabKeyCode }
        let windowCycleHotKey = backwardBindings.isEmpty ? nil : hooks.windowCycleHotKey()
        let suspendedWindowCycle = hooks.suspendWindowCycleHotKey(.session, backwardBindings)
        sessionIDs = bindings.compactMap { binding in
            var modifiers = cmdKey
            if binding.shift { modifiers |= shiftKey }
            if binding.option { modifiers |= optionKey }
            if binding.control { modifiers |= controlKey }
            let allowShared = SessionKeys.allowsSharedRegistration(for: binding,
                                                                   windowCycleHotKey: windowCycleHotKey,
                                                                   suspendedWindowCycle: suspendedWindowCycle)
            return register(.session(binding.action), keyCode: Int(binding.keyCode), modifiers: modifiers,
                            allowShared: allowShared)
        }
    }

    /// Q, H, W, `,` and the swallowed letters' key codes on one keyboard layout.
    private struct LayoutKeyCodes {
        /// The layouts they were worked out for (`currentLayoutID()`).
        var source: String
        var quit: UInt32?
        var hide: UInt32?
        var close: UInt32?
        var settings: UInt32?
        var swallowed: [UInt32]
    }
    /// The last layout's key codes, reused while the layout stays the same.
    private var layoutCache: LayoutKeyCodes?

    /// Q, H, W, `,` and the swallowed letters on the current layout, worked out once per
    /// layout (up to 128 lookups per letter) rather than at every ⌘⇥.
    private func layoutKeyCodes() -> LayoutKeyCodes {
        let source = hooks.layoutTranslators == nil ? Self.currentLayoutID() : "injected"
        if let layoutCache, layoutCache.source == source { return layoutCache }
        let translators = hooks.layoutTranslators?() ?? Self.layoutTranslators()
        let code = { (character: Character) in
            translators.lazy.compactMap { SessionKeys.keyCode(for: character, translate: $0) }.first
        }
        let codes = LayoutKeyCodes(source: source, quit: code(SessionKeys.quitCharacter),
                                   hide: code(SessionKeys.hideCharacter), close: code(SessionKeys.closeCharacter),
                                   settings: code(SessionKeys.settingsCharacter),
                                   swallowed: SessionKeys.swallowedCharacters.compactMap(code))
        layoutCache = codes
        return codes
    }

    /// The current and the ASCII-capable layouts' IDs, which together decide the key codes.
    private static func currentLayoutID() -> String {
        [TISCopyCurrentKeyboardLayoutInputSource, TISCopyCurrentASCIICapableKeyboardLayoutInputSource]
            .map { copy -> String in
                guard let source = copy()?.takeRetainedValue(),
                      let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
                else { return "?" }
                return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
            }
            .joined(separator: "|")
    }

    /// Lets the session keys go, as a session ends.
    func unregisterSession() {
        unregister(sessionIDs)
        sessionIDs = []
        hooks.restoreWindowCycleHotKey(.session)
    }

    /// Session keys are exclusive unless symbolic hot key 27 was suspended for the backward
    /// key; shared on a third-party key would let a press also reach the other app.
    private func register(_ action: HotKeyAction, keyCode: Int, modifiers: Int, allowShared: Bool) -> UInt32? {
        let id = nextID
        nextID &+= 1
        let keyID = EventHotKeyID(signature: Self.signature, id: id)
        let register = { (options: Int) in
            self.hooks.registerEventHotKey(UInt32(keyCode), UInt32(modifiers), keyID, OptionBits(options))
        }
        var result = register(kEventHotKeyExclusive)
        // macOS keeps its own hold on ⌘⇥ (and ⌘` while symbolic hot key 27 is suspended),
        // so an exclusive registration fails with eventHotKeyExistsErr; a shared one works.
        if allowShared && result.status == eventHotKeyExistsErr { result = register(0) }
        guard result.status == noErr, let ref = result.ref else {
            // ⌘⇥ itself failing matters every time. A session key another app holds (say a
            // window manager's ⌥⌘←) fails at every ⌘⇥: written to disk once per key, then debug.
            let isSessionKey = if case .session = action { true } else { false }
            if !isSessionKey {
                Self.log.error("""
                    RegisterEventHotKey \(keyCode, privacy: .public) \(modifiers, privacy: .public) \
                    failed: \(result.status, privacy: .public)
                    """)
            } else if reportedFailures.insert([keyCode, modifiers]).inserted {
                Self.log.notice("""
                    Session key \(keyCode, privacy: .public) \(modifiers, privacy: .public) is held by another \
                    app (\(result.status, privacy: .public)); it reaches that app
                    """)
            } else {
                Self.log.debug("""
                    Session key \(keyCode, privacy: .public) \(modifiers, privacy: .public) still held elsewhere
                    """)
            }
            return nil
        }
        registered[id] = Registration(action: action, ref: ref)
        return id
    }

    /// Unregisters the keys with these IDs.
    private func unregister(_ ids: [UInt32]) {
        for id in ids {
            if let registration = registered.removeValue(forKey: id) { hooks.unregisterEventHotKey(registration.ref) }
        }
    }

    /// Passes a key Carbon reported to `onPress` or `onRelease`; false if it isn't one of Tabber's.
    func handle(_ id: EventHotKeyID, pressed: Bool) -> Bool {
        guard id.signature == Self.signature, let action = registered[id.id]?.action else { return false }
        (pressed ? onPress : onRelease)?(action)
        return true
    }

    /// What each key types with ⌘ held, which is what "Dvorak – QWERTY ⌘"
    /// style layouts change: on the current layout, then on the ASCII-capable
    /// one that non-Latin layouts use for shortcuts.
    private static func layoutTranslators() -> [(UInt32) -> String?] {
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
                    let status = UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDown),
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

/// Carbon's event handler for hot keys; called on the main thread, from the main run loop.
private nonisolated func hotKeyHandler(_ next: EventHandlerCallRef?, _ event: EventRef?,
                                       _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                   EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard status == noErr else { return status }
    let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
    let hotKeys = Unmanaged<HotKeys>.fromOpaque(userData)
    // Never expected off the main thread; passing the event on beats a trap (which
    // would leave ⌘⇥ dead until Tabber is opened again).
    guard Thread.isMainThread else { return OSStatus(eventNotHandledErr) }
    let handled = MainActor.assumeIsolated {
        hotKeys.takeUnretainedValue().handle(id, pressed: pressed)
    }
    return handled ? noErr : OSStatus(eventNotHandledErr)
}
