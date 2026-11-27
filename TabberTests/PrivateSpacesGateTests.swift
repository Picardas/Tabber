import Testing
@testable import Tabber

@Suite struct PrivateSpacesGateTests {
    @Test func onlyCheckedMajorsUseThePrivateCalls() {
        #expect(PrivateSpacesGate.isSupported(osMajor: 27))
        #expect(!PrivateSpacesGate.isSupported(osMajor: 25))
        #expect(!PrivateSpacesGate.isSupported(osMajor: 26))
        #expect(!PrivateSpacesGate.isSupported(osMajor: 28))
    }

    @Test func theKillSwitchThenTheGateThenTheSymbols() {
        #expect(PrivateSpacesGate.block(osMajor: 27, isDisabled: false, hasSymbol: true) == nil)
        #expect(PrivateSpacesGate.block(osMajor: 28, isDisabled: true, hasSymbol: false) == .disabled)
        #expect(PrivateSpacesGate.block(osMajor: 28, isDisabled: false, hasSymbol: false) == .untestedMacOS)
        #expect(PrivateSpacesGate.block(osMajor: 27, isDisabled: false, hasSymbol: false) == .missingSymbol)
        #expect(PrivateSpacesGate.isAvailable(osMajor: 27, isDisabled: false, hasSymbol: true))
        #expect(!PrivateSpacesGate.isAvailable(osMajor: 27, isDisabled: true, hasSymbol: true))
    }

    @Test func theSymbolsAreAskedOnlyPastTheSwitchAndTheGate() {
        var asked = 0
        func lookUp() -> Bool {
            asked += 1
            return true
        }
        // Called outside `#expect`, which evaluates a call's arguments itself to show them.
        let untested = PrivateSpacesGate.isAvailable(osMajor: 28, isDisabled: false, hasSymbol: lookUp())
        let disabled = PrivateSpacesGate.isAvailable(osMajor: 27, isDisabled: true, hasSymbol: lookUp())
        #expect(!untested && !disabled)
        #expect(asked == 0)
        let available = PrivateSpacesGate.isAvailable(osMajor: 27, isDisabled: false, hasSymbol: lookUp())
        #expect(available)
        #expect(asked == 1)
    }
}
