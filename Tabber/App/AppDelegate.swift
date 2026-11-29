import AppKit
import os

/// Sets Tabber up at launch: one copy owns ⌘⇥, the crash guard decides whether it takes it,
/// and quitting (normally or by signal) always gives ⌘⇥ back to the system switcher.
final class AppDelegate: NSObject, NSApplicationDelegate {
    nonisolated private static let log = Logger(category: "AppDelegate")
    /// The switcher, made only by the copy that owns ⌘⇥.
    private var switcher: SwitcherController?
    /// SIGTERM, SIGINT and SIGHUP, turned into a normal quit.
    private var signalSources: [DispatchSourceSignal] = []
    /// Settings, the only window, in its own process; made with the switcher, whose ⌘⇥ status it shows.
    private var settings: SettingsProcess?
    /// Optional menu bar item, synced with `PrefKey.showMenuBarIcon` and paused state.
    private var statusBar: StatusBarController?
    /// Only the one running instance touches the system switcher and its saved state.
    private var isOwner = false
    /// Counts runs that didn't quit normally (safe mode).
    private let launchGuard = LaunchGuard(store: UserDefaults.standard)
    /// Tells the switcher to let go of caches when memory runs short; set up after launch.
    private var memoryPressure: DispatchSourceMemoryPressure?
    /// When to try again after TabberGuard didn't start.
    private var unprotectedRetry = UnprotectedRetry()
    /// The scheduled retry, canceled by Settings' button or quitting.
    private var pendingRetry: Task<Void, Never>?
    /// Quitting: no retry may start once this is set.
    private var terminating = false
    /// Leaves safe mode once its 10 minutes are up; canceled by Try Again, Pause or quitting.
    private var safeModeEnd: Task<Void, Never>?
    /// Tries again to turn on ⌘⇥ the last run left off, if that failed at launch; canceled by quitting.
    private var launchRestore: Task<Void, Never>?
    /// Waiting for an unverified copy the user chose to quit, before deciding again; canceled by quitting.
    private var ownershipTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // Unit tests run inside the app: no hot keys, no change to the system switcher.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        #endif
        // Before anything reads a preference.
        Preferences.registerDefaults()
        resolveOwnership()
    }

    /// Everything only the copy that owns ⌘⇥ does: it alone touches the system switcher, its saved
    /// state and the launch guard's marker, which a same-build copy shares through its preferences.
    private func becomeOwner() {
        guard !isOwner else { return }
        isOwner = true
        // Quitting must go through applicationWillTerminate to restore the system switcher.
        ProcessInfo.processInfo.disableSuddenTermination()
        trapTerminationSignals()

        // A saved state at launch means the last run crashed. If turning ⌘⇥ back on fails, it's tried
        // again while ⌘⇥ isn't Tabber's, rather than left off behind a status that says macOS has it.
        if !NativeSwitcher.restore() {
            Self.log.error("⌘⇥ left off by the last run couldn't be turned back on; retrying")
            scheduleLaunchRestore()
        }
        // Two crashes (or force quits) in a few minutes: leave ⌘⇥ to the system switcher.
        let launch = launchGuard.launch()
        let switcher = SwitcherController()
        self.switcher = switcher
        settings = SettingsProcess(shortcut: switcher.shortcut)
        switcher.shortcut.retry = { [weak self] in self?.retakeShortcut(.tryAgain) }
        switcher.shortcut.setPaused = { [weak self] in self?.setPaused($0) }
        switcher.onOpenSettings = { [weak self] in self?.settings?.show() }
        // ⌘⇥ given back because TabberGuard couldn't be kept running: a restart that wasn't ready is
        // retried like a start without it; once it ended unexpectedly three times, ⌘⇥ stays with macOS.
        switcher.onGaveBack = { [weak self] in self?.gaveBack($0) }
        // ⌘⇥ taken back by something else after Tabber had it, or kept by Tabber because the system
        // switcher wouldn't turn back on: Settings says so, with Try Again.
        switcher.onShortcutLost = { [weak self] _ in self?.openSettingsIfNeeded(firstLaunch: false) }
        statusBar = StatusBarController(
            shortcut: switcher.shortcut,
            onOpenSettings: { [weak self] in self?.settings?.show() },
            onSetPaused: { [weak self] in self?.setPaused($0) },
            onQuit: { NSApp.terminate(nil) })
        let defaults = UserDefaults.standard
        let firstLaunch = !defaults.bool(forKey: PrefKey.hasLaunched)
        defaults.set(true, forKey: PrefKey.hasLaunched)
        // The status comes once TabberGuard is ready (or isn't); nothing here waits for it.
        switcher.start(blocked: takeoverBlock(launch: launch)) { [weak self] status in
            self?.firstStart(ended: status, firstLaunch: firstLaunch)
        }
        // Safe mode lasts until Try Again or its 10 minutes are up, as a relaunch would see them.
        if case .safeMode = launch { scheduleSafeModeEnd() }
        // Built here, at launch, never on the ⌘⇥ path.
        CalendarIcon.prepareIfRunning()
        watchMemoryPressure()
    }

    /// The launch's first start ended: at login ⌘⇥ may still be another app's, so that's tried once more.
    private func firstStart(ended status: ShortcutStatus, firstLaunch: Bool) {
        guard status == .takenElsewhere, !firstLaunch else {
            started(status)
            openSettingsIfNeeded(firstLaunch: firstLaunch)
            return
        }
        // At login another app may still be starting up: try once more before saying anything.
        pendingRetry = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(3))) != nil,
                  let self, !self.terminating, let switcher = self.switcher
            else { return }
            switcher.start(blocked: self.takeoverBlock(launch: .normal)) { [weak self] status in
                self?.started(status)
                self?.openSettingsIfNeeded(firstLaunch: false)
            }
        }
    }

    /// After each start this delegate asked for: without TabberGuard, tries again
    /// on `UnprotectedRetry`'s schedule, then opens Settings to say so.
    private func started(_ status: ShortcutStatus) {
        guard status == .unprotected else {
            unprotectedRetry.reset()
            return
        }
        switch unprotectedRetry.next() {
        case let .retry(after: delay):
            pendingRetry = Task { [weak self] in
                guard (try? await Task.sleep(for: .seconds(delay))) != nil,
                      let self, !self.terminating, let switcher = self.switcher,
                      switcher.shortcut.status == .unprotected
                else { return }
                switcher.start(blocked: self.takeoverBlock(launch: .normal)) { [weak self] in self?.started($0) }
            }
        case .tellUser:
            settings?.show()
        case .done:
            break
        }
    }

    /// After the switcher gave ⌘⇥ back by itself: retried on `UnprotectedRetry`'s schedule, or, once
    /// TabberGuard's losses are used up, no retry until Try Again, and Settings says so, once.
    private func gaveBack(_ next: GuardLossPolicy.AfterGiveBack) {
        switch next {
        case .retry:
            started(.unprotected)
        case .tellUser:
            guard !terminating else { return }
            pendingRetry?.cancel()
            pendingRetry = nil
            if unprotectedRetry.giveUp() == .tellUser { settings?.show() }
        }
    }

    /// Tries the launch's failed restore again on `HandBackRetry`'s schedule, only while ⌘⇥ isn't
    /// Tabber's (`HandBack.retriesLaunchRestore`), until it works.
    private func scheduleLaunchRestore() {
        launchRestore?.cancel()
        launchRestore = Task { [weak self] in
            var retry = HandBackRetry()
            while true {
                guard (try? await Task.sleep(for: .seconds(retry.next()))) != nil,
                      let self, !self.terminating
                else { return }
                guard let switcher = self.switcher,
                      HandBack.retriesLaunchRestore(status: switcher.shortcut.status)
                else { continue }
                if NativeSwitcher.restore() {
                    Self.log.notice("⌘⇥ left off by the last run is back on after \(retry.attempts, privacy: .public) tries")
                    return
                }
            }
        }
    }

    /// Waits until a launch would no longer be in safe mode (`LaunchGuard.safeModeRemaining`).
    /// `ContinuousClock`'s sleep counts while the Mac sleeps, so a deadline passed asleep fires at wake.
    private func scheduleSafeModeEnd() {
        safeModeEnd?.cancel()
        safeModeEnd = nil
        guard let remaining = launchGuard.safeModeRemaining(now: Date()) else { return }
        safeModeEnd = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(remaining))) != nil,
                  let self, !self.terminating
            else { return }
            self.safeModeEnded()
        }
    }

    /// Safe mode's time is up: ⌘⇥ is taken as at a normal launch, unless the user chose otherwise
    /// meanwhile (Pause) or the clock moved back so the crashes still count.
    private func safeModeEnded() {
        safeModeEnd = nil
        guard let switcher, !terminating, case .safeMode = switcher.shortcut.status else { return }
        // Checked again by the wall clock, which the crash times use: set back, safe mode goes on.
        guard launchGuard.safeModeRemaining(now: Date()) == nil else { return scheduleSafeModeEnd() }
        Self.log.notice("Safe mode is over: taking ⌘⇥ again")
        pendingRetry?.cancel()
        pendingRetry = nil
        unprotectedRetry.reset()
        switcher.start(blocked: takeoverBlock(launch: .normal)) { [weak self] status in
            self?.started(status)
            self?.openSettingsIfNeeded(firstLaunch: false)
        }
    }

    /// Warning: drop what's cheap to rebuild. Critical: drop more. The switcher waits for
    /// an open session to end, so ⌘⇥ is never slowed or interrupted by it.
    private func watchMemoryPressure() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let event = source?.data else { return }
            MainActor.assumeIsolated {
                self?.switcher?.releaseMemory(critical: event.contains(.critical))
            }
        }
        source.activate()
        memoryPressure = source
    }

    /// With no menu bar item by default, Settings says Tabber is running (first launch), or why ⌘⇥ isn't Tabber's.
    private func openSettingsIfNeeded(firstLaunch: Bool) {
        guard let switcher else { return }
        let defaults = UserDefaults.standard
        let notified = defaults.object(forKey: PrefKey.notifiedUntestedMajor) as? Int
        guard SettingsAutoOpen.shouldOpen(firstLaunch: firstLaunch, status: switcher.shortcut.status,
                                          notifiedUntestedMajor: notified)
        else { return }
        if case let .untested(major) = switcher.shortcut.status {
            defaults.set(major, forKey: PrefKey.notifiedUntestedMajor)
        }
        settings?.show()
    }

    func applicationWillTerminate(_ notification: Notification) {
        terminating = true
        pendingRetry?.cancel()
        safeModeEnd?.cancel()
        launchRestore?.cancel()
        ownershipTask?.cancel()
        memoryPressure?.cancel()
        // Settings quits when its pipe closes.
        settings?.stop()
        statusBar?.stop()
        statusBar = nil
        if isOwner {
            if case .restoreFailed? = switcher?.shortcut.status {
                Self.log.notice("Quitting with ⌘⇥ possibly off; the next launch restores it")
            }
            NativeSwitcher.restore()
            launchGuard.cleanExit()
            // Tries the restore again if that failed, and tells the helper it's a clean
            // quit only once ⌘⇥ is back on; otherwise the helper restores it.
            switcher?.shortcutGuard.cleanExit()
        }
        DockGlass.clearLatchOnQuit()
        CalendarIcon.clearLatchOnQuit()
    }

    /// Any window state macOS restores is decoded securely (Apple's advice since macOS 14).
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Opening Tabber again (Finder, Spotlight) opens Settings (also reachable via ⌘, or the optional menu bar item).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if isOwner { settings?.show() }
        return true
    }

    /// Why ⌘⇥ mustn't be taken now (`TakeoverGate`), or nil to go ahead.
    private func takeoverBlock(launch: LaunchGuard.Decision) -> ShortcutStatus? {
        TakeoverGate.blocked(osMajor: MacOS.major,
                             switchedOff: UserDefaults.standard.bool(forKey: PrefKey.disableTakeover),
                             launch: launch)
    }

    /// Settings' button. From safe mode the user accepts the risk, so the crash count
    /// starts over; switched off, it turns the takeover back on.
    /// Any scheduled retry gives way to it, and the retries and TabberGuard's losses start over.
    /// A hand-back under way (`.restoreFailed`) goes on, retried now, unless the user resumed
    /// (`HandBack.start`).
    private func retakeShortcut(_ request: HandBack.Request) {
        guard let switcher, !terminating else { return }
        switch switcher.shortcut.status {
        case .safeMode: launchGuard.reset()
        case .switchedOff: UserDefaults.standard.removeObject(forKey: PrefKey.disableTakeover)
        default: break
        }
        pendingRetry?.cancel()
        pendingRetry = nil
        safeModeEnd?.cancel()
        safeModeEnd = nil
        unprotectedRetry.reset()
        switcher.shortcutGuard.resetLosses()
        switcher.start(blocked: takeoverBlock(launch: .normal), request: request) { [weak self] in self?.started($0) }
    }

    /// Pauses or resumes taking ⌘⇥ over from the system switcher.
    private func setPaused(_ paused: Bool) {
        guard let switcher, !terminating else { return }
        pendingRetry?.cancel()
        pendingRetry = nil
        safeModeEnd?.cancel()
        safeModeEnd = nil
        unprotectedRetry.reset()
        if paused {
            UserDefaults.standard.set(true, forKey: PrefKey.disableTakeover)
            switcher.pause()
        } else {
            // Resume: the latest choice is Tabber's ⌘⇥, even while a Pause is still handing it back
            // (`.restoreFailed`), whose status isn't `.switchedOff`.
            UserDefaults.standard.removeObject(forKey: PrefKey.disableTakeover)
            retakeShortcut(.resume)
        }
    }

    /// Only one copy may own ⌘⇥: of this build (Launch Services may start a second) or another
    /// (Debug has its own bundle ID). Every live rival counts toward ownership, verified or not, and
    /// the earliest launched wins (`InstanceOwnership`); verification only decides whether this copy
    /// hands over to that owner or refuses, and refusing never means owning.
    private func resolveOwnership() {
        guard !terminating, !isOwner else { return }
        let current = NSRunningApplication.current
        let candidates = TabberIdentity.rivals(of: Bundle.main.bundleIdentifier)
            .flatMap(NSRunningApplication.runningApplications(withBundleIdentifier:))
            .filter { !$0.isTerminated && $0.processIdentifier != current.processIdentifier }
        let own = candidates.isEmpty ? nil : RivalSignature.ownIdentity()
        let rivals = candidates.compactMap { rival -> InstanceOwnership.Rival? in
            let check = rival.bundleIdentifier.map {
                RivalSignature.check(pid: rival.processIdentifier, bundleID: $0, own: own)
            } ?? .unreadable
            // Quit while it was checked: it's no rival, whatever the check of its pid found.
            guard !rival.isTerminated else { return nil }
            return InstanceOwnership.Rival(pid: rival.processIdentifier, launched: rival.launchDate, check: check)
        }
        let decision = InstanceOwnership.decide(selfPID: current.processIdentifier,
                                                selfLaunched: current.launchDate, rivals: rivals)
        switch decision {
        case .own:
            becomeOwner()
        case let .handOver(pid):
            guard let owner = candidates.first(where: { $0.processIdentifier == pid }) else { return NSApp.terminate(nil) }
            handOver(to: owner)
        case let .blocked(pid, check):
            guard let owner = candidates.first(where: { $0.processIdentifier == pid }) else { return NSApp.terminate(nil) }
            Self.log.notice("""
                Not taking ⌘⇥: an earlier copy pid=\(pid, privacy: .public) owns it and failed verification \
                (\(String(describing: check), privacy: .public))
                """)
            askAboutOtherCopy(owner, check: check)
        }
    }

    /// An earlier copy that couldn't be verified owns ⌘⇥: the user keeps it (this copy quits) or
    /// quits it, and then ownership is decided again from scratch. Nothing shared is touched meanwhile.
    private func askAboutOtherCopy(_ owner: NSRunningApplication, check: InstanceOwnership.RivalCheck) {
        let choice = OtherCopyAlert.run(rivalName: owner.localizedName ?? "Tabber",
                                        rivalPath: owner.bundleURL?.path, check: check)
        guard choice == .useThis, !terminating else { return NSApp.terminate(nil) }
        ownershipTask = Task { [weak self] in
            owner.terminate()
            guard let self else { return }
            let quit = await self.waitForTermination(of: owner, timeout: .seconds(10))
            guard !Task.isCancelled, !self.terminating else { return }
            if !quit {
                Self.log.notice("The other copy pid=\(owner.processIdentifier, privacy: .public) didn't quit in time")
            }
            // Other copies may have started or ended meanwhile: every check is made again.
            self.resolveOwnership()
        }
    }

    /// Whether `app` ended within `timeout`, told by `NSWorkspace` rather than polled.
    private func waitForTermination(of app: NSRunningApplication, timeout: Duration) async -> Bool {
        let pid = app.processIdentifier
        let center = NSWorkspace.shared.notificationCenter
        let (ended, continuation) = AsyncStream.makeStream(of: Void.self)
        let token = center.addObserver(of: NSWorkspace.shared, for: .didTerminateApplication) { message in
            if message.application.processIdentifier == pid { continuation.yield() }
        }
        let deadline = Task {
            try? await Task.sleep(for: timeout)
            continuation.finish()
        }
        defer {
            center.removeObserver(token)
            deadline.cancel()
        }
        // Checked once observing, so an end between terminate() and here isn't missed.
        if app.isTerminated { return true }
        for await _ in ended { return true }
        return app.isTerminated
    }

    /// Reopening the owning instance shows its Settings, as reopening this copy would have.
    private func handOver(to owner: NSRunningApplication) {
        guard let url = owner.bundleURL else { return NSApp.terminate(nil) }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            // Quits either way: only the owning instance may run.
            if let error {
                Self.log.error("""
                    Reopening the running Tabber failed: \((error as NSError).domain, privacy: .public) \
                    \((error as NSError).code, privacy: .public)
                    """)
            }
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }

    /// kill, Ctrl-C and hang-up quit the normal way, so the system switcher is restored.
    private func trapTerminationSignals() {
        signalSources = [SIGTERM, SIGINT, SIGHUP].map { signalNumber in
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { NSApp.terminate(nil) }
            }
            source.activate()
            return source
        }
    }
}
