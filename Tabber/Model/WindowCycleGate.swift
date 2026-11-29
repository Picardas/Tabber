/// Whether Tabber may suspend symbolic hot key 27 ("Move focus to next window"), and read
/// its binding. A suspension outlasts Tabber, so on top of `PrivateAPIGate.order` (the kill
/// switch `switcher.disableTakeover`, which Pause also sets; the version; the symbols) it
/// needs a ready TabberGuard behind an owned ⌘⇥, armed before the write
/// (`WindowCycleHotKeyLedger`), and a reason that 27's key actually gets in the way.
nonisolated enum WindowCycleGate {
    /// Hot key 27's calls were checked on these. A new major version leaves 27 alone until re-checked.
    static let supportedMajors = 27...27

    static func isSupported(osMajor: Int) -> Bool { supportedMajors.contains(osMajor) }

    /// What `decide` found: suspend hot key 27, or why not.
    enum Decision: Equatable, Sendable {
        case suspend
        /// The kill switch (or Pause), an untested macOS, or a missing symbol.
        case blocked(PrivateAPIGate.Block)
        /// ⌘⇥ isn't Tabber's, or TabberGuard isn't ready (safe mode, Pause, restarting…):
        /// nothing would turn 27 back on if Tabber died.
        case unguarded
        /// 27's key isn't in the way of this reason.
        case noOverlap
    }

    /// Reading 27's binding (`CGSGetSymbolicHotKeyValue`): the kill switch, the version and
    /// the symbol, in that order. The symbol is asked only past the other two.
    static func readBlock(osMajor: Int, isDisabled: Bool, hasSymbol: @autoclosure () -> Bool) -> PrivateAPIGate.Block? {
        PrivateAPIGate.order(killSwitch: isDisabled, osSupported: isSupported(osMajor: osMajor), symbol: hasSymbol())
    }

    /// Whether to suspend 27 for `reason`: the kill switch, the version, the symbols, the guard,
    /// then the overlap, in that order. Each later input is asked only once the earlier ones pass,
    /// so nothing private is looked up or read when an earlier check blocks.
    ///
    /// For a session, `backwardBindings` are its non-Tab backward bindings (nil: no overlap check).
    /// For recording, the overlap is whether the recorder could capture 27's key.
    static func decide(for reason: WindowCycleSuspensionReason,
                       osMajor: Int, isDisabled: Bool,
                       hasSymbols: @autoclosure () -> Bool,
                       isGuarded: @autoclosure () -> Bool,
                       backwardBindings: [SessionKeys.Binding]?,
                       windowCycleHotKey: @autoclosure () -> (keyCode: UInt32, modifiers: UInt32)?) -> Decision {
        if let block = readBlock(osMajor: osMajor, isDisabled: isDisabled, hasSymbol: hasSymbols()) {
            return .blocked(block)
        }
        guard isGuarded() else { return .unguarded }
        let overlaps: Bool
        switch reason {
        case .session:
            guard let backwardBindings else { return .suspend }
            guard !backwardBindings.isEmpty else { return .noOverlap }
            overlaps = SessionKeys.shouldSuspendWindowCycle(backwardBindings: backwardBindings,
                                                            windowCycleHotKey: windowCycleHotKey())
        case .recording:
            overlaps = SessionKeys.recorderMayCapture(windowCycleHotKey: windowCycleHotKey())
        }
        return overlaps ? .suspend : .noOverlap
    }
}
