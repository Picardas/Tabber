import AppKit
@preconcurrency import ApplicationServices
import Observation
import ServiceManagement
import os

/// Settings, in its own process: `Contents/Helpers/Tabber Settings` (a bare executable), started on demand
/// as Tabber's child and gone once its window closes, so SwiftUI never loads into Tabber.
/// The two talk over the child's stdin and stdout (`SettingsProtocol`): Tabber sends the
/// state Settings shows, and applies the changes Settings asks for. Tabber stays the
/// owner of the preferences, the Accessibility grant and the login item.
///
/// Nothing here runs while Settings is closed: the observers are added when it starts
/// and removed when it ends. A Settings that crashes is logged and not restarted; the
/// next `show()` starts a new one. One that hangs is killed at the next `show()` after it
/// left one unanswered for 3 s (`ShowWatch`), or once it stops reading its stdin.
final class SettingsProcess {
    private static let log = Logger(category: "SettingsProcess")
    /// How long after an Accessibility change the trust state is read again: it can lag the notice.
    private static let trustRecheckDelay: Duration = .milliseconds(500)
    /// The pipe's queues are named from it (`.input`, `.output`).
    private static let queueLabel = "com.picardas.Tabber.SettingsProcess"
    /// Reaps the children.
    private nonisolated static let exitQueue = DispatchQueue(label: "com.picardas.Tabber.SettingsProcess.exit",
                                                             qos: .utility, autoreleaseFrequency: .workItem)

    private typealias Pipe = MessagePipe<MessageToTabber, MessageToSettings>

    /// A running Settings, connected.
    private struct Child {
        var process: HelperRun.ChildProcess
        var pipe: Pipe
        var pid: pid_t { process.pid }
    }

    /// Whether ⌘⇥ is Tabber's; Settings' Try Again calls its `retry`.
    private let shortcut: ShortcutState
    /// The running Settings, or nil while it's closed.
    private var child: Child?
    /// The last state sent to it, so an unchanged one isn't sent again.
    private var lastSent: SettingsState?
    /// Lines read from it so far (`SettingsState.received`).
    private var received = 0
    /// Accessibility access, read when Settings shows or comes forward, and when it changes.
    private var isTrusted = false
    /// The login item, read when Settings shows or comes forward, and after changing it.
    private var loginStatus = LoginItemStatus.notRegistered
    /// While Settings runs: the notification observers, each with its center.
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    /// Bumped at each connection, so an observation left from an earlier one is ignored.
    private var connection = 0
    /// The second look at the trust state after an Accessibility change.
    private var trustRecheck: Task<Void, Never>?
    /// Each child's exit watcher, until it's reaped; apart from `child`, as one that has
    /// closed its end can take a moment to exit.
    private var exitWatchers: [ObjectIdentifier: any DispatchSourceProcess] = [:]
    /// Whether Settings is currently recording a backward-cycling shortcut.
    private var isRecordingShortcut = false
    /// Whether the running Settings has answered its last show; reset with each connection.
    private var showWatch = ShowWatch()

    init(shortcut: ShortcutState) {
        self.shortcut = shortcut
    }

    /// Settings' executable in this app.
    private static var executableURL: URL {
        Bundle.main.bundleURL.appendingPathComponent(SettingsProtocol.executablePath, isDirectory: false)
    }

    /// Settings' bundle identifier: Tabber's with `.Settings` (Debug's is Debug's).
    static var bundleIdentifier: String {
        (Bundle.main.bundleIdentifier ?? "com.picardas.Tabber") + SettingsProtocol.bundleIdentifierSuffix
    }

    // MARK: - Showing

    /// Opens Settings, or brings it forward, on the current desktop: starts it if it isn't
    /// running, then sends it the current state and asks it to show, naming the app in
    /// front, which gets activation back when Settings closes.
    func show() {
        let previous = previousApp()
        // Lets Settings take activation from Tabber when Tabber has it (opened again from Finder).
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: Self.bundleIdentifier)
        let now = ContinuousClock.now
        switch showWatch.decision(at: now, running: child != nil) {
        case .start:
            guard start() else { return }
        case .resend:
            break
        case .restart:
            Self.log.error("Tabber Settings didn't answer a show within \(ShowWatch.defaultTimeout.wholeMilliseconds, privacy: .public) ms; starting a new one")
            killChild(restarting: true)
            guard start() else { return }
        }
        refreshTrust()
        refreshLoginStatus()
        sendState()
        guard let child else { return }
        // Settings has no bundle, so the yield by bundle ID above may find nothing: yielded to its process
        // too, once it has checked in as an app (the first show of a new one may come before; Settings
        // then activates itself, as always).
        if let app = NSRunningApplication(processIdentifier: child.pid) {
            NSApp.yieldActivation(to: app)
        } else {
            Self.log.debug("Tabber Settings (pid \(child.pid, privacy: .public)) isn't a running app yet; yielded by bundle ID only")
        }
        child.pipe.send(.show(previousApp: previous))
        showWatch.sent(at: now)
    }

    /// Tabber is quitting: closing the pipe makes Settings quit too.
    func stop() {
        disconnect()
    }

    /// The app in front, unless it's Tabber or Settings (Settings then keeps the one it has).
    private func previousApp() -> PreviousApp? {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != getpid(), front.processIdentifier != child?.pid,
              front.bundleIdentifier != Self.bundleIdentifier
        else { return nil }
        return PreviousApp(pid: front.processIdentifier, bundleIdentifier: front.bundleIdentifier)
    }

    // MARK: - Starting and ending

    /// Starts Settings with pipes for its stdin and stdout, and connects to it.
    private func start() -> Bool {
        let executable = Self.executableURL
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            Self.log.error("Tabber Settings isn't in the app (the Copy Helpers phase)")
            return false
        }
        // Tabber's environment, without the variable naming Tabber's bundle: Settings is its own app.
        var environment = HelperRun.environment
        environment["__CFBundleIdentifier"] = nil
        let started: HelperRun.PipedChild
        switch HelperRun.spawnPiped(path: executable.path, arguments: [], environment: environment) {
        case let .started(child):
            started = child
        case let .failed(code):
            Self.log.error("Tabber Settings didn't start: errno \(code, privacy: .public)")
            return false
        }
        let process = HelperRun.ChildProcess(pid: started.pid)
        watchExit(process)
        // Non-blocking writes: a Settings that stops reading ends the connection instead of
        // holding up the writes, and the close behind them.
        let pid = process.pid
        let pipe = Pipe(readFD: started.readFD, writeFD: started.writeFD, label: Self.queueLabel,
                        nonBlockingWrites: true) { [weak self] event in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(event, from: pid) } }
        }
        connect(Child(process: process, pipe: pipe))
        Self.log.info("Tabber Settings started (pid \(pid, privacy: .public))")
        return true
    }

    private func connect(_ newChild: Child) {
        child = newChild
        lastSent = nil
        received = 0
        connection += 1
        showWatch = ShowWatch()
        observe()
    }

    /// Closes the connection: Settings sees EOF on its stdin and quits, if it hasn't already.
    private func disconnect(handingOnActivation: Bool = true) {
        if isRecordingShortcut {
            isRecordingShortcut = false
            NativeSwitcher.restoreWindowCycleHotKey(for: .recording)
        }
        guard let child else { return }
        child.pipe.close()
        self.child = nil
        lastSent = nil
        stopObserving()
        // An agent stays active with no windows (Tabber opened again, then Settings closed): hand it on.
        if handingOnActivation, NSApp.isActive { NSApp.hide(nil) }
    }

    /// Ends a Settings that has stopped answering (it isn't in Force Quit, being an agent)
    /// and closes its connection; its exit watcher reaps it. When `restarting`, Tabber
    /// isn't hidden, so the new one can still take activation from it.
    private func killChild(restarting: Bool) {
        guard let child else { return }
        child.process.kill(SIGKILL)
        disconnect(handingOnActivation: !restarting)
    }

    /// Reaps `process` once it exits, and says how it ended.
    private func watchExit(_ process: HelperRun.ChildProcess) {
        exitWatchers[ObjectIdentifier(process)] = Self.exitWatcher(process) { [weak self] status in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.exited(process, status: status) } }
        }
    }

    /// A process source on `exitQueue` that reaps `process` when it exits and reports how.
    /// (Dispatch reports an exit at once for a child that has already ended.)
    private nonisolated static func exitWatcher(
        _ process: HelperRun.ChildProcess, onExit: @escaping @Sendable (HelperRun.ExitStatus) -> Void
    ) -> any DispatchSourceProcess {
        let source = DispatchSource.makeProcessSource(identifier: process.pid, eventMask: .exit, queue: exitQueue)
        source.setEventHandler { [weak source] in
            let clock = ContinuousClock()
            let deadline = clock.now + HelperRun.reapWait
            var status = process.reapNow()
            while status == nil, clock.now < deadline {
                _ = poll(nil, 0, 5)
                status = process.reapNow()
            }
            source?.cancel()
            onExit(status ?? .gone)
        }
        source.activate()
        return source
    }

    private func exited(_ process: HelperRun.ChildProcess, status: HelperRun.ExitStatus) {
        exitWatchers[ObjectIdentifier(process)] = nil
        switch status {
        case .exited(0), .gone:
            Self.log.info("Tabber Settings quit")
        case let .exited(code):
            Self.log.error("Tabber Settings exited with status \(code, privacy: .public)")
        case let .signaled(signal):
            Self.log.error("Tabber Settings crashed (signal \(signal, privacy: .public)); the next show starts a new one")
        }
        if child?.process === process { disconnect() }
    }

    // MARK: - Messages

    private func handle(_ event: Pipe.Event, from pid: pid_t) {
        // Only the current Settings counts: an earlier one's late events are dropped.
        guard let child, child.pid == pid else { return }
        switch showWatch.note(event) {
        case .answered:
            received += 1
            switch event {
            case let .received(message):
                apply(message)
            case let .refused(reason):
                Self.log.error("Refused a message from Tabber Settings: \(reason, privacy: .public)")
            case .closed:
                break
            }
            sendState()
        case .kill:
            Self.log.error("Tabber Settings stopped reading; ending it")
            killChild(restarting: false)
        case .disconnect:
            if case .closed(.lineTooLong) = event {
                Self.log.error("Tabber Settings sent a line over the limit; closing")
            }
            disconnect()
        }
    }

    /// Does what Settings asks; each message decoded strictly, so only what's listed gets here.
    private func apply(_ message: MessageToTabber) {
        switch message {
        case let .set(preference, value):
            let changedMode = preference == .allWindows && currentPreferences()[preference] != value
            SettingsPreferences.store(value, for: preference, in: UserDefaults.standard)
            // Leaving Windows mode: the titles read for it leave memory now, not at the next ⌘⇥.
            if changedMode { WindowDetails.reset() }
        case .retry:
            shortcut.retry()
        case .requestAccess:
            requestAccess()
        case let .setOpenAtLogin(enabled):
            setOpenAtLogin(enabled)
        case let .setPaused(paused):
            shortcut.setPaused(paused)
        case let .setRecordingShortcut(recording):
            isRecordingShortcut = recording
            if recording {
                // May decline (`WindowCycleGate`): the recorder then runs with hot key 27 on.
                _ = NativeSwitcher.suspendWindowCycleHotKeyIfNeeded(for: .recording)
            } else {
                NativeSwitcher.restoreWindowCycleHotKey(for: .recording)
            }
        case .quitTabber:
            NSApp.terminate(nil)
        case .shown:
            break // Answers the show, as any line does (`handle`).
        }
    }

    /// Only ever from Settings' buttons: Tabber never prompts on its own. The first request
    /// shows macOS's alert, whose button opens the Accessibility list; macOS shows it once
    /// per app, so Settings opens the list itself after that (`accessRequested`).
    private func requestAccess() {
        isTrusted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        if !isTrusted { UserDefaults.standard.set(true, forKey: PrefKey.accessRequested) }
    }

    /// Registers or unregisters Tabber as a login item; the state then shows what macOS reports.
    /// Never registers from outside an Applications folder (`LoginItemToggle`), which Settings
    /// doesn't offer either.
    private func setOpenAtLogin(_ enabled: Bool) {
        do {
            switch LoginItemToggle.action(turningOn: enabled, inApplicationsFolder: Self.isInApplicationsFolder) {
            case .register: try SMAppService.mainApp.register()
            case .unregister: try SMAppService.mainApp.unregister()
            case .refuse: Self.log.notice("Open at login: not registered outside an Applications folder")
            }
        } catch {
            let error = error as NSError
            Self.log.error("Open at login: \(error.domain, privacy: .public) \(error.code, privacy: .public)")
        }
        refreshLoginStatus()
    }

    // MARK: - State

    /// Whether Tabber runs from `/Applications` or the user's `~/Applications` folder (via
    /// `getpwuid` rather than `NSHomeDirectory()`). Fixed for the run.
    private static let isInApplicationsFolder: Bool = {
        let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) }
        return LoginItemToggle.isInApplicationsFolder(path: Bundle.main.bundleURL.resolvingSymlinksInPath().path,
                                                      home: home)
    }()

    /// What Settings needs to know about the readers, and where Tabber runs from.
    private var capabilities: SettingsCapabilities {
        var capabilities = SettingsCapabilities.current
        capabilities.isInApplicationsFolder = Self.isInApplicationsFolder
        return capabilities
    }

    /// Sends the state, unless Settings already has it.
    private func sendState() {
        guard let child else { return }
        let defaults = UserDefaults.standard
        let state = SettingsState(shortcut: shortcut.status, isTrusted: isTrusted,
                                  accessibilityStale: isTrusted && WindowDetails.isStale,
                                  accessRequested: defaults.bool(forKey: PrefKey.accessRequested),
                                  openAtLogin: loginStatus, preferences: currentPreferences(),
                                  capabilities: capabilities, received: received)
        guard state != lastSent else { return }
        if child.pipe.send(.state(state)) {
            lastSent = state
        } else {
            Self.log.error("Settings' state doesn't fit in a line")
        }
    }

    /// The preferences as the switcher reads them.
    private func currentPreferences() -> SettingsPreferences {
        let defaults = UserDefaults.standard
        return SettingsPreferences(bool: { defaults.bool(forKey: $0) }, string: { defaults.string(forKey: $0) })
    }

    /// Through `WindowDetails`, so a change forgets the stale state and the skips there too.
    private func refreshTrust() {
        isTrusted = WindowDetails.isTrusted
    }

    private func refreshLoginStatus() {
        loginStatus = switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        case .notRegistered: .notRegistered
        @unknown default: .notRegistered
        }
    }

    // MARK: - Observing

    /// What can change while Settings is open: ⌘⇥'s status, the preferences, Accessibility
    /// access and whether it looks stale, and (while the user is in System Settings) the login item.
    private func observe() {
        observeShortcut(connection: connection)
        let defaults = NotificationCenter.default
        add(defaults, defaults.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                           queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendState() }
        })
        add(defaults, defaults.addObserver(forName: WindowDetails.staleDidChange, object: nil,
                                           queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendState() }
        })
        // Posted when any app's Accessibility access changes; the new state can lag it slightly.
        let distributed = DistributedNotificationCenter.default()
        add(distributed, distributed.addObserver(forName: .accessibilityChanged, object: nil,
                                                 queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.accessibilityChanged() }
        })
        // Settings coming forward: the user may have approved or removed Tabber in System Settings meanwhile.
        let workspace = NSWorkspace.shared.notificationCenter
        add(workspace, workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                                             queue: .main) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            MainActor.assumeIsolated { self?.activated(pid) }
        })
    }

    private func add(_ center: NotificationCenter, _ token: any NSObjectProtocol) {
        observers.append((center, token))
    }

    private func stopObserving() {
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        trustRecheck?.cancel()
        trustRecheck = nil
    }

    /// Follows `shortcut.status` while this connection lasts, one change at a time.
    private func observeShortcut(connection observed: Int) {
        withObservationTracking {
            _ = shortcut.status
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.child != nil, self.connection == observed else { return }
                    self.sendState()
                    self.observeShortcut(connection: observed)
                }
            }
        }
    }

    private func accessibilityChanged() {
        refreshTrust()
        sendState()
        trustRecheck?.cancel()
        trustRecheck = Task { [weak self] in
            try? await Task.sleep(for: Self.trustRecheckDelay)
            guard !Task.isCancelled, let self else { return }
            self.refreshTrust()
            self.sendState()
        }
    }

    private func activated(_ pid: pid_t?) {
        guard showWatch.activated(pid, settings: child?.pid) else { return }
        refreshTrust()
        refreshLoginStatus()
        sendState()
    }
}

private extension Notification.Name {
    /// Distributed when any app's Accessibility access changes (undocumented, but what
    /// System Settings posts); distributed notifications can only be named, not typed.
    static let accessibilityChanged = Notification.Name("com.apple.accessibility.api")
}
