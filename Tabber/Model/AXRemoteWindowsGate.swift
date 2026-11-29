/// Whether windows are looked for beyond AXWindows through Accessibility's private
/// `_AXUIElementCreateWithRemoteToken`, so windows on
/// other desktops and in full screen get their titles. Checked on macOS 27 only; the kill switch
/// `switcher.disableAXRemoteWindows`, any other major, a missing symbol, the window IDs
/// being off (an element is only ever used by its ID) or the run's sweeps finding no window
/// at all (`RemoteWindowsHealth`) leave titles to AXWindows: this desktop's windows and
/// minimized ones.
nonisolated enum AXRemoteWindowsGate {
    static let supportedMajors = 27...27

    static func isSupported(osMajor: Int) -> Bool { supportedMajors.contains(osMajor) }

    /// Whether the remote windows can be used, as logged once per launch and on a change.
    enum Status: String, Sendable {
        case available, untestedMacOS, disabled, missingSymbol
        /// `AXWindowIDGate` (or its kill switch) has the window IDs off.
        case noWindowIDs
        /// Sweeps of apps with windows found no window by token (`RemoteWindowsHealth`).
        case noneFound
    }

    /// The kill switch, the gate and the symbol (`PrivateAPIGate.order`), then the window IDs and
    /// the run's health, in that order. The symbol and the window IDs are asked only once
    /// everything before them has passed.
    static func status(osMajor: Int, isDisabled: Bool, hasSymbol: @autoclosure () -> Bool,
                       windowIDs: @autoclosure () -> Bool, foundNone: Bool) -> Status {
        switch PrivateAPIGate.order(killSwitch: isDisabled, osSupported: isSupported(osMajor: osMajor),
                                    symbol: hasSymbol()) {
        case nil: break
        case .disabled: return .disabled
        case .untestedMacOS: return .untestedMacOS
        case .missingSymbol: return .missingSymbol
        }
        guard windowIDs() else { return .noWindowIDs }
        return foundNone ? .noneFound : .available
    }
}

/// Whether the remote windows work in this run. A sweep of an app that AXWindows reports
/// windows for should find them by token too; if `strikeLimit` such sweeps find no window at
/// all and none has ever found one, the token doesn't reach the app here (e.g. a changed
/// macOS), and the run goes without (`AXRemoteWindowsGate.Status.noneFound`). Once a
/// sweep has found a window it's proven for the run.
nonisolated struct RemoteWindowsHealth: Sendable, Equatable {
    static let strikeLimit = 2

    private(set) var proven = false
    private(set) var strikes = 0

    var foundNone: Bool { !proven && strikes >= Self.strikeLimit }

    /// A sweep ended (`RemoteWindowScan`). True when it turned the remote windows off.
    mutating func sweepEnded(foundWindows: Bool, appHasAXWindows: Bool) -> Bool {
        if foundWindows {
            proven = true
            return false
        }
        guard appHasAXWindows, !proven, !foundNone else { return false }
        strikes += 1
        return foundNone
    }
}
