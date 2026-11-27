import Testing
@testable import Tabber

@Suite struct PrivateAPIGateTests {
    @Test(arguments: [false, true], [false, true])
    func theKillSwitchThenTheVersionThenTheSymbol(osSupported: Bool, symbol: Bool) {
        // The kill switch wins over everything.
        #expect(PrivateAPIGate.order(killSwitch: true, osSupported: osSupported, symbol: symbol) == .disabled)
        // Then the version, then the symbol.
        let expected: PrivateAPIGate.Block? = !osSupported ? .untestedMacOS : symbol ? nil : .missingSymbol
        #expect(PrivateAPIGate.order(killSwitch: false, osSupported: osSupported, symbol: symbol) == expected)
    }

    @Test func withoutASymbolOnlyTheSwitchAndTheVersionCount() {
        #expect(PrivateAPIGate.order(killSwitch: false, osSupported: true) == nil)
        #expect(PrivateAPIGate.order(killSwitch: false, osSupported: false) == .untestedMacOS)
        #expect(PrivateAPIGate.order(killSwitch: true, osSupported: false) == .disabled)
    }

    @Test func theSymbolIsAskedOnlyOnceTheSwitchAndTheVersionPass() {
        var asked = 0
        func lookUp() -> Bool {
            asked += 1
            return true
        }
        // Called outside `#expect`, which evaluates a call's arguments itself to show them.
        _ = PrivateAPIGate.order(killSwitch: true, osSupported: true, symbol: lookUp())
        _ = PrivateAPIGate.order(killSwitch: false, osSupported: false, symbol: lookUp())
        #expect(asked == 0)
        let passed = PrivateAPIGate.order(killSwitch: false, osSupported: true, symbol: lookUp())
        #expect(passed == nil)
        #expect(asked == 1)
    }
}
