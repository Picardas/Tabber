
/// The macOS versions Accessibility's private `_AXUIElementGetWindow` was checked on
/// (27.2.1). A new major version matches windows by frame alone until re-checked.
nonisolated enum AXWindowIDGate {
    static let supportedMajors = 27...27

    static func isSupported(osMajor: Int) -> Bool { supportedMajors.contains(osMajor) }

    /// Whether the call can be made, as logged when it changes.
    enum Status: String, Sendable {
        case available, untestedMacOS, disabled, missingSymbol
    }

    /// The kill switch (`switcher.disableAXWindowID`), the gate and the symbol, in that order
    /// (`PrivateAPIGate.order`). The symbol is asked only past the other two.
    static func status(osMajor: Int, isDisabled: Bool, hasSymbol: @autoclosure () -> Bool) -> Status {
        switch PrivateAPIGate.order(killSwitch: isDisabled, osSupported: isSupported(osMajor: osMajor),
                                    symbol: hasSymbol()) {
        case nil: .available
        case .disabled: .disabled
        case .untestedMacOS: .untestedMacOS
        case .missingSymbol: .missingSymbol
        }
    }
}
