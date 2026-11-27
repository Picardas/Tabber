/// Decides, before anything private is called, whether Tabber may turn the
/// system ⌘⇥ switcher off. That's a private write that outlasts Tabber, so it
/// has a version gate, a kill switch, and the launch guard's safe mode.
nonisolated enum TakeoverGate {
    /// `NativeSwitcherLedger.hotKeyIDs` (1 and 2 for ⌘⇥ and ⌘⇧⇥) were checked
    /// on these. A new major version gets the system switcher until re-checked.
    static let supportedMajors = 27...27

    /// Nil: go ahead and try. Otherwise, why not.
    static func blocked(osMajor: Int, switchedOff: Bool, launch: LaunchGuard.Decision) -> ShortcutStatus? {
        switch PrivateAPIGate.order(killSwitch: switchedOff, osSupported: supportedMajors.contains(osMajor)) {
        case nil: break
        case .disabled: return .switchedOff
        // No symbol is asked here, so only the version can be the rest; fail-closed, never trapped.
        case .untestedMacOS, .missingSymbol: return .untested(major: osMajor)
        }
        if case let .safeMode(crashes) = launch { return .safeMode(crashes: crashes) }
        return nil
    }
}
