import Foundation
import Testing
@testable import Tabber

private let key = "saved"

private func ledger(_ hotKeys: FakeHotKeys, _ store: MemoryStore) -> NativeSwitcherLedger {
    NativeSwitcherLedger(isEnabled: hotKeys.isEnabled, setEnabled: hotKeys.set, store: store, key: key)
}

@Suite struct NativeSwitcherLedgerTests {
    @Test func takeOverMarksAndDisablesAndRestoreBringsItBack() {
        let hotKeys = FakeHotKeys(), store = MemoryStore()
        #expect(ledger(hotKeys, store).takeOver() == nil)
        #expect(hotKeys.state == [false, false])
        #expect(store.values[key] != nil)

        #expect(ledger(hotKeys, store).restore().isEmpty)
        #expect(hotKeys.state == [true, true])
        #expect(store.values[key] == nil)
    }

    @Test func restoreDoesNotDependOnReadingTheState() {
        let hotKeys = FakeHotKeys(), store = MemoryStore()
        _ = ledger(hotKeys, store).takeOver()
        hotKeys.misreads = true
        #expect(ledger(hotKeys, store).restore().isEmpty)
        #expect(hotKeys.state == [true, true])
    }

    @Test(arguments: [[true, true], [true, false], [false, false]])
    func restoreOnlyEverTurnsHotKeysOn(state: [Bool]) {
        let hotKeys = FakeHotKeys(state[0], state[1]), store = MemoryStore()
        store.values[key] = true
        _ = ledger(hotKeys, store).restore()
        #expect(hotKeys.calls.allSatisfy { $0.enabled })
        #expect(hotKeys.state == [true, true])
    }

    @Test func crashMarkerFoundAtLaunchIsRestored() {
        let hotKeys = FakeHotKeys(false, false), store = MemoryStore()
        store.values[key] = true
        #expect(ledger(hotKeys, store).restore().isEmpty)
        #expect(hotKeys.state == [true, true])
        #expect(store.values[key] == nil)
    }

    enum Marker: CaseIterable {
        case bool, oldBools, string, ids, dictionary

        var value: Any {
            switch self {
            case .bool: true
            case .oldBools: [false, false]
            case .string: "garbage"
            case .ids: [Int32(1), Int32(2)]
            case .dictionary: ["1": true]
            }
        }
    }

    @Test(arguments: Marker.allCases)
    func anyMarkerReenablesBoth(marker: Marker) {
        let hotKeys = FakeHotKeys(false, false), store = MemoryStore()
        store.values[key] = marker.value
        #expect(ledger(hotKeys, store).restore().isEmpty)
        #expect(hotKeys.state == [true, true])
        #expect(store.values[key] == nil)
    }

    @Test func failedRestoreKeepsTheMarkerForARetry() {
        let hotKeys = FakeHotKeys(), store = MemoryStore()
        _ = ledger(hotKeys, store).takeOver()
        hotKeys.failing = [2]
        #expect(ledger(hotKeys, store).restore() == [.init(id: 2, error: 1000)])
        #expect(hotKeys.state == [true, false])
        #expect(store.values[key] != nil)

        hotKeys.failing = []
        #expect(ledger(hotKeys, store).restore().isEmpty)
        #expect(hotKeys.state == [true, true])
        #expect(store.values[key] == nil)
    }

    @Test func restoreWithoutAMarkerDoesNothing() {
        let hotKeys = FakeHotKeys(false, true), store = MemoryStore()
        #expect(ledger(hotKeys, store).restore().isEmpty)
        #expect(hotKeys.calls.isEmpty)
        #expect(hotKeys.state == [false, true])
    }

    @Test func restoreTwiceActsOnce() {
        let hotKeys = FakeHotKeys(), store = MemoryStore()
        _ = ledger(hotKeys, store).takeOver()
        _ = ledger(hotKeys, store).restore()
        hotKeys.calls = []
        #expect(ledger(hotKeys, store).restore().isEmpty)
        #expect(hotKeys.calls.isEmpty)
    }

    @Test func failedTakeOverRollsBack() {
        let hotKeys = FakeHotKeys(), store = MemoryStore()
        hotKeys.refusingDisable = [2]
        #expect(ledger(hotKeys, store).takeOver() == .init(id: 2, error: 1000))
        #expect(hotKeys.state == [true, true])
        #expect(store.values[key] == nil)
    }

    @Test func aFailedRollbackIsReportedAndKeepsTheMarkerForARetry() {
        let hotKeys = FakeHotKeys(), store = MemoryStore()
        hotKeys.refusingDisable = [2]
        hotKeys.refusingEnable = [1]
        #expect(ledger(hotKeys, store).takeOver()
            == .init(id: 2, error: 1000, rollback: [.init(id: 1, error: 1000)]))
        #expect(hotKeys.state == [false, true])
        #expect(ledger(hotKeys, store).hasMarker)

        hotKeys.refusingEnable = []
        #expect(ledger(hotKeys, store).restore().isEmpty)
        #expect(hotKeys.state == [true, true])
        #expect(!ledger(hotKeys, store).hasMarker)
    }

    @Test func aSuccessfulRollbackReportsNothingMore() {
        let hotKeys = FakeHotKeys(), store = MemoryStore()
        hotKeys.refusingDisable = [2]
        #expect(ledger(hotKeys, store).takeOver()?.rollback == [])
        #expect(!ledger(hotKeys, store).hasMarker)
    }

    @Test func takeOverThatDoesNotStickIsAFailure() {
        let hotKeys = FakeHotKeys(), store = MemoryStore()
        hotKeys.ignoring = [1]
        #expect(ledger(hotKeys, store).takeOver() == .init(id: 1, error: 0))
        #expect(hotKeys.state == [true, true])
        #expect(store.values[key] == nil)
    }
}

@Suite struct NativeSwitcherFailingStoreTests {
    private func ledger(_ hotKeys: FakeHotKeys, _ store: FailingStore) -> NativeSwitcherLedger {
        NativeSwitcherLedger(isEnabled: hotKeys.isEnabled, setEnabled: hotKeys.set, store: store, key: key)
    }

    @Test func aMarkerThatCannotBeRemovedMeansTheRestoreIsNotDone() {
        let hotKeys = FakeHotKeys(), store = FailingStore()
        #expect(ledger(hotKeys, store).takeOver() == nil)
        store.dropsRemovals = true
        #expect(ledger(hotKeys, store).restore().isEmpty)
        #expect(hotKeys.state == [true, true])
        #expect(ledger(hotKeys, store).hasMarker)
    }

    @Test func retryingAfterTheStoreRecoversFinishesTheRestore() {
        let hotKeys = FakeHotKeys(), store = FailingStore()
        _ = ledger(hotKeys, store).takeOver()
        store.dropsRemovals = true
        _ = ledger(hotKeys, store).restore()
        store.dropsRemovals = false
        #expect(ledger(hotKeys, store).restore().isEmpty)
        #expect(!ledger(hotKeys, store).hasMarker)
        #expect(hotKeys.state == [true, true])
    }

    @Test func aRollbackWhoseMarkerCannotBeRemovedStillTurnsTheSwitcherBackOn() {
        let hotKeys = FakeHotKeys(), store = FailingStore()
        store.dropsRemovals = true
        hotKeys.refusingDisable = [2]
        #expect(ledger(hotKeys, store).takeOver()?.rollback == [])
        #expect(hotKeys.state == [true, true])
        #expect(ledger(hotKeys, store).hasMarker)
    }
}

@Suite struct NativeSwitcherReassertTests {
    @Test func stillOffChangesNothing() {
        let hotKeys = FakeHotKeys(), store = MemoryStore()
        _ = ledger(hotKeys, store).takeOver()
        hotKeys.calls = []
        #expect(ledger(hotKeys, store).reassert() == nil)
        #expect(hotKeys.calls.isEmpty)
        #expect(store.values[key] != nil)
    }

    @Test func stillOffWithoutAMarkerWritesOneSoQuittingRestores() {
        let hotKeys = FakeHotKeys(false, false), store = MemoryStore()
        #expect(ledger(hotKeys, store).reassert() == nil)
        #expect(hotKeys.calls.isEmpty)
        #expect(ledger(hotKeys, store).restore().isEmpty)
        #expect(hotKeys.state == [true, true])
    }

    @Test(arguments: [[true, false], [false, true], [true, true]])
    func turnedBackOnIsTakenOverAgain(state: [Bool]) {
        let hotKeys = FakeHotKeys(), store = MemoryStore()
        _ = ledger(hotKeys, store).takeOver()
        hotKeys.enabled = [1: state[0], 2: state[1]]
        #expect(ledger(hotKeys, store).reassert() == nil)
        #expect(hotKeys.state == [false, false])
        #expect(store.values[key] != nil)

        #expect(ledger(hotKeys, store).restore().isEmpty)
        #expect(hotKeys.state == [true, true])
    }

    @Test func failedRetakeGivesUpOnceAndLeavesTheSystemSwitcherOn() {
        let hotKeys = FakeHotKeys(), store = MemoryStore()
        _ = ledger(hotKeys, store).takeOver()
        hotKeys.enabled[2] = true
        hotKeys.refusingDisable = [2]
        hotKeys.calls = []
        #expect(ledger(hotKeys, store).reassert() == .init(id: 2, error: 1000))
        #expect(hotKeys.calls.filter { !$0.enabled }.count == 2)
        #expect(hotKeys.state == [true, true])
        #expect(store.values[key] == nil)
    }
}

@Suite struct InstanceOwnerTests {
    private let early = Date(timeIntervalSince1970: 100)
    private let late = Date(timeIntervalSince1970: 200)

    @Test func earliestLaunchWins() {
        #expect(NativeSwitcherLedger.owner(of: [(5, late), (9, early)]) == 9)
        #expect(NativeSwitcherLedger.owner(of: [(9, early), (5, late)]) == 9)
    }

    @Test func unknownLaunchDateLosesAndTiesGoToTheLowerPID() {
        #expect(NativeSwitcherLedger.owner(of: [(3, nil), (7, late)]) == 7)
        #expect(NativeSwitcherLedger.owner(of: [(7, early), (3, early)]) == 3)
        #expect(NativeSwitcherLedger.owner(of: [(7, nil), (3, nil)]) == 3)
    }

    @Test func aLoneInstanceOwns() {
        #expect(NativeSwitcherLedger.owner(of: [(42, nil)]) == 42)
        #expect(NativeSwitcherLedger.owner(of: []) == nil)
    }
}
