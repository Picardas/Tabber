
/// The macOS versions the window server's private space calls were checked
/// on (27.2.1). A new major version falls back until someone re-checks them.
nonisolated enum PrivateSpacesGate {
    static let supportedMajors = 27...27

    static func isSupported(osMajor: Int) -> Bool { supportedMajors.contains(osMajor) }

    /// What stops a read: the kill switch (`switcher.disablePrivateSpaces`), the gate and the
    /// symbols, in that order (`PrivateAPIGate.order`). The symbols are asked only past the other two.
    static func block(osMajor: Int, isDisabled: Bool, hasSymbol: @autoclosure () -> Bool) -> PrivateAPIGate.Block? {
        PrivateAPIGate.order(killSwitch: isDisabled, osSupported: isSupported(osMajor: osMajor), symbol: hasSymbol())
    }

    /// Whether a read can be tried (`block` is nil).
    static func isAvailable(osMajor: Int, isDisabled: Bool, hasSymbol: @autoclosure () -> Bool) -> Bool {
        block(osMajor: osMajor, isDisabled: isDisabled, hasSymbol: hasSymbol()) == nil
    }
}
