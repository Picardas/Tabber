import Darwin

/// Whether the running Settings still answers (`SettingsProcess`). A Settings whose main
/// thread hangs keeps reading its stdin on another queue, so Tabber never sees EOF; each
/// later show would go to a dead window. So a `show` counts as answered when Settings'
/// app activates or it sends any line (it answers each show with `shown`, once its window
/// is ordered front), and if one is still unanswered after `timeout` when
/// the next show comes, that Settings is killed and a new one started. Only a show (the
/// user's, or Tabber's own reasons to open Settings) restarts it, so it can't loop.
nonisolated struct ShowWatch: Equatable, Sendable {
    typealias Instant = ContinuousClock.Instant

    /// What to do with a show.
    enum Decision: Equatable, Sendable {
        /// No Settings running: start one.
        case start
        /// Send it to the running Settings.
        case resend
        /// The running Settings left a show unanswered for `timeout`: kill it and start another.
        case restart
    }

    /// How long a show may go unanswered before the next show restarts Settings.
    static let defaultTimeout: Duration = .seconds(3)

    let timeout: Duration
    /// When the oldest show not yet answered was sent, or nil when all are.
    private(set) var unansweredSince: Instant?

    init(timeout: Duration = defaultTimeout) {
        self.timeout = timeout
    }

    /// What to do with a show at `now`, with or without a Settings `running`.
    func decision(at now: Instant, running: Bool) -> Decision {
        guard running else { return .start }
        guard let unansweredSince, now - unansweredSince >= timeout else { return .resend }
        return .restart
    }

    /// A show went out at `now`. An earlier unanswered one keeps its time, so shows in a
    /// row can't put the restart off.
    mutating func sent(at now: Instant) {
        if unansweredSince == nil { unansweredSince = now }
    }

    /// Settings activated or sent a line: it's alive.
    mutating func answered() {
        unansweredSince = nil
    }

    // MARK: - What Settings does

    /// What `SettingsProcess` does with an event from Settings' pipe.
    enum Response: Equatable, Sendable {
        /// A line, read or refused: it answers the show; Tabber counts it (`received`), applies it
        /// if it was read, and sends the state.
        case answered
        /// Settings stopped reading its stdin (`.writeStuck`): it can't be told to quit, so it's
        /// killed and disconnected.
        case kill
        /// Reading ended any other way (EOF, a line too long, a failed read): disconnect.
        case disconnect
    }

    /// What to do with `event` from Settings' pipe, the show counting as answered by any line.
    mutating func note<Incoming, Outgoing>(_ event: MessagePipe<Incoming, Outgoing>.Event) -> Response {
        switch event {
        case .received, .refused:
            answered()
            return .answered
        case .closed(.writeStuck):
            return .kill
        case .closed:
            return .disconnect
        }
    }

    /// An app with `pid` activated: whether it's the running Settings (`settings`), whose show
    /// that answers; then Tabber reads trust and the login item again.
    mutating func activated(_ pid: pid_t?, settings: pid_t?) -> Bool {
        guard let pid, pid == settings else { return false }
        answered()
        return true
    }
}
