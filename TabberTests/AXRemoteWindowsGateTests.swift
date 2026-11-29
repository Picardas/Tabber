import Testing
@testable import Tabber

@Suite struct AXRemoteWindowsGateTests {
    @Test func onlyCheckedMajorsUseIt() {
        #expect(AXRemoteWindowsGate.isSupported(osMajor: 27))
        #expect(!AXRemoteWindowsGate.isSupported(osMajor: 26))
        #expect(!AXRemoteWindowsGate.isSupported(osMajor: 28))
    }

    @Test func eachGuardTurnsItOffInOrder() {
        func status(_ major: Int = 27, disabled: Bool = false, symbol: Bool = true, ids: Bool = true,
                    none: Bool = false) -> AXRemoteWindowsGate.Status {
            AXRemoteWindowsGate.status(osMajor: major, isDisabled: disabled, hasSymbol: symbol, windowIDs: ids,
                                       foundNone: none)
        }
        #expect(status() == .available)
        #expect(status(28, disabled: true, symbol: false) == .disabled)
        #expect(status(28, symbol: false) == .untestedMacOS)
        #expect(status(disabled: true, symbol: false) == .disabled)
        #expect(status(symbol: false, ids: false) == .missingSymbol)
        #expect(status(ids: false, none: true) == .noWindowIDs)
        #expect(status(none: true) == .noneFound)
    }

    @Test func theSymbolAndTheWindowIDsAreAskedOnlyInOrder() {
        var symbolAsked = 0
        var idsAsked = 0
        func symbol(_ found: Bool) -> Bool {
            symbolAsked += 1
            return found
        }
        func ids() -> Bool {
            idsAsked += 1
            return true
        }
        // Called outside `#expect`, which evaluates a call's arguments itself to show them.
        let disabled = AXRemoteWindowsGate.status(osMajor: 27, isDisabled: true, hasSymbol: symbol(true),
                                                  windowIDs: ids(), foundNone: false)
        let untested = AXRemoteWindowsGate.status(osMajor: 28, isDisabled: false, hasSymbol: symbol(true),
                                                  windowIDs: ids(), foundNone: false)
        #expect(disabled == .disabled)
        #expect(untested == .untestedMacOS)
        #expect(symbolAsked == 0)
        #expect(idsAsked == 0)
        let missing = AXRemoteWindowsGate.status(osMajor: 27, isDisabled: false, hasSymbol: symbol(false),
                                                 windowIDs: ids(), foundNone: false)
        #expect(missing == .missingSymbol)
        #expect(symbolAsked == 1)
        #expect(idsAsked == 0)
        let available = AXRemoteWindowsGate.status(osMajor: 27, isDisabled: false, hasSymbol: symbol(true),
                                                   windowIDs: ids(), foundNone: false)
        #expect(available == .available)
        #expect(symbolAsked == 2)
        #expect(idsAsked == 1)
    }
}

/// `sweepEnded`, outside `#expect` (its macro can't take a mutating call).
private func ended(_ health: inout RemoteWindowsHealth, foundWindows: Bool, appHasAXWindows: Bool) -> Bool {
    health.sweepEnded(foundWindows: foundWindows, appHasAXWindows: appHasAXWindows)
}

@Suite struct RemoteWindowsHealthTests {
    // The sandbox (or a new macOS) stopping the token: sweeps of apps with windows find none.
    @Test func sweepsFindingNoWindowTurnItOffForTheRun() {
        var health = RemoteWindowsHealth()
        #expect(!ended(&health, foundWindows: false, appHasAXWindows: true))
        #expect(!health.foundNone)
        #expect(ended(&health, foundWindows: false, appHasAXWindows: true))
        #expect(health.foundNone)
        // Reported once.
        #expect(!ended(&health, foundWindows: false, appHasAXWindows: true))
    }

    @Test func aSweepOfAnAppWithNoWindowsIsNoEvidence() {
        var health = RemoteWindowsHealth()
        for _ in 0..<5 { #expect(!ended(&health, foundWindows: false, appHasAXWindows: false)) }
        #expect(!health.foundNone)
    }

    @Test func oneSweepFindingAWindowProvesItForTheRun() {
        var health = RemoteWindowsHealth()
        #expect(!ended(&health, foundWindows: false, appHasAXWindows: true))
        #expect(!ended(&health, foundWindows: true, appHasAXWindows: true))
        for _ in 0..<5 { #expect(!ended(&health, foundWindows: false, appHasAXWindows: true)) }
        #expect(!health.foundNone)
    }
}
