import Foundation

/// Whether to rebuild the Dock's glass, decided when the panel is built.
nonisolated enum DockGlassGate {
    /// Apple changes the glass between major versions. Checked against the
    /// Dock on 27.2.
    static let supportedMajors = 27...27

    /// What `decide` found: build the Dock's glass, or why not.
    enum Decision: Equatable {
        case use
        /// `switcher.disableDockGlass`: `-switcher.disableDockGlass YES` for one launch, or stored in
        /// Tabber's preferences with Tabber quit.
        case switchedOff
        /// A macOS major outside `supportedMajors`.
        case untested(major: Int)
        /// Building it last time, on this macOS and Tabber, never got as far as a
        /// shown panel. Cleared via `defaults delete com.picardas.Tabber switcher.dockGlassPending`
        /// (with Tabber quit), or by a different macOS or Tabber build.
        case crashedBefore(build: String)
    }

    /// `pending` is what the crash latch holds, `build` this macOS and Tabber build.
    static func decide(osMajor: Int, switchedOff: Bool, pending: String?, build: String) -> Decision {
        switch PrivateAPIGate.order(killSwitch: switchedOff, osSupported: supportedMajors.contains(osMajor)) {
        case nil: break
        case .disabled: return .switchedOff
        // No symbol is asked here, so only the version can be the rest; fail-closed, never trapped.
        case .untestedMacOS, .missingSymbol: return .untested(major: osMajor)
        }
        if let pending, pending == build { return .crashedBefore(build: pending) }
        return .use
    }

    /// What the crash latch should hold after a normal quit: cleared only if
    /// this launch set it and it still names this build, so a quit can't erase
    /// a crash from an earlier launch (say a second copy that exits at once).
    static func latchAfterQuit(stored: String?, build: String, setThisLaunch: Bool) -> String? {
        setThisLaunch && stored == build ? nil : stored
    }
}
