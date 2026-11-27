import Foundation
import Testing
@testable import Tabber

private let key = PrefKey.savedWindowCycleHotKeyState

private func makeHotKeys(enabled: Bool = true) -> FakeHotKeys {
    let hotKeys = FakeHotKeys()
    hotKeys.enabled[WindowCycleHotKeyLedger.hotKeyID] = enabled
    return hotKeys
}

@Suite struct WindowCycleHotKeyLedgerTests {
    @Test func suspendUnsupportedOSDoesNothing() {
        let hotKeys = makeHotKeys(enabled: true), store = MemoryStore()
        var armedEvents: [Bool] = []
        let ledger = WindowCycleHotKeyLedger(
            isEnabled: hotKeys.isEnabled,
            setEnabled: hotKeys.set,
            store: store,
            key: key,
            onGuardArmedChange: { armedEvents.append($0) }
        )

        #expect(!ledger.suspend(for: .session, osSupported: false))
        #expect(hotKeys.enabled[27] == true)
        #expect(hotKeys.calls.isEmpty)
        #expect(!ledger.hasMarker)
        #expect(armedEvents.isEmpty)
        #expect(ledger.reasons.isEmpty)
    }

    @Test func suspendAlreadyDisabledHotKeyReturnsFalseWithoutMarkerOrArmingGuard() {
        let hotKeys = makeHotKeys(enabled: false), store = MemoryStore()
        var armedEvents: [Bool] = []
        let ledger = WindowCycleHotKeyLedger(
            isEnabled: hotKeys.isEnabled,
            setEnabled: hotKeys.set,
            store: store,
            key: key,
            onGuardArmedChange: { armedEvents.append($0) }
        )

        #expect(!ledger.suspend(for: .session, osSupported: true))
        #expect(hotKeys.enabled[27] == false)
        #expect(hotKeys.calls.isEmpty)
        #expect(!ledger.hasMarker)
        #expect(armedEvents.isEmpty)
        #expect(ledger.reasons.isEmpty)
    }

    @Test func suspendWritesMarkerAndArmsGuardBeforeDisablingThenRestores() {
        let hotKeys = makeHotKeys(enabled: true)
        var trace: [String] = []

        final class TracingStore: KeyValueStore {
            let inner = MemoryStore()
            var onSet: (() -> Void)?
            var onRemove: (() -> Void)?
            func object(forKey key: String) -> Any? { inner.object(forKey: key) }
            func set(_ value: Any?, forKey key: String) {
                inner.set(value, forKey: key)
                onSet?()
            }
            func removeObject(forKey key: String) {
                inner.removeObject(forKey: key)
                onRemove?()
            }
        }

        let tracingStore = TracingStore()
        tracingStore.onSet = { trace.append("marker:set") }
        tracingStore.onRemove = { trace.append("marker:remove") }

        let ledger = WindowCycleHotKeyLedger(
            isEnabled: hotKeys.isEnabled,
            setEnabled: { id, enabled in
                trace.append("set(\(id),\(enabled))")
                return hotKeys.set(id, enabled)
            },
            store: tracingStore,
            key: key,
            onGuardArmedChange: { armed in
                trace.append("guard:\(armed)")
            }
        )

        #expect(ledger.suspend(for: .session, osSupported: true))
        #expect(trace == ["marker:set", "guard:true", "set(27,false)"])
        #expect(hotKeys.enabled[27] == false)
        #expect(ledger.hasMarker)
        #expect(ledger.reasons == [.session])

        trace.removeAll()
        #expect(ledger.restore(for: .session) == nil)
        #expect(trace == ["set(27,true)", "marker:remove", "guard:false"])
        #expect(hotKeys.enabled[27] == true)
        #expect(!ledger.hasMarker)
        #expect(ledger.reasons.isEmpty)
    }

    @Test func failedDisableRollsBackCleanly() {
        let hotKeys = makeHotKeys(enabled: true), store = MemoryStore()
        hotKeys.refusingDisable = [27]
        var armedEvents: [Bool] = []
        var errors: [(Bool, Int32)] = []
        let ledger = WindowCycleHotKeyLedger(
            isEnabled: hotKeys.isEnabled,
            setEnabled: hotKeys.set,
            store: store,
            key: key,
            onGuardArmedChange: { armedEvents.append($0) },
            onError: { errors.append(($0, $1)) }
        )

        #expect(!ledger.suspend(for: .session, osSupported: true))
        #expect(hotKeys.enabled[27] == true)
        #expect(!ledger.hasMarker)
        #expect(ledger.reasons.isEmpty)
        #expect(armedEvents == [true, false])
        #expect(errors.count == 1)
        #expect(errors[0].0 == false)
        #expect(errors[0].1 == 1000)
    }

    @Test func disableThatDoesNotStickRollsBackCleanly() {
        let hotKeys = makeHotKeys(enabled: true), store = MemoryStore()
        hotKeys.ignoring = [27]
        var armedEvents: [Bool] = []
        let ledger = WindowCycleHotKeyLedger(
            isEnabled: hotKeys.isEnabled,
            setEnabled: hotKeys.set,
            store: store,
            key: key,
            onGuardArmedChange: { armedEvents.append($0) }
        )

        #expect(!ledger.suspend(for: .recording, osSupported: true))
        #expect(hotKeys.enabled[27] == true)
        #expect(!ledger.hasMarker)
        #expect(ledger.reasons.isEmpty)
        #expect(armedEvents == [true, false])
    }

    @Test func failedRollbackKeepsMarkerAndGuardArmedUntilRetrySucceeds() {
        let hotKeys = makeHotKeys(enabled: true), store = MemoryStore()
        hotKeys.failing = [27]
        var armedEvents: [Bool] = []
        let ledger = WindowCycleHotKeyLedger(
            isEnabled: hotKeys.isEnabled,
            setEnabled: hotKeys.set,
            store: store,
            key: key,
            onGuardArmedChange: { armedEvents.append($0) }
        )

        #expect(!ledger.suspend(for: .session, osSupported: true))
        #expect(ledger.hasMarker)
        #expect(ledger.reasons.isEmpty)
        #expect(armedEvents == [true])

        hotKeys.failing = []
        #expect(ledger.restoreAll() == nil)
        #expect(hotKeys.enabled[27] == true)
        #expect(!ledger.hasMarker)
        #expect(armedEvents == [true, false])
    }

    @Test func overlappingReasonsStaySuspendedUntilAllRestore() {
        let hotKeys = makeHotKeys(enabled: true), store = MemoryStore()
        var armedEvents: [Bool] = []
        let ledger = WindowCycleHotKeyLedger(
            isEnabled: hotKeys.isEnabled,
            setEnabled: hotKeys.set,
            store: store,
            key: key,
            onGuardArmedChange: { armedEvents.append($0) }
        )

        #expect(ledger.suspend(for: .recording, osSupported: true))
        // Second reason succeeds even though hot key 27 is now disabled by Tabber.
        #expect(ledger.suspend(for: .session, osSupported: true))
        #expect(ledger.reasons == [.recording, .session])
        #expect(armedEvents == [true])
        #expect(hotKeys.calls.count == 1)

        // Ending one reason keeps hot key 27 off and guard armed.
        #expect(ledger.restore(for: .session) == nil)
        #expect(ledger.reasons == [.recording])
        #expect(hotKeys.enabled[27] == false)
        #expect(ledger.hasMarker)
        #expect(armedEvents == [true])

        // Ending the last reason restores hot key 27, clears marker, and disarms guard.
        #expect(ledger.restore(for: .recording) == nil)
        #expect(ledger.reasons.isEmpty)
        #expect(hotKeys.enabled[27] == true)
        #expect(!ledger.hasMarker)
        #expect(armedEvents == [true, false])
    }

    @Test func restoreWithoutMarkerDoesNothing() {
        let hotKeys = makeHotKeys(enabled: false), store = MemoryStore()
        var armedEvents: [Bool] = []
        let ledger = WindowCycleHotKeyLedger(
            isEnabled: hotKeys.isEnabled,
            setEnabled: hotKeys.set,
            store: store,
            key: key,
            onGuardArmedChange: { armedEvents.append($0) }
        )

        #expect(ledger.restore(for: .session) == nil)
        #expect(ledger.restoreAll() == nil)
        #expect(hotKeys.calls.isEmpty)
        #expect(hotKeys.enabled[27] == false)
        #expect(armedEvents.isEmpty)
    }

    @Test func crashMarkerIsRestoredUnconditionallyAndRetriesOnError() {
        let hotKeys = makeHotKeys(enabled: false), store = MemoryStore()
        store.values[key] = true
        hotKeys.refusingEnable = [27]
        var armedEvents: [Bool] = []
        let ledger = WindowCycleHotKeyLedger(
            isEnabled: hotKeys.isEnabled,
            setEnabled: hotKeys.set,
            store: store,
            key: key,
            onGuardArmedChange: { armedEvents.append($0) }
        )

        #expect(ledger.restoreAll() == 1000)
        #expect(hotKeys.enabled[27] == false)
        #expect(ledger.hasMarker)
        #expect(armedEvents.isEmpty)

        hotKeys.refusingEnable = []
        #expect(ledger.restoreAll() == nil)
        #expect(hotKeys.enabled[27] == true)
        #expect(!ledger.hasMarker)
        #expect(armedEvents == [false])
    }

    @Test func failingStoreRemovalKeepsMarkerAndDisarmsOnceStoreRecovers() {
        let hotKeys = makeHotKeys(enabled: true), store = FailingStore()
        var armedEvents: [Bool] = []
        let ledger = WindowCycleHotKeyLedger(
            isEnabled: hotKeys.isEnabled,
            setEnabled: hotKeys.set,
            store: store,
            key: key,
            onGuardArmedChange: { armedEvents.append($0) }
        )

        #expect(ledger.suspend(for: .session, osSupported: true))
        store.dropsRemovals = true
        #expect(ledger.restore(for: .session) == nil)
        #expect(hotKeys.enabled[27] == true)
        #expect(ledger.hasMarker)
        #expect(armedEvents == [true])

        store.dropsRemovals = false
        #expect(ledger.restoreAll() == nil)
        #expect(!ledger.hasMarker)
        #expect(armedEvents == [true, false])
    }
}
