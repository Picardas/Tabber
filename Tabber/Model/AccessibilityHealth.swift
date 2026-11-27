import ApplicationServices

/// Spots Accessibility that appears trusted (`AXIsProcessTrusted()`) but fails to answer—
/// typically a stale TCC grant tied to an earlier code signature (fixed by removing and
/// re-adding Tabber in System Settings › Privacy & Security › Accessibility).
///
/// Logs once per launch if nothing answers (`shouldReport`). Marks `isStale` only after two
/// read-ahead passes at least `confirmGap` apart where every app and the Dock are refused
/// (`Failure.denied`), never from tight-timeout `⌘⇥` reads. Any answer clears `isStale`.
nonisolated struct AccessibilityHealth: Sendable, Equatable {
    /// How one pass went, counting only the apps that finished in it.
    struct Pass: Sendable, Equatable {
        var finished = 0
        var read = 0
        /// Apps whose read macOS refused (`Failure.denied`).
        var denied = 0
        /// The last error an app's read reported, if any (an `AXError`'s raw value).
        var lastError: Int32?

        mutating func record(read didRead: Bool, error: Int32?, denied wasDenied: Bool = false) {
            finished += 1
            if didRead { read += 1 }
            if wasDenied { denied += 1 }
            if let error { lastError = error }
        }
    }

    /// Why an Accessibility call failed, as far as what to do next goes.
    enum Failure: Sendable, Equatable {
        /// macOS refused the call (permission issue, not the app): `kAXErrorAPIDisabled`, or
        /// `kAXErrorCannotComplete` returning within `fastLimit`.
        case denied
        /// The app didn't answer in time (`kAXErrorCannotComplete` after waiting): stopped or busy.
        case noAnswer
        /// Anything else, `kAXErrorNotImplemented` included: that's one app's doing.
        case other
    }

    /// How the Dock, which always answers, answered one call.
    enum Probe: Sendable, Equatable {
        case answered
        case failed(Failure)
    }

    /// What the caller should do after a change, beyond reading `isStale`.
    struct Effects: Sendable, Equatable {
        /// Log the "allowed but not working" line: at most once a launch.
        var report = false
        /// `isStale` changed: Settings is told.
        var staleChanged = false
        /// Forget the skipped apps and the cached reads: what failed may have been the
        /// permission's doing, not the apps'.
        var clearFailures = false

        mutating func merge(_ other: Effects) {
            report = report || other.report
            staleChanged = staleChanged || other.staleChanged
            clearFailures = clearFailures || other.clearFailures
        }
    }

    /// At least this many apps have to fail together for the log line: one app can always
    /// be stopped or hung.
    static let minimumApps = 2
    /// A `kAXErrorCannotComplete` sooner than this wasn't waited for: a refusal, not a hang.
    static let fastLimit: Duration = .milliseconds(5)
    /// The two refused passes that make the grant look stale are at least this far apart.
    static let confirmGap: Duration = .seconds(5)

    private(set) var hasReported = false
    /// Whether the grant looks stale. Cleared by any app answering, or the permission changing.
    private(set) var isStale = false
    /// When the first of the two refused passes ended; nil after an answer.
    private(set) var firstRefusal: ContinuousClock.Instant?
    /// The permission as last seen; nil before the first look.
    private(set) var lastTrusted: Bool?

    /// What `error`, from a call that took `elapsed`, says. Only asked while trusted.
    static func failure(_ error: AXError, elapsed: Duration) -> Failure {
        switch error {
        case .apiDisabled: .denied
        case .cannotComplete: elapsed < fastLimit ? .denied : .noAnswer
        default: .other
        }
    }

    /// Whether a pass of reading ahead looks refused so far: something finished, nothing
    /// was read, and every app was refused. Then the Dock is asked too (`warmPassEnded`).
    static func looksRefused(_ pass: Pass, trusted: Bool) -> Bool {
        trusted && pass.finished > 0 && pass.read == 0 && pass.denied == pass.finished
    }

    /// With the permission granted, at least `minimumApps` apps finished and none was read.
    static func isCutOff(_ pass: Pass, trusted: Bool) -> Bool {
        trusted && pass.finished >= minimumApps && pass.read == 0
    }

    /// Whether `pass` (either kind) should be logged now (`isCutOff`). True at most once a
    /// launch, shared with the grant turning stale.
    mutating func shouldReport(_ pass: Pass, trusted: Bool) -> Bool {
        guard !hasReported, Self.isCutOff(pass, trusted: trusted) else { return false }
        hasReported = true
        return true
    }

    /// The permission seen now. A change either way forgets the stale state and the failures.
    mutating func noteTrust(_ trusted: Bool) -> Effects {
        var effects = Effects()
        if let lastTrusted, lastTrusted != trusted {
            effects.clearFailures = true
            firstRefusal = nil
            if isStale {
                isStale = false
                effects.staleChanged = true
            }
        }
        lastTrusted = trusted
        return effects
    }

    /// A run of reading ahead has ended at `now`, with the Dock's answer when it was asked
    /// (`looksRefused`). A second refused run at least `confirmGap` after the first makes
    /// the grant look stale; anything read clears it.
    mutating func warmPassEnded(_ pass: Pass, dock: Probe?, trusted: Bool,
                                at now: ContinuousClock.Instant) -> Effects {
        var effects = noteTrust(trusted)
        if pass.read > 0 || dock == .answered {
            effects.merge(answered())
            return effects
        }
        guard Self.looksRefused(pass, trusted: trusted), dock == .failed(.denied) else { return effects }
        guard let first = firstRefusal else {
            firstRefusal = now
            return effects
        }
        if now - first >= Self.confirmGap { effects.merge(becomeStale()) }
        return effects
    }

    /// An app answered: the grant works.
    mutating func answered() -> Effects {
        firstRefusal = nil
        guard isStale else { return Effects() }
        isStale = false
        return Effects(staleChanged: true, clearFailures: true)
    }

    private mutating func becomeStale() -> Effects {
        guard !isStale else { return Effects() }
        isStale = true
        var effects = Effects(staleChanged: true, clearFailures: true)
        if !hasReported {
            hasReported = true
            effects.report = true
        }
        return effects
    }
}
