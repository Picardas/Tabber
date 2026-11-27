/// Whether to make Calendar's live icon, decided by Tabber before it runs
/// TabberCalendarIcon and again by the helper itself; and when to stop trying.
nonisolated enum CalendarIconGate {
    /// Checked on 27.2.
    static let supportedMajors = 27...27
    /// Timeouts or failures in a row, on one build, after which the live icon is off for that build.
    static let failureLimit = 3
    /// The kill switch, as the helper reads it from Tabber's domain (`PrefKey.disableCalendarIcon`).
    static let killSwitchKey = "switcher.disableCalendarIcon"

    /// What `decide` found: make the icon, or why not.
    enum Decision: Equatable {
        case use
        /// `switcher.disableCalendarIcon`: `-switcher.disableCalendarIcon YES` for one launch, or stored in
        /// Tabber's preferences with Tabber quit.
        case switchedOff
        /// A macOS major outside `supportedMajors`.
        case untested(major: Int)
        /// The helper crashed, or failed `failureLimit` times in a row, on this macOS and
        /// Tabber build. Cleared via `defaults delete com.picardas.Tabber switcher.calendarIconPending`
        /// (with Tabber quit), or by a different macOS or Tabber build.
        case failedBefore(build: String)
    }

    /// `latched` is what `switcher.calendarIconPending` holds, `build` this macOS and Tabber build.
    /// The helper passes no latch: Tabber has checked it.
    static func decide(osMajor: Int, switchedOff: Bool, latched: String?, build: String) -> Decision {
        switch PrivateAPIGate.order(killSwitch: switchedOff, osSupported: supportedMajors.contains(osMajor)) {
        case nil: break
        case .disabled: return .switchedOff
        // No symbol is asked here, so only the version can be the rest; fail-closed, never trapped.
        case .untestedMacOS, .missingSymbol: return .untested(major: osMajor)
        }
        if let latched, latched == build { return .failedBefore(build: latched) }
        return .use
    }

    /// How a run of the helper ended, as far as retrying goes.
    enum RunResult: Equatable {
        /// Frames that decoded at every size asked.
        case succeeded
        /// Ended by a signal Tabber didn't send: it may crash again, so it isn't retried on this build.
        case crashed
        /// Timed out, exited non-zero, wrote too much or something unreadable, or didn't start.
        case failed
    }

    /// What to do after a run.
    enum Verdict: Equatable {
        case installed
        /// Keep the standard icon and try again at the next trigger.
        case tryAgainLater
        /// Off for this macOS and Tabber build: recorded in the latch.
        case offForThisBuild
    }

    /// Counts failures in a row; a success starts again from zero.
    struct Attempts: Equatable {
        private(set) var failuresInARow = 0

        mutating func record(_ result: RunResult) -> Verdict {
            switch result {
            case .succeeded:
                failuresInARow = 0
                return .installed
            case .crashed:
                return .offForThisBuild
            case .failed:
                failuresInARow += 1
                return failuresInARow >= failureLimit ? .offForThisBuild : .tryAgainLater
            }
        }
    }
}
