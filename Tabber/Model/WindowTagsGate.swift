
/// The macOS versions SkyLight's batched window query and its tags iterator were checked on
/// (27.2.1). A new major version goes without tags until
/// someone re-checks them.
nonisolated enum WindowTagsGate {
    static let supportedMajors = 27...27

    static func isSupported(osMajor: Int) -> Bool { supportedMajors.contains(osMajor) }

    /// Whether the call can be made, as logged when it changes.
    enum Status: String, Sendable {
        case available, untestedMacOS, disabled, missingSymbol
    }

    /// The kill switch (`switcher.disableWindowTags`), the gate and the symbols, in that order
    /// (`PrivateAPIGate.order`). The symbols are asked only past the other two.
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
