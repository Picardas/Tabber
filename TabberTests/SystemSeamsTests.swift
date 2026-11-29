// APP_ONLY: requires full Tabber app host

import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Darwin
import Dispatch
import Foundation
import Synchronization
import Testing
@testable import Tabber

/// Unit tests for System adapters (`WindowSpaces`, `WindowTags`, `AXWindowID`, `AXRemoteElement`,
/// `ScrollTap`, `HotKeys`, `QuitRequest`, `WindowDetails.close`, `AppActivator`).
/// Host-safety invariants: never registers live global hot keys, never calls live HK 27 CGS setters,
/// never mutates `UserDefaults.standard`, never prompts for TCC, and tears down all test objects in `defer`.
@Suite struct SystemSeamsTests {
    // MARK: - Kill switches via MemoryStore

    @Test func allSixKillSwitchesDisableAdaptersViaMemoryStore() {
        let store = MemoryStore()
        store.set(true, forKey: PrefKey.disablePrivateSpaces)
        store.set(true, forKey: PrefKey.disableWindowTags)
        store.set(true, forKey: PrefKey.disableAXWindowID)
        store.set(true, forKey: PrefKey.disableAXRemoteWindows)
        store.set(true, forKey: PrefKey.disableScrollTap)
        store.set(true, forKey: PrefKey.disableDockGlass)

        // 1. WindowSpaces (`switcher.disablePrivateSpaces`)
        #expect(!WindowSpaces.isAvailable(store: store))
        let timed = WindowSpaces.timedSnapshot(store: store)
        #expect(timed.snapshot == nil)

        // 2. WindowTags (`switcher.disableWindowTags`)
        #expect(WindowTags.gateStatus(store: store) == .disabled)
        #expect(!WindowTags.isAvailable(store: store))

        // 3. AXWindowID (`switcher.disableAXWindowID`)
        #expect(AXWindowID.status(store: store) == .disabled)
        #expect(!AXWindowID.isAvailable(store: store))

        // 4. AXRemoteElement (`switcher.disableAXRemoteWindows`)
        #expect(AXRemoteElement.status(store: store) == .disabled)
        #expect(!AXRemoteElement.isAvailable(store: store))

        // 5. ScrollTap (`switcher.disableScrollTap`)
        #expect(ScrollTap.isDisabled(store: store))
        let tap = ScrollTap(store: store, isTrusted: { true })
        defer { tap.tearDown() }
        #expect(!tap.enable())

        // 6. DockGlass (`switcher.disableDockGlass`)
        let dockDecision = DockGlassGate.decide(
            osMajor: MacOS.major,
            switchedOff: store.storedBool(forKey: PrefKey.disableDockGlass),
            pending: nil,
            build: "test-build"
        )
        #expect(dockDecision == .switchedOff)
    }

    @Test func axRemoteElementPropagatesAXWindowIDKillSwitchFromSameStore() {
        let store = MemoryStore()
        store.set(true, forKey: PrefKey.disableAXWindowID)
        store.set(false, forKey: PrefKey.disableAXRemoteWindows)

        let expected: AXRemoteWindowsGate.Status =
            AXRemoteWindowsGate.isSupported(osMajor: MacOS.major) ? .noWindowIDs : .untestedMacOS
        #expect(AXRemoteElement.status(store: store) == expected)
        #expect(!AXRemoteElement.isAvailable(store: store))
    }

    @Test func scrollTapEnableReturnsFalseWithoutTCCPromptWhenUntrusted() {
        let store = MemoryStore()
        let tap = ScrollTap(store: store, isTrusted: { false })
        defer { tap.tearDown() }
        #expect(!tap.enable())
    }

    // MARK: - Synthetic CGEvent scroll handling & ScrollTapShared concurrency

    @Test func scrollTapSharedHandlesSyntheticScrollEvents() throws {
        let delivered = Mutex<[ScrollStepper.Input]>([])
        let trips = Mutex(0)
        let shared = ScrollTapShared(
            deliver: { input in delivered.withLock { $0.append(input) } },
            onTrip: { trips.withLock { $0 += 1 } }
        )
        defer { shared.stop() }

        let scrollEvent = try #require(
            CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -2, wheel2: 0, wheel3: 0)
        )
        let otherEvent = try #require(
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: .zero, mouseButton: .left)
        )

        // Not wanted -> passes through without asking commandDown or delivering.
        var askedCommand = false
        let passUnwanted = shared.handle(type: .scrollWheel, event: scrollEvent) {
            askedCommand = true
            return true
        }
        #expect(passUnwanted != nil)
        #expect(!askedCommand)
        let emptyBefore = delivered.withLock(\.isEmpty)
        #expect(emptyBefore)

        // Wanted + command up -> passes through without delivering.
        shared.setWanted(true)
        let passNoCmd = shared.handle(type: .scrollWheel, event: scrollEvent) { false }
        #expect(passNoCmd != nil)
        let emptyAfterNoCmd = delivered.withLock(\.isEmpty)
        #expect(emptyAfterNoCmd)

        // Wanted + command down -> swallowed and delivered as ScrollStepper.Input.
        let swallowed = shared.handle(type: .scrollWheel, event: scrollEvent) { true }
        #expect(swallowed == nil)
        let inputs = delivered.withLock { $0 }
        #expect(inputs.count == 1)
        #expect(inputs.first?.deltaY == -2)
        #expect(inputs.first?.precise == false)

        // Non-scroll event -> always passes through.
        let otherPass = shared.handle(type: .mouseMoved, event: otherEvent) { true }
        #expect(otherPass != nil)
        #expect(delivered.withLock(\.count) == 1)

        // Tap-disabled events: reenable twice, trip on third.
        #expect(shared.handle(type: .tapDisabledByTimeout, event: otherEvent) { false } != nil)
        #expect(!shared.isTripped)
        #expect(shared.handle(type: .tapDisabledByUserInput, event: otherEvent) { false } != nil)
        #expect(!shared.isTripped)
        #expect(shared.handle(type: .tapDisabledByTimeout, event: otherEvent) { false } != nil)
        #expect(shared.isTripped)
        #expect(!shared.isWanted)
        #expect(trips.withLock { $0 } == 1)

        // After trip, scroll passes through even if command is down.
        let afterTrip = shared.handle(type: .scrollWheel, event: scrollEvent) { true }
        #expect(afterTrip != nil)
        #expect(delivered.withLock(\.count) == 1)
    }

    @Test func scrollTapSharedConcurrentEnableDisableCallbackIsTSanClean() async {
        let deliveredCount = Mutex(0)
        let tripCount = Mutex(0)
        let shared = ScrollTapShared(
            deliver: { _ in deliveredCount.withLock { $0 += 1 } },
            onTrip: { tripCount.withLock { $0 += 1 } }
        )
        defer { shared.stop() }

        await runConcurrentScrollTapRace(shared: shared)
        shared.stop()
        #expect(!shared.isWanted)
        #expect(tripCount.withLock { $0 } <= 1)
    }

    // MARK: - QuitRequest, WindowDetails.close, and AppActivator safety guards

    @Test func quitRequestRejectsOwnPIDAndStaleGeneration() async {
        let gen1 = QuitRequest.newGeneration()
        let ownOutcome = await withCheckedContinuation { continuation in
            QuitRequest.quit(pid: getpid(), generation: gen1) { outcome in
                continuation.resume(returning: outcome)
            }
        }
        #expect(ownOutcome == .failed)

        let gen2 = QuitRequest.newGeneration()
        #expect(gen2 != gen1)
        let staleOutcome = await withCheckedContinuation { continuation in
            QuitRequest.quit(pid: 1, generation: gen1) { outcome in
                continuation.resume(returning: outcome)
            }
        }
        #expect(staleOutcome == .stale)

        let nonexistentOutcome = await withCheckedContinuation { continuation in
            QuitRequest.quit(pid: 999_999, generation: gen2) { outcome in
                continuation.resume(returning: outcome)
            }
        }
        #expect(nonexistentOutcome == .stale)
    }

    @Test func windowDetailsCloseRejectsStaleGenerationAndMissingPID() async {
        let gen1 = QuitRequest.newGeneration()
        WindowDetails.setCloseGeneration(gen1)
        let gen2 = QuitRequest.newGeneration()
        WindowDetails.setCloseGeneration(gen2)
        defer { WindowDetails.setCloseGeneration(QuitRequest.newGeneration()) }

        let dummyWindow = WindowInfo(ownerPID: 999_999, bounds: CGRect(x: 0, y: 0, width: 200, height: 200),
                                     isOnscreen: true, number: 1)

        let staleOutcome = await withCheckedContinuation { continuation in
            WindowDetails.close(dummyWindow, generation: gen1) { outcome in
                continuation.resume(returning: outcome)
            }
        }
        #expect(staleOutcome == .stale)

        let missingPIDOutcome = await withCheckedContinuation { continuation in
            WindowDetails.close(dummyWindow, generation: gen2) { outcome in
                continuation.resume(returning: outcome)
            }
        }
        #expect(missingPIDOutcome == .stale)
    }

    @Test func appActivatorIgnoresOwnPIDAndCancelPendingIsSafe() {
        let activator = AppActivator()
        defer { activator.cancelPending() }

        let selfApp = NSRunningApplication.current
        activator.activate(selfApp, restore: .unhide, trusted: false)
        activator.hide(selfApp)
        activator.cancelPending()
        activator.cancelPending()
    }

    // MARK: - HotKeys seams (zero live Carbon hot keys or HK 27 calls)

    @Test func hotKeysRollsBackPartialSwitcherRegistrationOnFailure() {
        let harness = HotKeysHarness()
        var callIndex = 0
        let ref1 = OpaquePointer(bitPattern: 101)!
        harness.onRegister = { _, _, _, _ in
            callIndex += 1
            if callIndex == 1 { return (noErr, ref1) }
            return (OSStatus(eventHotKeyExistsErr), nil)
        }

        let hotKeys = harness.makeHotKeys()
        #expect(!hotKeys.registerSwitcher())
        #expect(!hotKeys.hasSwitcherRegistration)
        #expect(hotKeys.registeredCount == 0)
        #expect(harness.unregisteredRefs == [ref1])
    }

    @Test func hotKeysSwitcherFallsBackToSharedRegistrationOnExistsError() {
        let harness = HotKeysHarness()
        harness.onRegister = { _, _, id, options in
            if options == OptionBits(kEventHotKeyExclusive) {
                return (OSStatus(eventHotKeyExistsErr), nil)
            }
            return (noErr, OpaquePointer(bitPattern: Int(id.id) + 1000)!)
        }

        let hotKeys = harness.makeHotKeys()
        #expect(hotKeys.registerSwitcher())
        #expect(hotKeys.hasSwitcherRegistration)
        #expect(hotKeys.registeredCount == 2)
        #expect(harness.registrations.map(\.options) == [
            OptionBits(kEventHotKeyExclusive), OptionBits(0),
            OptionBits(kEventHotKeyExclusive), OptionBits(0),
        ])

        // Re-registering while already registered is a no-op.
        let countBefore = harness.registrations.count
        #expect(hotKeys.registerSwitcher())
        #expect(harness.registrations.count == countBefore)

        hotKeys.unregisterSwitcher()
        #expect(!hotKeys.hasSwitcherRegistration)
        #expect(hotKeys.registeredCount == 0)
        #expect(harness.unregisteredRefs.count == 2)
    }

    @Test func hotKeysAppliesModifierBitmasksAndSessionSharedFallbackRules() {
        let store = MemoryStore()
        store.set("cmd+control+option+shift+50", forKey: PrefKey.backwardShortcut)

        let harness = HotKeysHarness()
        let expectedModifiers = UInt32(cmdKey | shiftKey | optionKey | controlKey)
        harness.windowCycleHotKey = {
            (keyCode: SessionKeys.ansiGraveKeyCode,
             modifiers: SessionKeys.cgsCommandMask | SessionKeys.cgsControlMask | SessionKeys.cgsOptionMask | SessionKeys.cgsShiftMask)
        }
        harness.suspendResult = true
        harness.onRegister = { keyCode, modifiers, id, options in
            // Only exclusive fails for every key; shared should ONLY be retried for the HK27-matching keyCode 50.
            if options == OptionBits(kEventHotKeyExclusive) {
                return (OSStatus(eventHotKeyExistsErr), nil)
            }
            return (noErr, OpaquePointer(bitPattern: Int(id.id) + 2000)!)
        }

        let hotKeys = harness.makeHotKeys(store: store)
        hotKeys.registerSession(layoutStyle: .icons)
        defer { hotKeys.unregisterSession() }

        let graveAttempts = harness.registrations.filter { $0.keyCode == SessionKeys.ansiGraveKeyCode }
        #expect(graveAttempts.map(\.options) == [OptionBits(kEventHotKeyExclusive), OptionBits(0)])
        #expect(graveAttempts.allSatisfy { $0.modifiers == expectedModifiers })

        // Non-HK27 session keys (e.g. Escape = 53) must never fall back to shared.
        let escapeAttempts = harness.registrations.filter { $0.keyCode == BackwardShortcut.escapeKeyCode }
        #expect(!escapeAttempts.isEmpty)
        #expect(escapeAttempts.allSatisfy { $0.options == OptionBits(kEventHotKeyExclusive) })
        #expect(hotKeys.registeredCount == 1)
    }

    @Test func hotKeysTranslatesAllControlOptionShiftCombinations() {
        let store = MemoryStore()
        store.set("cmd+control+11", forKey: PrefKey.backwardShortcut)

        let harness = HotKeysHarness()
        let hotKeys = harness.makeHotKeys(store: store)
        hotKeys.registerSession(layoutStyle: .icons)
        defer { hotKeys.unregisterSession() }

        let key11Modifiers = Set(harness.registrations.filter { $0.keyCode == 11 }.map(\.modifiers))
        #expect(key11Modifiers == [
            UInt32(cmdKey | controlKey),
            UInt32(cmdKey | shiftKey | controlKey),
            UInt32(cmdKey | optionKey | controlKey),
            UInt32(cmdKey | shiftKey | optionKey | controlKey),
        ])
    }

    @Test func hotKeysSessionLayoutStyleListVsIconsMapsUpAndDownArrows() {
        let store = MemoryStore()
        store.set("none", forKey: PrefKey.backwardShortcut)

        // Icons layout: up/down arrows are swallowed.
        let iconsHarness = HotKeysHarness()
        let iconsHotKeys = iconsHarness.makeHotKeys(store: store)
        var pressedActions: [HotKeyAction] = []
        iconsHotKeys.onPress = { pressedActions.append($0) }
        iconsHotKeys.registerSession(layoutStyle: .icons)

        let iconUp = iconsHarness.registrations.first {
            $0.keyCode == BackwardShortcut.upArrowKeyCode && $0.modifiers == UInt32(cmdKey)
        }
        let iconDown = iconsHarness.registrations.first {
            $0.keyCode == BackwardShortcut.downArrowKeyCode && $0.modifiers == UInt32(cmdKey)
        }
        #expect(iconUp != nil)
        #expect(iconDown != nil)
        #expect(iconsHotKeys.handle(iconUp!.id, pressed: true))
        #expect(iconsHotKeys.handle(iconDown!.id, pressed: true))
        #expect(pressedActions == [.session(.swallow), .session(.swallow)])
        iconsHotKeys.unregisterSession()

        // List layout: up/down arrows map to .up and .down.
        let listHarness = HotKeysHarness()
        let listHotKeys = listHarness.makeHotKeys(store: store)
        var listActions: [HotKeyAction] = []
        listHotKeys.onPress = { listActions.append($0) }
        listHotKeys.registerSession(layoutStyle: .list)

        let listUp = listHarness.registrations.first {
            $0.keyCode == BackwardShortcut.upArrowKeyCode && $0.modifiers == UInt32(cmdKey)
        }
        let listDown = listHarness.registrations.first {
            $0.keyCode == BackwardShortcut.downArrowKeyCode && $0.modifiers == UInt32(cmdKey)
        }
        #expect(listUp != nil)
        #expect(listDown != nil)
        #expect(listHotKeys.handle(listUp!.id, pressed: true))
        #expect(listHotKeys.handle(listDown!.id, pressed: true))
        #expect(listActions == [.session(.up), .session(.down)])
        listHotKeys.unregisterSession()
    }

    @Test func hotKeysHK27QuerySuspendRestoreAndEventDispatch() {
        let store = MemoryStore()
        store.set("none", forKey: PrefKey.backwardShortcut)

        let disabledHarness = HotKeysHarness()
        let disabledHK = disabledHarness.makeHotKeys(store: store)
        disabledHK.registerSession(layoutStyle: .icons)
        #expect(disabledHarness.windowCycleQueries == 0)
        #expect(disabledHarness.suspendCalls.count == 1)
        #expect(disabledHarness.suspendCalls.first?.bindings.isEmpty == true)
        disabledHK.unregisterSession()
        #expect(disabledHarness.restoreReasons == [.session])

        store.set("cmd+50", forKey: PrefKey.backwardShortcut)
        let activeHarness = HotKeysHarness()
        activeHarness.windowCycleHotKey = { (keyCode: 50, modifiers: SessionKeys.cgsCommandMask) }
        activeHarness.suspendResult = true
        let activeHK = activeHarness.makeHotKeys(store: store)
        var pressed: [HotKeyAction] = []
        var released: [HotKeyAction] = []
        activeHK.onPress = { pressed.append($0) }
        activeHK.onRelease = { released.append($0) }

        #expect(activeHK.registerSwitcher())
        activeHK.registerSession(layoutStyle: .icons)
        #expect(activeHarness.windowCycleQueries == 1)
        #expect(activeHarness.suspendCalls.count == 1)
        #expect(activeHarness.suspendCalls.first?.reason == .session)
        #expect(activeHarness.suspendCalls.first?.bindings.count == 4)

        let tabID = activeHarness.registrations.first {
            $0.keyCode == UInt32(kVK_Tab) && $0.modifiers == UInt32(cmdKey)
        }!.id
        #expect(activeHK.handle(tabID, pressed: true))
        #expect(activeHK.handle(tabID, pressed: false))
        #expect(pressed == [.next])
        #expect(released == [.next])

        // Wrong signature or unknown ID returns false.
        #expect(!activeHK.handle(EventHotKeyID(signature: 0x1111_2222, id: tabID.id), pressed: true))
        #expect(!activeHK.handle(EventHotKeyID(signature: HotKeys.signature, id: 999_999), pressed: true))

        activeHK.unregisterSession()
        activeHK.unregisterSwitcher()
        #expect(activeHarness.restoreReasons == [.session])
        #expect(activeHK.registeredCount == 0)
    }
}

private nonisolated func runConcurrentScrollTapRace(shared: ScrollTapShared) async {
    await Task.detached {
        DispatchQueue.concurrentPerform(iterations: 4) { worker in
            guard let scrollEvent = CGEvent(
                scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0
            ), let disabledEvent = CGEvent(
                mouseEventSource: nil, mouseType: .null, mouseCursorPosition: .zero, mouseButton: .left
            ) else { return }
            for step in 0..<250 {
                switch (worker + step) % 4 {
                case 0:
                    shared.setWanted(step.isMultiple(of: 2))
                case 1:
                    _ = shared.handle(type: .scrollWheel, event: scrollEvent) { step.isMultiple(of: 3) }
                case 2:
                    _ = shared.handle(type: .tapDisabledByTimeout, event: disabledEvent) { false }
                default:
                    _ = shared.isWanted
                }
            }
        }
    }.value
}

private final class HotKeysHarness {
    struct RegistrationAttempt {
        var keyCode: UInt32
        var modifiers: UInt32
        var id: EventHotKeyID
        var options: OptionBits
    }

    var registrations: [RegistrationAttempt] = []
    var unregisteredRefs: [EventHotKeyRef] = []
    var windowCycleQueries = 0
    var suspendCalls: [(reason: WindowCycleSuspensionReason, bindings: [SessionKeys.Binding])] = []
    var restoreReasons: [WindowCycleSuspensionReason?] = []

    var windowCycleHotKey: () -> (keyCode: UInt32, modifiers: UInt32)? = { nil }
    var suspendResult = false
    var onRegister: (UInt32, UInt32, EventHotKeyID, OptionBits) -> (status: OSStatus, ref: EventHotKeyRef?) = {
        _, _, id, _ in
        (noErr, OpaquePointer(bitPattern: Int(id.id) + 100)!)
    }

    func makeHotKeys(store: any KeyValueStore = MemoryStore()) -> HotKeys {
        let keyMap: [UInt32: String] = [12: "q", 4: "h", 13: "w", 43: ",", 46: "m"]
        let hooks = HotKeys.Hooks(
            installEventHandler: { _ in },
            registerEventHotKey: { [weak self] keyCode, modifiers, id, options in
                self?.registrations.append(RegistrationAttempt(
                    keyCode: keyCode, modifiers: modifiers, id: id, options: options
                ))
                return self?.onRegister(keyCode, modifiers, id, options) ?? (OSStatus(paramErr), nil)
            },
            unregisterEventHotKey: { [weak self] ref in
                self?.unregisteredRefs.append(ref)
            },
            windowCycleHotKey: { [weak self] in
                self?.windowCycleQueries += 1
                return self?.windowCycleHotKey()
            },
            suspendWindowCycleHotKey: { [weak self] reason, bindings in
                self?.suspendCalls.append((reason, bindings ?? []))
                return self?.suspendResult ?? false
            },
            restoreWindowCycleHotKey: { [weak self] reason in
                self?.restoreReasons.append(reason)
            },
            layoutTranslators: { [{ keyMap[$0] }] }
        )
        return HotKeys(store: store, hooks: hooks)
    }
}
