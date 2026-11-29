import AppKit
import CoreGraphics
import Darwin
import Dispatch
import Foundation
import os

/// Runs switcher sessions: feeds `SwitcherState` with hot keys, the session
/// timer and workspace changes, and applies its effects.
final class SwitcherController: SessionHost {
    private static let log = Logger(category: "SwitcherController")
    /// Intervals for Instruments: the session keys' registration and ⌘⇥ to the first show.
    private static let signposter = OSSignposter(logger: log)
    /// Resolving the listed apps' names ahead, during the hold-back (`warmNames`).
    private static let namesQueue = DispatchQueue(label: "com.picardas.Tabber.SwitcherController.names",
                                                  qos: .utility, autoreleaseFrequency: .workItem)
    /// The spaces read ahead after a session (`warmWindowDetails`). Its own queue, so a slow
    /// read never holds up the names.
    private static let spacesQueue = DispatchQueue(label: "com.picardas.Tabber.SwitcherController.spaces",
                                                   qos: .utility, autoreleaseFrequency: .workItem)
    /// How long the initial ⌘⇥ read (`!refreshing`) budgets across apps, window list, spaces and Accessibility.
    private static let openReadBudget: Duration = .milliseconds(60)
    /// Floor for the Accessibility read budget on the initial ⌘⇥ read.
    private static let minimumDetailsBudget: Duration = .milliseconds(20)
    /// How long an activation Tabber caused (hiding or quitting from the switcher) is let through.

    /// External dependencies injected for testing without touching live Carbon hot keys,
    /// CGS symbolic hot keys, `TabberGuard`, `UserDefaults.standard`, or live system reads.
    struct Dependencies {
        struct Display: Equatable {
            var frame: CGRect
            var scale: CGFloat
        }

        struct SyntheticApp {
            var info: AppInfo
            var name: String
            var icon: NSImage? = nil
        }

        struct WorkspaceSnapshot {
            var apps: [AppInfo]
            var frontmost: AppInfo?
            var runningApplications: [pid_t: NSRunningApplication] = [:]
            var syntheticApps: [pid_t: SyntheticApp] = [:]
        }

        var defaults: UserDefaults = .standard
        var hotKeys: HotKeys? = nil
        var scrollTap: ScrollTap? = nil
        var makePanel: ((DisplayOptions) -> SwitcherPanel)? = nil
        var displayOptions: (() -> DisplayOptions)? = nil
        var now: @MainActor @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        var timing: @MainActor @Sendable () -> SwitcherState.Timing = {
            SwitcherState.Timing(repeatDelay: NSEvent.keyRepeatDelay, repeatInterval: NSEvent.keyRepeatInterval)
        }
        var commandIsDown: () -> Bool = {
            CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand)
        }
        var optionIsDown: () -> Bool = {
            CGEventSource.flagsState(.combinedSessionState).contains(.maskAlternate)
        }
        var sessionDictionary: () -> [String: Any]? = {
            CGSessionCopyCurrentDictionary() as? [String: Any]
        }
        var displays: () -> [Display] = {
            NSScreen.screens.map { Display(frame: $0.frame, scale: $0.backingScaleFactor) }
        }
        var screenBounds: () -> [CGRect] = { WindowList.screenBounds() }
        var workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
        var defaultCenter: NotificationCenter = .default
        var lockCenter: NotificationCenter? = nil
        var isTrusted: () -> Bool = { WindowDetails.isTrusted }
        var readWorkspace: @MainActor () -> WorkspaceSnapshot = {
            let running = NSWorkspace.shared.runningApplications
            let runningMap = Dictionary(running.map { ($0.processIdentifier, $0) },
                                        uniquingKeysWith: { first, _ in first })
            return WorkspaceSnapshot(
                apps: running.map { AppInfo($0) },
                frontmost: NSWorkspace.shared.frontmostApplication.map { AppInfo($0) },
                runningApplications: runningMap
            )
        }
        var frontmostPID: () -> pid_t? = {
            NSWorkspace.shared.frontmostApplication?.processIdentifier
        }
        var readWindowList: (_ includeOtherSpaces: Bool) -> (windows: [WindowInfo], numbers: [pid_t: Set<CGWindowID>]) = {
            WindowList.read(includeOtherSpaces: $0)
        }
        var spacesAvailable: () -> Bool = { WindowSpaces.isAvailable }
        var stageManagerState: () -> StageManagerState = { StageManagerState.current }
        var readSpaces: ((_ budget: Duration, _ tagCandidates: [CGWindowID], _ smallShownCandidates: [CGWindowID]) -> (SpaceSnapshot?, SpacesReader.StageTimes))? = nil
        var readDetails: ((_ pids: [pid_t], _ launchDates: [pid_t: Date], _ titles: Bool, _ trusted: Bool, _ list: WindowDetails.WindowListCheck, _ budget: Duration) -> WindowDetailsSnapshot?)? = nil
        var windowExists: (CGWindowID) -> Bool = { WindowList.exists($0) }
        var setWindowCycleGuard: (@escaping (Bool) -> Void, @escaping () -> Bool) -> Void = {
            NativeSwitcher.setWindowCycleGuard($0, isGuarded: $1)
        }
        var guardIsReady: (() -> Bool)? = nil
        var guardLossesUsedUp: (() -> Bool)? = nil
        var guardStart: ((@escaping @MainActor (Bool) -> Void) -> Void)? = nil
        var guardRestartAfterLoss: ((@escaping @MainActor (Bool) -> Void) -> Void)? = nil
        var guardStop: ((_ restored: Bool?) -> Void)? = nil
        var guardSetOnLost: ((@escaping () -> Void) -> Void)? = nil
        var disableNativeSwitcher: () -> Bool = { NativeSwitcher.disable() }
        var restoreNativeSwitcher: () -> NativeSwitcherRestore = { NativeSwitcher.restoreReport() }
        var reassertNativeSwitcher: () -> Bool = { NativeSwitcher.reassert() }
        /// Whether the system switcher has ⌘⇥ (or, `backward`, ⌘⇧⇥) now.
        var systemSwitcherIsOn: (_ backward: Bool) -> Bool? = { NativeSwitcher.systemSwitcherIsOn(backward: $0) }
        var onActivate: ((_ item: SwitcherItemID, _ restore: RestoreAction) -> Void)? = nil
        var onHide: ((pid_t) -> Void)? = nil
        var onCancelPendingActivation: (() -> Void)? = nil
        var performReadAhead: Bool = true
        /// Runs `retry` on the main thread after `after` seconds (`HandBackRetry`); returns what cancels it.
        var scheduleHandBackRetry: (_ after: Double, _ retry: @escaping @MainActor () -> Void) -> () -> Void = {
            delay, retry in
            let task = Task { @MainActor in
                guard (try? await Task.sleep(for: .seconds(delay))) != nil else { return }
                retry()
            }
            return { task.cancel() }
        }
    }

    private enum AppEntry {
        case running(NSRunningApplication)
        case synthetic(Dependencies.SyntheticApp)

        var info: AppInfo {
            switch self {
            case let .running(app): AppInfo(app)
            case let .synthetic(app): app.info
            }
        }

        var pid: pid_t { info.pid }
        /// The app's bundle ID, for Q (`SessionActions.mayQuit`); nil for a synthetic app.
        var bundleID: String? {
            switch self {
            case let .running(app): app.bundleIdentifier
            case .synthetic: nil
            }
        }
        var isHidden: Bool {
            switch self {
            case let .running(app): app.isHidden
            case let .synthetic(app): app.info.isHidden
            }
        }
        var launchDate: Date? { info.launchDate }
    }

    /// Whether ⌘⇥ is Tabber's rather than the system switcher's, and if not, why.
    let shortcut = ShortcutState()
    /// Gives ⌘⇥ back to macOS if Tabber dies without quitting.
    let shortcutGuard = ShortcutGuard()
    /// Called when Tabber gives ⌘⇥ back to the system switcher by itself (TabberGuard can't
    /// be kept running), with what its owner does next (`GuardLossPolicy.afterGiveBack`): retry
    /// as after a failed start, or, once the losses are used up, leave ⌘⇥ with macOS and say so.
    var onGaveBack: (@MainActor (GuardLossPolicy.AfterGiveBack) -> Void)?
    /// Called when ⌘⇥ changed hands in a way Settings must say, with the new status: it turned out to
    /// be someone else's after Tabber had it (a reassert failed), or Tabber had to keep it because the
    /// system switcher wouldn't turn back on (`.restoreFailed`). Its owner opens Settings.
    var onShortcutLost: (@MainActor (ShortcutStatus) -> Void)?
    /// Called when the user presses ⌘, while the switcher is open, so its owner opens Settings.
    var onOpenSettings: (@MainActor () -> Void)?
    /// Whether ⌘⇥ is Tabber's now.
    var ownsShortcut: Bool { shortcut.status == .owned }
    var isSessionActive: Bool { runner.isActive }
    var sessionState: SwitcherState { runner.state }
    var activePanel: SwitcherPanel? { panel }
    var activeLayoutStyle: WindowsLayoutStyle { sessionLayoutStyle }
    var hasPendingMemoryRelease: Bool { pendingRelease != nil }
    var pendingCriticalMemoryRelease: Bool? { pendingRelease }

    private let dependencies: Dependencies
    /// Set by the first `start`: the hot keys' handlers and the workspace observers are in place.
    private var started = false
    /// TabberGuard ended during a session; it's restarted when the session ends.
    private var restartGuardAfterSession = false
    /// Bumped by each `start`: the guard's answer to an earlier one is ignored.
    private var startGeneration = 0
    /// Whether a `start` is waiting for the guard's answer.
    private var startPending = false

    /// ⌘⇥ is being given back, but the system switcher wouldn't turn back on (`HandBack`): Tabber's
    /// hot key is kept until a restore works, and then the status becomes `final`.
    private struct PendingHandBack {
        var final: ShortcutStatus
        /// For a give-back: what its owner does once it's done (`onGaveBack`); nil for Pause.
        var afterGiveBack: GuardLossPolicy.AfterGiveBack?
        var retry = HandBackRetry()
    }
    /// The hand-back waiting for a restore that works; nil when there's none.
    private var pendingHandBack: PendingHandBack?
    /// Cancels the scheduled retry of `pendingHandBack`.
    private var cancelHandBackRetry: (() -> Void)?
    /// A retry came during a session; it runs when the session ends.
    private var handBackAfterSession = false

    /// ⌘⇥, ⌘⇧⇥ and the session keys.
    private let hotKeys: HotKeys
    /// Brings the chosen app forward, and hides apps.
    private let activator = AppActivator()
    /// Tabber's own pid: never listed or acted on.
    private let ownPID = getpid()
    /// Feeds the session's state machine and holds the session keys and the tick while needed.
    private lazy var runner = SessionRunner(host: self, timing: dependencies.timing,
                                            now: dependencies.now)
    /// Apps by most recent use, kept between sessions.
    private var mru = MRUList()
    /// Turns scrolling over the panel into steps; reset at each session's start.
    private var scrollStepper = ScrollStepper()
    /// Takes scrolls anywhere while the panel shows (Accessibility; `ScrollTap`).
    private let scrollTap: ScrollTap
    /// The session's apps, dropped when it ends.
    private var sessionApps: [pid_t: AppEntry] = [:]
    /// The activations H, Q and W let through without ending the session (`ActivationAllowance`):
    /// hiding or quitting the app in front makes macOS activate another one, and a save prompt brings
    /// its app forward. Anything else still ends it.
    private var allowance = ActivationAllowance()
    /// The session's token for Q's and W's presses (`QuitRequest`, `WindowDetails.close`): one from an earlier session is dropped.
    private var sessionGeneration = 0
    /// Q's and W's presses under way, and what decides them (`SessionActions`).
    private var actions = SessionActions()
    /// Per-⌘⇥ failures of the tags' sanity checks in a row (`WindowTagsCheck.Tally`).
    private var tagsTally = WindowTagsCheck.Tally()
    /// The mode the last read was for: titles are forgotten when it changes.
    private var lastAllWindows: Bool?
    /// Why Q or W beeped this session, each logged once (`beep(_:)`).
    private var beepsLogged: Set<SessionActions.Refusal> = []
    /// This session's windows by state, for restoring a minimized or hidden app on switch.
    private var sessionWindows: [ClassifiedWindow] = []
    /// The listed windows' titles (Accessibility only), for the all-windows mode's labels.
    private var sessionTitles: [CGWindowID: String] = [:]
    /// The last Windows-mode session's windows elsewhere that AXWindows lacked, per app read
    /// (`SwitcherSnapshot.Result.unexplained`), for the read-ahead after it. Window numbers only.
    private var lastUnexplained: [pid_t: Set<CGWindowID>] = [:]
    /// The shown panel's untitled windows, watched for a moment so one only passing through (a full-screen
    /// transition's) is replaced while the panel is open (`TransientWatch`, `refreshSession`).
    private var transientWatch = TransientWatch()
    /// What the kept elements are checked against after this ⌘⇥ (`WindowDetails.noteSession`): the raw
    /// window list, the windows shown on any space, and AXWindows' windows per app. Window numbers only.
    private var keptCheck: SessionOpening.KeptCheck?
    /// Whether Tabber had the Accessibility permission at this session's ⌘⇥: read once per ⌘⇥
    /// (`WindowDetails.isTrusted`) and passed down to the read, the log, the restore and the commit.
    private var sessionTrusted = false
    /// The app in front when the session opened: macOS can announce it as activated
    /// again mid-session (when another app quits), which isn't focus moving.
    private var sessionFrontmost: pid_t?
    /// The switcher's panel, kept hidden between sessions; rebuilt when the display options change.
    private var panel: SwitcherPanel?
    /// Apps' names as shown, resolved ahead during the hold-back (`AppNameCache`).
    private let appNames = AppNameCache(resolver: SwitcherController.resolveName)
    /// Memory pressure that came during a session, to act on once it ends: true if critical.
    private var pendingRelease: Bool?
    /// The accessibility display settings read at the last ⌘⇥, which the panel is built for.
    private var displayOptions = DisplayOptions()
    /// The session's one-shot tick (`SessionTick`), armed by `SessionRunner` and only during a session.
    private var timer: DispatchSourceTimer?
    /// The tick's fires this session, by what each was armed for (logged as the session ends).
    private var tickCount = SessionTick.Count()
    /// What sent the `.tick` being handled, for the commit's log line; set only around that send.
    private var tickSource: SessionTick.Source?
    /// When the panel last became key (`SessionRunner`'s clock); nil while it isn't key.
    private var panelKeyAt: TimeInterval?
    /// The kill switch `switcher.disableModifierCommit`, read as each session begins.
    private var modifierCommitDisabled = false
    /// Keeps the session from being throttled (App Nap) while it lasts.
    private var activity: NSObjectProtocol?
    /// Tracks screen-lock and console-session transitions alongside `CGSessionCopyCurrentDictionary`.
    private var sessionLock = SessionLock()
    /// The workspace's typed messages, observed for the app's life.
    private var observations: [NotificationCenter.ObservationToken] = []
    /// Observes screen lock/unlock distributed notifications with `.deliverImmediately`.
    private var lockBridge: LockNotificationBridge?
    /// Locale changes, which change Finder's display names.
    private var localeObserver: NotificationCenter.ObservationToken?
    /// Display changes, observed only during a session; nothing is watched while idle.
    private var screenObserver: NotificationCenter.ObservationToken?
    /// Windows layout style resolved once per session when session keys register, reused in `showPanel`.
    private var sessionLayoutStyle: WindowsLayoutStyle = .icons
    /// Each display's full frame and scale when the session began. The panel is laid
    /// out on full frames, so only a change to these makes its geometry stale; the Dock
    /// resizing (as it does when one of many apps quits) changes only the visible frame.
    private var sessionDisplays: [Dependencies.Display] = []

    /// From ⌘⇥ to the panel's first draw, to spot a hitch drawing icons.
    private struct ShowTiming {
        var interval: OSSignpostIntervalState
        var opened: ContinuousClock.Instant
    }
    /// The show being timed, from ⌘⇥ until the panel shows or the session ends.
    private var showTiming: ShowTiming?
    /// How long this ⌘⇥'s reads held it, logged with the first show ("Show stages: …").
    private var showStages: ShowStages?
    /// The read ahead a second after each session, canceled by the next.
    private var warmTask: Task<Void, Never>?
    /// Until the panel has been drawn once, nothing (icons included) is cached.
    private var isColdShow = true

    init(dependencies: Dependencies = Dependencies()) {
        self.dependencies = dependencies
        self.hotKeys = dependencies.hotKeys ?? HotKeys(store: dependencies.defaults)
        let tap = dependencies.scrollTap ?? ScrollTap(store: dependencies.defaults)
        self.scrollTap = tap
        tap.onScroll = { [weak self] in self?.scrolled($0) }
        // Hot key 27 is suspended only while ⌘⇥ is Tabber's and TabberGuard is ready to restore it.
        dependencies.setWindowCycleGuard({ [weak guardRef = shortcutGuard] armed in
            guardRef?.setWindowCycleArmed(armed)
        }, { [weak self] in
            guard let self else { return false }
            return self.ownsShortcut && self.isGuardReady
        })
    }

    isolated deinit {
        cancelHandBackRetry?()
        stopTick()
        warmTask?.cancel()
        warmTask = nil
        activator.cancelPending()
        scrollTap.tearDown()
        hotKeys.unregisterSession()
        hotKeys.unregisterSwitcher()
        for token in observations {
            dependencies.workspaceCenter.removeObserver(token)
        }
        if let screenObserver {
            dependencies.defaultCenter.removeObserver(screenObserver)
        }
        if let localeObserver {
            dependencies.defaultCenter.removeObserver(localeObserver)
        }
        panel?.close()
    }

    /// Cancels any active session, stops timers and taps, and removes observers/panel for clean teardown in tests.
    func tearDown() {
        if runner.isActive { send(.cancel) }
        cancelHandBackRetry?()
        cancelHandBackRetry = nil
        stopTick()
        warmTask?.cancel()
        warmTask = nil
        cancelPendingActivation()
        scrollTap.tearDown()
        hotKeys.unregisterSession()
        hotKeys.unregisterSwitcher()
        for token in observations {
            dependencies.workspaceCenter.removeObserver(token)
        }
        observations = []
        if let screenObserver {
            dependencies.defaultCenter.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        if let localeObserver {
            dependencies.defaultCenter.removeObserver(localeObserver)
            self.localeObserver = nil
        }
        lockBridge = nil
        panel?.close()
        panel = nil
    }

    private var isGuardReady: Bool {
        dependencies.guardIsReady?() ?? shortcutGuard.isReady
    }

    private var isGuardLossesUsedUp: Bool {
        dependencies.guardLossesUsedUp?() ?? shortcutGuard.lossesUsedUp
    }

    private func startGuard(_ completion: @escaping @MainActor (Bool) -> Void) {
        if let guardStart = dependencies.guardStart {
            guardStart(completion)
        } else {
            shortcutGuard.start(completion: completion)
        }
    }

    private func restartGuardAfterLoss(_ completion: @escaping @MainActor (Bool) -> Void) {
        if let guardRestartAfterLoss = dependencies.guardRestartAfterLoss {
            guardRestartAfterLoss(completion)
        } else {
            shortcutGuard.restartAfterLoss(completion: completion)
        }
    }

    private func stopGuard(restored: Bool? = nil) {
        if let guardStop = dependencies.guardStop {
            guardStop(restored)
        } else if let restored {
            shortcutGuard.stop(restored: restored)
        } else {
            shortcutGuard.stop()
        }
    }

    private func setGuardOnLost(_ handler: @escaping () -> Void) {
        if let guardSetOnLost = dependencies.guardSetOnLost {
            guardSetOnLost(handler)
        } else {
            shortcutGuard.onLost = handler
        }
    }

    private func cancelPendingActivation() {
        activator.cancelPending()
        dependencies.onCancelPendingActivation?()
    }

    /// Takes ⌘⇥ over from the system switcher, unless `blocked` says why not
    /// (`TakeoverGate`, safe mode, the kill switch, another copy owning it). While the
    /// system switcher is on it holds ⌘⇥ and the hot key can't be registered, so it's
    /// turned off first, and straight back on if Tabber still can't take the shortcut.
    /// Asynchronous: the helper (TabberGuard) has to say it's ready first. `completion`
    /// gets the status, once, unless a later `start` supersedes this one. Safe to call
    /// again to retry.
    func start(blocked: ShortcutStatus? = nil, request: HandBack.Request = .automatic,
               completion: @escaping @MainActor (ShortcutStatus) -> Void = { _ in }) {
        // Tabber is keeping ⌘⇥ only until the system switcher turns back on: no guard or takeover
        // runs over that, unless the user resumes (`HandBack.start`), and the start is a try at
        // finishing it instead. A blocked one ends it in the block's status.
        if let pending = pendingHandBack {
            switch HandBack.start(pausing: pending.final == .switchedOff, request: request, blocked: blocked) {
            case .retryRestore:
                retryHandBack()
                return completion(shortcut.status)
            case let .retarget(final):
                retargetHandBack(to: final)
                retryHandBack()
                return completion(shortcut.status)
            case .takeOver:
                Self.log.notice("Taking ⌘⇥ back over a hand-back to \(String(describing: pending.final), privacy: .public)")
                dropHandBack()
            }
        }
        guard !ownsShortcut else { return completion(.owned) }
        if !started {
            started = true
            hotKeys.onPress = { [weak self] in self?.pressed($0) }
            hotKeys.onRelease = { [weak self] action in
                guard let event = SessionKeyRouter.release(Self.routerKey(for: action)) else { return }
                self?.send(event)
            }
            observeWorkspace()
            seedMRU()
        }
        startGeneration += 1
        let generation = startGeneration
        if let blocked {
            // A start still waiting for the helper is superseded, and its helper isn't needed.
            if startPending {
                startPending = false
                stopGuard()
            }
            shortcut.status = blocked
            Self.log.notice("Leaving ⌘⇥ to the system switcher: \(String(describing: blocked), privacy: .public)")
            return completion(blocked)
        }
        // ⌘⇥ is taken only once TabberGuard says it's ready: without it, a crash or a force
        // quit would leave the Mac with no app switcher until Tabber was opened again. If it
        // doesn't get ready, the system switcher keeps ⌘⇥ (`.unprotected`; Settings offers
        // Try Again). Starting it waits off the main thread, so ⌘⇥ presses don't queue behind it.
        shortcut.status = .starting
        startPending = true
        setGuardOnLost { [weak self] in self?.guardLost() }
        startGuard { [weak self] ready in
            guard let self, generation == self.startGeneration else { return }
            self.startPending = false
            completion(self.takeOver(guardReady: ready))
        }
    }

    /// The rest of `start`, once the helper has answered. A failed takeover's own restore is
    /// backed by the ready helper's EOF (`stopGuard()`), so its result isn't needed here. Over a hot
    /// key Tabber still holds (Resume during a hand-back), a takeover that fails hands ⌘⇥ back
    /// (`handBackAfterRetake`) rather than leaving the hot key behind.
    private func takeOver(guardReady: Bool) -> ShortcutStatus {
        let retaking = hotKeys.hasSwitcherRegistration
        guard guardReady else {
            Self.log.error("Leaving ⌘⇥ to the system switcher: TabberGuard isn't ready")
            if retaking { return handBackAfterRetake(to: .unprotected, afterGiveBack: GuardLossPolicy.afterGiveBack(lossesUsedUp: isGuardLossesUsedUp)) }
            // The system switcher wasn't touched by this start (a restore that failed at launch is
            // retried by the app delegate).
            stopGuard(restored: true)
            shortcut.status = .unprotected
            return .unprotected
        }
        guard dependencies.disableNativeSwitcher() else {
            if retaking { return handBackAfterRetake(to: .takenElsewhere, afterGiveBack: nil) }
            stopGuard()
            shortcut.status = .takenElsewhere
            return .takenElsewhere
        }
        guard hotKeys.registerSwitcher() else {
            _ = dependencies.restoreNativeSwitcher()
            stopGuard()
            shortcut.status = .takenElsewhere
            return .takenElsewhere
        }
        shortcut.status = .owned
        // The test runner waits for this line before pressing ⌘⇥.
        Self.log.notice("Owns ⌘⇥")
        if dependencies.performReadAhead { warmWindowDetails() }
        return .owned
    }

    /// A takeover over Tabber's still-registered hot key failed: ⌘⇥ is handed back as Pause and
    /// give-back do, so the hot key goes only once the system switcher is back on. Done at once, it's
    /// reported by the start's completion alone; still pending, `afterGiveBack` is reported when it's
    /// done (`onGaveBack`), as for a give-back.
    private func handBackAfterRetake(to final: ShortcutStatus,
                                     afterGiveBack: GuardLossPolicy.AfterGiveBack?) -> ShortcutStatus {
        handBack(to: final, afterGiveBack: nil)
        pendingHandBack?.afterGiveBack = afterGiveBack
        return shortcut.status
    }

    /// The helper ended while Tabber has ⌘⇥. It may have turned the system switcher
    /// back on (as if Tabber had died). It's restarted now if no session is open, else when
    /// the session ends, and ⌘⇥ is taken back only once the new helper is ready.
    private func guardLost() {
        switch GuardLossPolicy.loss(ownsShortcut: ownsShortcut, sessionActive: runner.isActive) {
        case .ignore: break
        case .restartAfterSession: restartGuardAfterSession = true
        case .restartNow: restartGuard()
        }
    }

    private func restartGuard() {
        restartGuardAfterSession = false
        restartGuardAfterLoss { [weak self] ready in
            guard let self else { return }
            switch GuardLossPolicy.restarted(ownsShortcut: self.ownsShortcut, ready: ready) {
            case .ignore: break
            case .giveBack: self.giveBack()
            // The lost helper may have turned the system switcher back on.
            case .reassert: _ = self.reassertOrGiveWay()
            }
        }
    }

    /// Turns the system switcher off again if something turned it on. If that fails, ⌘⇥ is
    /// someone else's now (`GuardLossPolicy.reassert`): the hot key goes, so the two never both
    /// answer, TabberGuard stops, and Settings opens to say so.
    private func reassertOrGiveWay() -> Bool {
        let succeeded = dependencies.reassertNativeSwitcher()
        for step in GuardLossPolicy.reassert(succeeded: succeeded) {
            switch step {
            case .unregister: hotKeys.unregisterSwitcher()
            case .stopGuard: stopGuard()
            case .tellUser:
                Self.log.error("⌘⇥ is someone else's now: turning the system switcher off again failed")
                shortcut.status = .takenElsewhere
                onShortcutLost?(.takenElsewhere)
            }
        }
        return succeeded
    }

    /// The helper can't be kept running (its losses are used up, or a restart isn't ready):
    /// ⌘⇥ goes back to the system switcher, as a crash would otherwise leave none. Tabber's hot key
    /// goes only once the system switcher is back on (`handBack`); `onGaveBack` is called then.
    func giveBack() {
        Self.log.error("Giving ⌘⇥ back to the system switcher: TabberGuard can't be kept running")
        cancelPendingActivation()
        if runner.isActive { send(.cancel) }
        handBack(to: .unprotected, afterGiveBack: GuardLossPolicy.afterGiveBack(lossesUsedUp: isGuardLossesUsedUp))
    }

    /// Lets go of ⌘⇥ for the system switcher, turning it back on first (`HandBack`): if that fails,
    /// Tabber keeps its hot key and answers ⌘⇥ (a press is left to the system switcher whenever it
    /// reads on), says `.restoreFailed`, and tries again on `HandBackRetry`'s schedule. Once a
    /// restore works, the status becomes `final`, and a give-back is reported (`onGaveBack`).
    private func handBack(to final: ShortcutStatus, afterGiveBack: GuardLossPolicy.AfterGiveBack?) {
        let retrying = pendingHandBack != nil
        let restore = dependencies.restoreNativeSwitcher()
        for step in HandBack.steps(restore: restore, retrying: retrying,
                                   holdsHotKey: hotKeys.hasSwitcherRegistration) {
            switch step {
            case .unregister:
                hotKeys.unregisterSwitcher()
            case let .stopGuard(quit):
                stopGuard(restored: quit)
            case .finish:
                let tries = pendingHandBack.map { $0.retry.attempts + 1 }
                cancelHandBackRetry?()
                cancelHandBackRetry = nil
                pendingHandBack = nil
                handBackAfterSession = false
                shortcut.status = final
                if let tries {
                    Self.log.notice("System switcher back on after \(tries, privacy: .public) tries; ⌘⇥ given back")
                }
                if let afterGiveBack { onGaveBack?(afterGiveBack) }
            case .keepAnswering:
                var pending = pendingHandBack ?? PendingHandBack(final: final, afterGiveBack: afterGiveBack)
                pending.final = final
                pending.afterGiveBack = afterGiveBack
                let delay = pending.retry.next()
                pendingHandBack = pending
                shortcut.status = HandBack.failedStatus(final: final)
                cancelHandBackRetry?()
                cancelHandBackRetry = dependencies.scheduleHandBackRetry(delay) { [weak self] in
                    self?.handBackRetryFired()
                }
            case .tellUser:
                Self.log.error("Turning the system switcher back on failed; keeping ⌘⇥ until it works (no crash protection)")
                onShortcutLost?(shortcut.status)
            }
        }
    }

    /// A scheduled retry of the pending hand-back: now, or once the open session ends.
    private func handBackRetryFired() {
        cancelHandBackRetry = nil
        guard let pending = pendingHandBack else { return }
        switch HandBack.retryTiming(sessionActive: runner.isActive) {
        case .afterSession:
            handBackAfterSession = true
            Self.log.debug("Giving ⌘⇥ back after the session")
        case .now:
            handBack(to: pending.final, afterGiveBack: pending.afterGiveBack)
        }
    }

    /// Settings' Try Again while Tabber keeps ⌘⇥ for a system switcher that wouldn't turn back on:
    /// tries the restore now, and the schedule starts over.
    func retryHandBack() {
        guard var pending = pendingHandBack else { return }
        cancelHandBackRetry?()
        cancelHandBackRetry = nil
        pending.retry.reset()
        pendingHandBack = pending
        handBackRetryFired()
    }

    /// A blocked start over the pending hand-back (`HandBack.start`): it now ends in `final`, the
    /// block's status, with no give-back report. Said at once, as the retry may wait for a session.
    private func retargetHandBack(to final: ShortcutStatus) {
        guard var pending = pendingHandBack else { return }
        if pending.final != final {
            Self.log.notice("""
                Handing ⌘⇥ back to \(String(describing: final), privacy: .public) instead of \
                \(String(describing: pending.final), privacy: .public): takeover is blocked
                """)
        }
        pending.final = final
        pending.afterGiveBack = nil
        pendingHandBack = pending
        shortcut.status = HandBack.failedStatus(final: final)
    }

    /// Ends the pending hand-back unfinished: the user chose Tabber's ⌘⇥ again. Its hot key stays
    /// registered for the start that follows (`takeOver`).
    private func dropHandBack() {
        cancelHandBackRetry?()
        cancelHandBackRetry = nil
        pendingHandBack = nil
        handBackAfterSession = false
    }

    /// Pauses Tabber's ⌘⇥ takeover. Resuming is the owner's `start(blocked:)`, with its
    /// `TakeoverGate` decision (the kill switch, safe mode), which this type doesn't know.
    func pause() {
        cancelPendingActivation()
        if runner.isActive { send(.cancel) }
        startGeneration += 1
        startPending = false
        restartGuardAfterSession = false
        // Tabber's hot key goes once the system switcher is back on (`handBack`).
        handBack(to: .switchedOff, afterGiveBack: nil)
        Self.log.notice("Paused ⌘⇥ takeover")
    }

    private static func routerKey(for action: HotKeyAction) -> SessionKeyRouter.Key {
        switch action {
        case .next: .next
        case .previous: .previous
        case let .session(sessionAction): .session(sessionAction)
        }
    }

    private func pressed(_ action: HotKeyAction) {
        switch SessionKeyRouter.press(Self.routerKey(for: action), isSessionActive: runner.isActive) {
        case let .open(backward):
            open(backward: backward)
        case let .send(event):
            send(event)
        case .cancelAndOpenSettings:
            send(.cancel)
            onOpenSettings?()
        case .ignore:
            break
        }
    }

    private func open(backward: Bool) {
        // A commit's fade still under way ends now, so this session shows as any other does.
        panel?.cutFade()
        // Memory pressure that waited for that fade waits no longer if no session follows
        // (the screen locked, ⌘⇥ elsewhere, nothing to switch to); a session keeps it for its end.
        defer { if !runner.isActive { releasePendingMemory() } }
        // Carbon hot keys still arrive at the lock screen, and the lock notice can come late.
        guard !sessionIsBlocked else {
            // Kept on disk: if the key ever stayed set after unlocking, this is why ⌘⇥ did nothing.
            Self.log.notice("Not opening: the screen is locked")
            return
        }
        // Something may have turned the system switcher back on; then both would answer. Taken
        // back only while the helper is ready: while it restarts, it's left as it is (`restartGuard`).
        // The system switcher's state is read only when the helper isn't ready, as before, and for the
        // pressed shortcut: ⌘⇧⇥ is the system's hot key 2, which a half-done restore may leave off.
        let guardReady = isGuardReady
        switch GuardLossPolicy.press(guardReady: guardReady,
                                     systemSwitcherIsOn: guardReady ? nil : dependencies.systemSwitcherIsOn(backward)) {
        case .reassert:
            guard reassertOrGiveWay() else { return }
        case .leaveToSystem:
            // The lost helper turned the system switcher back on: it answers this ⌘⇥.
            Self.log.info("Leaving ⌘⇥ to the system switcher while TabberGuard restarts")
            return
        case .open:
            break
        }
        cancelPendingActivation()
        // The hold-back counts from after pre-session checks/reassert, not from after the reads below
        // (window spaces, Accessibility), which can take tens of milliseconds.
        let pressedAt = runner.now()
        // The session keys are taken before the reads, so a quick ⌘⇥Q or ⌘⇥H can't reach the app in
        // front, and go back if no session follows (`SessionRunner.open`).
        var snapshot: SwitcherSnapshot.Result?
        let isOpen = runner.open(backward: backward, pressedAt: pressedAt) {
            let (opening, result) = readSession()
            snapshot = result
            return opening
        }
        // Checked after the open is sent, so it isn't on the way to the panel.
        if let check = keptCheck {
            keptCheck = nil
            WindowDetails.noteSession(windowNumbers: check.numbers, shown: check.shown, listed: check.listed,
                                      accepted: snapshot?.acceptedAX ?? [:])
        }
        // Counted after the open is sent, so the counting isn't on the way to the panel.
        if let snapshot {
            if let titleMatch = snapshot.titleMatch { logTitles(titleMatch.report) }
            if !snapshot.phantoms.isEmpty { Self.log.info("\(snapshot.phantoms.line, privacy: .public)") }
            if snapshot.idContradictions > 0 {
                Self.log.debug("Window IDs: \(snapshot.idContradictions, privacy: .public) contradicted, left unmatched")
                for note in snapshot.contradictionNotes { Self.log.debug("\(note.line, privacy: .public)") }
            }
            for untitled in snapshot.titleMatch?.report.untitled ?? [] {
                Self.log.debug("\(untitled.line, privacy: .public)")
            }
        }
        guard isOpen else {
            clearSessionData()
            endShowTiming(shown: false)
            return
        }
        if visibilityPolicy().allWindows, sessionTrusted {
            transientWatch = TransientWatch(windows: TransientWatch.untitled(runner.state.items, titles: sessionTitles))
        }
        warmNames()
    }

    /// The read at ⌘⇥, once the session keys are taken: the windows, the spaces,
    /// Accessibility and the snapshot, kept for the session; what to open on, and the snapshot to log.
    /// `refreshing`: the session read again while it's open (`refreshSession`): no show timing, no options line.
    private func readSession(refreshing: Bool = false) -> (SessionRunner.Opening, SwitcherSnapshot.Result) {
        let readStart = ContinuousClock.now
        if !refreshing { showTiming = ShowTiming(interval: Self.signposter.beginInterval("Show"), opened: readStart) }

        let policy = visibilityPolicy()
        // Once per ⌘⇥: each check asks the system, and a change is noted as it is read.
        let trusted = dependencies.isTrusted()
        sessionTrusted = trusted
        let appsStart = ContinuousClock.now
        let appsInterval = Self.signposter.beginInterval("Session.apps")
        let workspace = dependencies.readWorkspace()
        let apps = workspace.apps
        let frontmost = workspace.frontmost
        Self.signposter.endInterval("Session.apps", appsInterval)
        let appsTime = ContinuousClock.now - appsStart
        sessionFrontmost = frontmost?.pid
        let windowsStart = ContinuousClock.now
        let windowsInterval = Self.signposter.beginInterval("WindowList.read")
        let list = dependencies.readWindowList(policy.needsOffscreenWindows)
        Self.signposter.endInterval("WindowList.read", windowsInterval)
        let windowsTime = ContinuousClock.now - windowsStart
        let windows = list.windows
        let launchDates = SessionOpening.launchDates(apps)
        // Before any read starts: a change of mode forgets the reads made for the other.
        noteMode(policy)
        let readDeadline = refreshing ? nil : readStart + Self.openReadBudget
        func remainingDetailsBudget() -> Duration {
            guard let readDeadline else { return WindowDetails.budget }
            return min(WindowDetails.budget, max(Self.minimumDetailsBudget, readDeadline - .now))
        }
        func remainingSpacesBudget() -> Duration {
            guard let readDeadline else { return WindowSpaces.defaultBudget }
            return min(WindowSpaces.defaultBudget, max(.zero, readDeadline - .now))
        }
        // The spaces (and tags) are read when an off-screen window can be listed, and always in Apps
        // mode, where a closed window an app keeps would otherwise leave the app out (`wantsSpaces`).
        let wantsSpaces = policy.wantsSpaces
        let spacesAvailable = dependencies.spacesAvailable()
        // The Accessibility read runs alongside the spaces read's wait rather than after it,
        // on a guess checked once the spaces are back (`DetailsReadPlan`): the same read in the end.
        let started = DetailsReadPlan.predicted(policy, spacesAvailable: wantsSpaces && spacesAvailable)
        let detailsPIDs = SessionOpening.detailsPIDs(windows: windows, apps: apps, mru: mru, ownPID: ownPID)
        let listCheck = WindowDetails.WindowListCheck(windows: list.windows, numbers: list.numbers)
        let pending = (started == .none || dependencies.readDetails != nil) ? nil
            : WindowDetails.startRead(pids: detailsPIDs,
                                      launchDates: launchDates,
                                      titles: started == .titles, trusted: trusted,
                                      list: listCheck,
                                      budget: remainingDetailsBudget())
        let detectedStageManager = wantsSpaces && spacesAvailable ? dependencies.stageManagerState() : .unknown
        let smallShownCandidates = detectedStageManager == .off
            ? [] : AppFilter.smallShownTagCandidates(windows: windows, apps: apps, ownPID: ownPID)
        let (spaces, spacesTimes): (SpaceSnapshot?, SpacesReader.StageTimes)
        if wantsSpaces {
            let spacesBudget = remainingSpacesBudget()
            let tagCandidates = AppFilter.tagCandidates(windows: windows, apps: apps, ownPID: ownPID)
            if let readSpaces = dependencies.readSpaces {
                (spaces, spacesTimes) = readSpaces(spacesBudget, tagCandidates, smallShownCandidates)
            } else {
                (spaces, spacesTimes) = WindowSpaces.timedSnapshot(
                    budget: spacesBudget,
                    tagCandidates: tagCandidates,
                    smallShownCandidates: smallShownCandidates)
            }
        } else {
            (spaces, spacesTimes) = (nil, SpacesReader.StageTimes())
        }
        if !refreshing { logWindowOptions(policy, spaces: spaces, trusted: trusted) }
        let stageManager = spaces != nil ? detectedStageManager : .unknown
        var details: WindowDetailsSnapshot?
        var stages = ShowStages(lists: spacesTimes.lists, tags: spacesTimes.tags,
                                tagsStatus: spaces.map(\.tagsStatus), apps: appsTime, windows: windowsTime)
        let detailsWait = ContinuousClock.now
        switch DetailsReadPlan.resolve(started: started, needed: policy.detailsRead(hasSpaces: spaces != nil)) {
        case .none:
            details = nil
        case .useStarted:
            let interval = Self.signposter.beginInterval("WindowDetails.read")
            if let readDetails = dependencies.readDetails {
                details = readDetails(detailsPIDs, launchDates, started == .titles, trusted, listCheck,
                                      remainingDetailsBudget())
            } else {
                details = pending?.wait()
            }
            Self.signposter.endInterval("WindowDetails.read", interval)
            stages.detailsRead = started
        case let .readNow(need):
            // Not reached with a read started (`DetailsReadPlan`); if it were, that one ends first, freeing
            // its apps.
            let interval = Self.signposter.beginInterval("WindowDetails.read")
            _ = pending?.wait()
            if let readDetails = dependencies.readDetails {
                details = readDetails(detailsPIDs, launchDates, need == .titles, trusted, listCheck,
                                      remainingDetailsBudget())
            } else {
                details = WindowDetails.read(pids: detailsPIDs,
                                             launchDates: launchDates,
                                             titles: need == .titles, trusted: trusted,
                                             list: listCheck,
                                             budget: remainingDetailsBudget())
            }
            Self.signposter.endInterval("WindowDetails.read", interval)
            stages.detailsRead = need
        }
        if stages.detailsRead != .none { stages.details = .now - detailsWait }
        // What the read's window IDs are checked against (`AXWindowIDCheck`).
        details?.windowNumbers = list.numbers
        if let check = SessionOpening.keptCheck(allWindows: policy.allWindows, numbers: list.numbers, spaces: spaces,
                                                details: details) {
            keptCheck = check
        }
        // The four reads as one value (`SessionInputs`), as the recorder writes it.
        let inputs = SessionInputs(windows: windows, apps: apps, frontmost: frontmost,
                                   screens: policy.needsOffscreenWindows ? dependencies.screenBounds() : [],
                                   policy: policy, spaces: spaces, details: details, stageManager: stageManager,
                                   ownPID: ownPID)
        let includeWindowless = policy.allWindows && !policy.hideAppsWithoutWindows
        let snapshotStart = ContinuousClock.now
        let snapshotInterval = Self.signposter.beginInterval("SwitcherSnapshot.take")
        let snapshot = SwitcherSnapshot.take(inputs, mru: mru, now: .now, includeWindowlessApps: includeWindowless)
        Self.signposter.endInterval("SwitcherSnapshot.take", snapshotInterval)
        stages.snapshot = .now - snapshotStart
        if !refreshing { showStages = stages }
        if snapshot.tagsChecked { noteTagsCheck(snapshot.tagsFailure) }
        mru = snapshot.mru
        sessionWindows = snapshot.windows
        let listing = SessionOpening.listing(snapshot, allWindows: policy.allWindows, frontmost: frontmost, apps: apps,
                                             ownPID: ownPID, includeWindowlessApps: includeWindowless)
        var entries: [pid_t: AppEntry] = [:]
        for pid in listing.apps {
            if let running = workspace.runningApplications[pid] {
                entries[pid] = .running(running)
            } else if let synthetic = workspace.syntheticApps[pid] {
                entries[pid] = .synthetic(synthetic)
            }
        }
        sessionApps = entries
        sessionTitles = listing.titles
        lastUnexplained = snapshot.unexplained
        return (SessionRunner.Opening(items: listing.items, frontmost: listing.frontmost), snapshot)
    }

    /// Resolves the listed apps' names off the main thread while the panel is held
    /// back, so its first show doesn't ask Finder for each. Only plain values cross
    /// over; a name not ready by then is resolved on the spot (`AppNameCache.name(of:)`).
    private func warmNames() {
        let apps: [AppNameCache.App] = sessionApps.values.compactMap { entry in
            guard case let .running(app) = entry else { return nil }
            return Self.nameSource(app)
        }
        guard !apps.isEmpty else { return }
        let names = appNames
        Self.namesQueue.async { names.warm(apps) }
    }

    /// Forgets the session's apps, windows and titles, so titles leave memory when the
    /// session ends. Commits, Q and W have taken their own copies by then: `.activate`
    /// comes before `.end` in the same batch, and both presses capture what they need.
    private func clearSessionData() {
        actions = SessionActions()
        sessionGeneration = QuitRequest.newGeneration()
        WindowDetails.setCloseGeneration(sessionGeneration)
        transientWatch = TransientWatch()
        sessionApps = [:]
        sessionWindows = []
        sessionTitles = [:]
        sessionFrontmost = nil
        sessionTrusted = false
    }

    private func send(_ event: SwitcherState.Event, at time: TimeInterval? = nil) {
        runner.send(event, at: time)
    }

    /// An event's kind, for the log: never what it carries. A tick names what sent it.
    private static func kind(of event: SwitcherState.Event, source: SessionTick.Source?) -> String {
        if case .tick = event, let source { return "\(kind(of: event, source: nil)) (\(source.rawValue))" }
        return switch event {
        case .open: "open"
        case .tabDown, .tabUp: "tab"
        case .move, .arrowDown: "arrow"
        case let .tick(commandDown): commandDown ? "tick" : "⌘ released"
        case .hover: "hover"
        case .scroll: "scroll"
        case .click: "click"
        case .quitSelected: "quit"
        case .hideSelected: "hide"
        case .closeSelected: "close"
        case .appTerminated: "an app quit"
        case .appLaunched: "an app opened"
        case .windowClosed: "a window closed"
        case .refresh: "refresh"
        case .cancel: "cancel"
        }
    }

    /// Why a session switched apps, and how soon: a switch before the panel showed
    /// that wasn't a quick ⌘⇥ tap points at a misread ⌘.
    private func logCommit(after event: SwitcherState.Event) {
        let reason = switch event {
        case .tick: "⌘ released (\(tickSource?.rawValue ?? "tick"))"
        case .click: "click"
        // Only those commit; never the event itself, which carries pids and window IDs.
        default: "other"
        }
        let when = showTiming.map {
            "\((ContinuousClock.now - $0.opened).wholeMilliseconds) ms after ⌘⇥, before the panel showed"
        } ?? "panel shown"
        // Per session, so info: kept in memory for `log stream --level info`, never written to disk.
        Self.log.info("Switching apps: \(reason, privacy: .public), \(when, privacy: .public)")
    }

    func apply(_ effect: SwitcherState.Effect) {
        switch effect {
        case .begin, .end:
            // `SessionRunner` handles them (`sessionBegan`, `sessionEnded`).
            break
        case let .show(items, selection):
            let drawStart = ContinuousClock.now
            let drawInterval = Self.signposter.beginInterval("Panel.show")
            showPanel(items, selection: selection)
            Self.signposter.endInterval("Panel.show", drawInterval)
            endShowTiming(shown: true, drawTime: .now - drawStart)
        case let .reload(items, selection):
            showPanel(items, selection: selection)
        case let .select(index):
            panel?.select(index)
        case let .activate(item):
            guard let entry = sessionApps[item.pid] else { break }
            // Gone before any wait on a window below, as natively: it fades out alongside the switch.
            panel?.dismiss(fading: DismissFade.fades(.commit))
            let restore = restoreAction(for: entry, target: item.windowID)
            if let onActivate = dependencies.onActivate {
                onActivate(item, restore)
                break
            }
            guard case let .running(app) = entry else { break }
            var unminimizing: AppActivator.WindowTarget?
            if case let .unminimize(id) = restore { unminimizing = windowTarget(id, of: app) }
            activator.activate(app, restore: restore, window: windowTarget(item.windowID, of: app),
                               unminimizing: unminimizing, trusted: sessionTrusted)
        case let .quit(pid):
            quit(pid)
        case let .close(item):
            close(item)
        case let .hide(pid):
            allowance.hid(pid, frontmost: dependencies.frontmostPID(), at: .now)
            if let onHide = dependencies.onHide {
                onHide(pid)
                break
            }
            if case let .running(app) = sessionApps[pid] {
                activator.hide(app)
            }
        }
    }

    // MARK: - SessionHost

    func registerSessionKeys() {
        let style = currentLayoutStyle()
        sessionLayoutStyle = style
        let registering = Self.signposter.beginInterval("Session keys")
        hotKeys.registerSession(layoutStyle: style, store: dependencies.defaults)
        Self.signposter.endInterval("Session keys", registering)
    }

    func unregisterSessionKeys() {
        hotKeys.unregisterSession()
    }

    func scheduleTick(at deadline: TimeInterval, leeway: Duration) {
        // The delay first, then Dispatch's now: any skew between the two clocks makes the tick late,
        // never early. Not strict, with the same leeway as the repeating timer before.
        let delay = max(0, deadline - runner.now())
        let timer = self.timer ?? {
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.timerFired() }
            }
            timer.resume()
            self.timer = timer
            return timer
        }()
        timer.schedule(deadline: .now() + delay, repeating: .never, leeway: leeway.dispatchInterval)
    }

    func stopTick() {
        timer?.cancel()
        timer = nil
    }

    func tickApplied(at time: TimeInterval) {
        watchTransients(at: time)
    }

    func tickDeadline(after time: TimeInterval) -> TimeInterval? {
        transientWatch.nextPoll(at: time, shown: runner.state.phase == .shown)
    }

    var panelKeySince: TimeInterval? { modifierCommitDisabled ? nil : panelKeyAt }

    private func timerFired() {
        let kind = runner.armedKind ?? .poll
        tickCount.record(kind)
        tick(source: SessionTick.Source(kind))
    }

    /// The shown panel's modifier keys changed: a tick now, so a ⌘ release commits at once.
    private func modifiersChanged() {
        guard runner.isActive, runner.state.phase == .shown, !modifierCommitDisabled, !runner.isSending else { return }
        tick(source: .modifiers)
    }

    /// The panel became key: only the time is kept (never a tick, as this runs inside `makeKey()`, inside
    /// the show's send). It stopped being key mid-session: a tick, so the re-arm goes back to the 10 ms
    /// poll, unless a send is under way (`SessionRunner.keyLost`), whose re-arm sees it anyway.
    private func keyChanged(_ isKey: Bool) {
        guard !isKey else {
            panelKeyAt = runner.now()
            return
        }
        panelKeyAt = nil
        guard runner.isActive, !runner.isSending else { return }
        tickSource = .keyChange
        defer { tickSource = nil }
        runner.keyLost(commandDown: dependencies.commandIsDown())
    }

    func enableScrollTap() {
        scrollTap.enable()
    }

    func disableScrollTap() {
        scrollTap.disable()
    }

    /// The screen is locked or another user is at the console (`SessionLock`).
    var sessionIsBlocked: Bool {
        sessionLock.isBlockedReconciling(session: dependencies.sessionDictionary())
    }

    func endingForLock() {
        Self.log.notice("Ending the session: the screen is locked")
        cancelPendingActivation()
        warmTask?.cancel()
        warmTask = nil
        WindowDetails.reset()
    }

    func willApply(_ effects: [SwitcherState.Effect], after event: SwitcherState.Event) {
        if effects.contains(where: { if case .activate = $0 { true } else { false } }) {
            logCommit(after: event)
        } else if effects.contains(where: { if case .end = $0 { true } else { false } }) {
            // Per session, so info. The event's kind only, never its pids or window IDs.
            Self.log.info("Session ended without switching: \(Self.kind(of: event, source: self.tickSource), privacy: .public)")
        }
    }

    func sessionBegan() {
        scrollStepper.reset()
        tickCount = SessionTick.Count()
        modifierCommitDisabled = dependencies.defaults.bool(forKey: PrefKey.disableModifierCommit)
        allowance = ActivationAllowance()
        actions = SessionActions()
        sessionGeneration = QuitRequest.newGeneration()
        WindowDetails.setCloseGeneration(sessionGeneration)
        beepsLogged = []
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                         reason: "Switching apps")
        // A display added, removed or changed mid-session leaves the panel's geometry stale.
        sessionDisplays = dependencies.displays()
        screenObserver = dependencies.defaultCenter.addObserver(of: NSApplication.self, for: .didChangeScreenParameters) {
            [weak self] _ in
            guard let self, self.dependencies.displays() != self.sessionDisplays else { return }
            Self.log.info("Closing the switcher: the displays changed")
            self.send(.cancel)
        }
    }

    /// Scrolling over the shown panel moves the selection (`ScrollStepper`, `SwitcherState`).
    private func scrolled(_ input: ScrollStepper.Input) {
        guard runner.isActive else { return }
        let output = scrollStepper.handle(input)
        guard output.steps != 0 else { return }
        send(.scroll(steps: output.steps, firstWraps: output.firstWraps))
    }

    private func tick(source: SessionTick.Source) {
        tickSource = source
        defer { tickSource = nil }
        send(.tick(commandDown: dependencies.commandIsDown()))
    }

    /// While the panel shows, its untitled windows are checked every 100 ms for 1.5 s at most (`TransientWatch`):
    /// one window-list call per watched window, and nothing in a session whose windows all have titles. When one
    /// has gone (a full-screen transition's temporary window), the session is read again (`refreshSession`).
    private func watchTransients(at now: TimeInterval) {
        guard runner.isActive, transientWatch.shouldPoll(at: now, shown: runner.state.phase == .shown) else { return }
        let present = transientWatch.windows.filter(dependencies.windowExists)
        guard transientWatch.shouldRefresh(present: present, at: now) else { return }
        refreshSession()
    }

    /// Reads the session again while it's open and updates its items and labels in place, the selection kept on
    /// the same window, or its app's (`SwitcherState.Event.refresh`). The same reads as at ⌘⇥, with the same
    /// budgets; it runs only after a watched window went, at most `TransientWatch.maximumRefreshes` times.
    private func refreshSession() {
        let before = Set(runner.state.items.map(\.pid))
        let (opening, snapshot) = readSession(refreshing: true)
        if let check = keptCheck {
            keptCheck = nil
            WindowDetails.noteSession(windowNumbers: check.numbers, shown: check.shown, listed: check.listed,
                                      accepted: snapshot.acceptedAX)
        }
        send(.refresh(items: opening.items))
        let after = Set(opening.items.map(\.pid))
        // An app with no item now, though still running: its real window may not be back yet.
        let lost = before.subtracting(after).contains { pid in sessionApps[pid] == nil && runningApp(pid) }
        transientWatch.refreshed(items: runner.state.items, titles: sessionTitles, appsWithoutItems: lost,
                                 at: runner.now())
        let untitled = TransientWatch.untitled(runner.state.items, titles: sessionTitles).count
        Self.log.debug("""
            Session refreshed while open: \(opening.items.count, privacy: .public) items, \
            \(untitled, privacy: .public) untitled
            """)
    }

    private func runningApp(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid).map { !$0.isTerminated } ?? false
    }

    func sessionEnded() {
        // Per session, so info: counts only, for timing diagnostics.
        Self.log.info("\(self.tickCount.line, privacy: .public)")
        if restartGuardAfterSession {
            DispatchQueue.main.async { [weak self] in self?.restartGuard() }
        }
        if handBackAfterSession {
            handBackAfterSession = false
            DispatchQueue.main.async { [weak self] in self?.handBackRetryFired() }
        }
        if let screenObserver { dependencies.defaultCenter.removeObserver(screenObserver) }
        screenObserver = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        // A commit's panel is already fading; any other end (Esc) hides it, at once unless
        // `DismissFade.fadesOnCancel`.
        panel?.dismiss(fading: DismissFade.fades(.cancel))
        clearSessionData()
        endShowTiming(shown: false)
        // Memory pressure during the session: acted on now it's over, once the switch is under way.
        if pendingRelease != nil {
            DispatchQueue.main.async { [weak self] in self?.releasePendingMemory() }
        }
        // Read ahead for the next ⌘⇥, once the switch made now has settled.
        warmTask?.cancel()
        warmTask = nil
        guard dependencies.performReadAhead, !sessionIsBlocked else { return }
        warmTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            // No reads of every app behind the lock screen, nor while a new session is open.
            guard !Task.isCancelled, let self, !self.sessionIsBlocked,
                  ReadAheadPlan.runs(sessionActive: self.runner.isActive)
            else { return }
            self.warmWindowDetails()
            // Calendar was listed before today's live icon was ready: build it now, between sessions.
            CalendarIcon.prepareIfWanted()
        }
    }

    /// Starts an Accessibility read ahead, in the background, when sessions need
    /// one: an app's first answer can be too slow for the ⌘⇥ read itself.
    private func warmWindowDetails() {
        let policy = visibilityPolicy()
        let spacesAvailable = dependencies.spacesAvailable()
        // The spaces read too, off the main thread: the first one after launch or wake can be slow,
        // and a good one stands in for a late one (`WindowSpaces.lastGoodLifetime`). Skipped when the
        // session's own read was good a moment ago (`ReadAheadPlan`).
        if ReadAheadPlan.readsSpaces(wanted: policy.wantsSpaces, available: spacesAvailable,
                                     lastGoodAge: WindowSpaces.lastGoodAge) {
            Self.spacesQueue.async { _ = WindowSpaces.snapshot(budget: .seconds(1)) }
        }
        noteMode(policy)
        let need = policy.detailsRead(hasSpaces: spacesAvailable)
        // `warm` checks the permission itself, and forgets every read when it's gone.
        guard need != .none else { return }
        let apps = dependencies.readWorkspace().apps
        // What the last session found elsewhere without AXWindows: re-read at ⌘⇥, swept for if new.
        let unexplained = need == .titles ? lastUnexplained : [:]
        lastUnexplained = [:]
        let windows = dependencies.readWindowList(policy.needsOffscreenWindows).windows
        WindowDetails.warm(pids: SessionOpening.detailsPIDs(windows: windows, apps: apps, mru: mru, ownPID: ownPID),
                           launchDates: SessionOpening.launchDates(apps), titles: need == .titles, unexplained: unexplained)
    }

    /// Counts a ⌘⇥ whose tags were checked: `WindowTagsCheck.Tally.structuralLimit` structural
    /// failures (filtered included) in a row, or `WindowTagsCheck.Tally.limit` failures of any kind,
    /// turn the tags off for the run; one alone only kept this ⌘⇥ from using them, and is logged,
    /// naming the check.
    private func noteTagsCheck(_ failure: WindowTagsCheck.Failure?) {
        switch tagsTally.record(failure) {
        case .none: break
        case let .skippedThisTime(count, limit):
            let detail = failure?.description ?? ""
            Self.log.notice("""
                Window tags not used this ⌘⇥ (\(count, privacy: .public) of \(limit, privacy: .public) in a row): \
                \(detail, privacy: .public)
                """)
        case .turnOff:
            guard let failure else { return }
            let limit = failure.reason.isStructural ? WindowTagsCheck.Tally.structuralLimit : WindowTagsCheck.Tally.limit
            WindowSpaces.turnTagsOff(failure.reason == .filtered ? .filtered : .sanity,
                                     detail: "\(failure.description), \(limit) ⌘⇥s in a row")
        }
    }

    /// Leaving Windows mode forgets the titles read for it (and entering it, the reads without).
    private func noteMode(_ policy: VisibilityPolicy) {
        if let lastAllWindows, lastAllWindows != policy.allWindows { WindowDetails.reset() }
        lastAllWindows = policy.allWindows
    }

    private func endShowTiming(shown: Bool, drawTime: Duration = .zero) {
        var stages = showStages
        showStages = nil
        stages?.draw = drawTime
        guard let showTiming else { return }
        self.showTiming = nil
        Self.signposter.endInterval("Show", showTiming.interval)
        guard shown else { return }
        let total = ContinuousClock.now - showTiming.opened
        Self.log.info("""
            first show \(total.wholeMilliseconds, privacy: .public) ms after ⌘⇥ \
            (drawing \(drawTime.wholeMilliseconds, privacy: .public) ms), cold=\(self.isColdShow, privacy: .public)
            """)
        if let stages { Self.log.info("\(stages.line, privacy: .public)") }
        isColdShow = false
    }

    private func showPanel(_ items: [SwitcherItemID], selection: Int) {
        // The accessibility display settings decide the glass, so a panel made for
        // other settings is rebuilt. Read here rather than observed, so nothing runs while idle,
        // and deferred out of `readSession` so a quick ⌘⇥ tap never reads them.
        let options = dependencies.displayOptions?() ?? DisplayOptions.current(defaults: dependencies.defaults)
        Self.log.debug("Display options at show: \(options.description, privacy: .public)")
        if let panel, panel.displayOptions != options {
            panel.close()
            self.panel = nil
        }
        displayOptions = options
        let panel = panel ?? makePanel()
        var names: [pid_t: String] = [:]
        for pid in Set(items.map(\.pid)) { names[pid] = name(of: sessionApps[pid]) }
        let style = sessionLayoutStyle
        let windowStates = Dictionary(sessionWindows.map { ($0.window.number, $0.state) },
                                      uniquingKeysWith: { first, _ in first })
        // Per app the label is the app's name; per window, its title or the app's name and number.
        let labels = WindowItems.labels(for: items, appNames: names, titles: sessionTitles)
        panel.show(zip(items, labels).map { item, label in
            let entry = sessionApps[item.pid]
            let appName = names[item.pid] ?? ""
            let subtitle = item.windowID != nil && !appName.isEmpty && appName != label ? appName : nil
            let state = item.windowID.flatMap { windowStates[$0] }
            let icon: NSImage? = switch entry {
            case let .running(app): CalendarIcon.icon(for: app)
            case let .synthetic(app): app.icon
            case nil: nil
            }
            return SwitcherItem(id: item, icon: icon,
                                iconKey: entry.map { IconCache.Key(pid: $0.pid, launchDate: $0.launchDate) },
                                name: label, subtitle: subtitle, state: state)
        }, selection: selection, style: style)
    }

    /// The window an item or a restore points at.
    private func windowTarget(_ id: CGWindowID?, of app: NSRunningApplication) -> AppActivator.WindowTarget? {
        guard let id else { return nil }
        return sessionWindows.map(\.window)
            .first { $0.ownerPID == app.processIdentifier && $0.number == id }
            .map(AppActivator.WindowTarget.init)
    }

    private func makePanel() -> SwitcherPanel {
        Self.log.notice("Building the panel for \(self.displayOptions.description, privacy: .public)")
        let panel = dependencies.makePanel?(displayOptions)
            ?? SwitcherPanel(displayOptions: displayOptions, defaults: dependencies.defaults)
        panel.onHover = { [weak self] in self?.send(.hover($0)) }
        panel.onClick = { [weak self] in self?.send(.click($0)) }
        panel.onScroll = { [weak self] in self?.scrolled($0) }
        panel.onCancel = { [weak self] in self?.send(.cancel) }
        panel.onModifiersChanged = { [weak self] in self?.modifiersChanged() }
        panel.onKeyChanged = { [weak self] in self?.keyChanged($0) }
        // Memory pressure during the fade waits for it.
        panel.onFadeEnd = { [weak self] in self?.releasePendingMemory() }
        self.panel = panel
        return panel
    }

    /// Memory pressure, from the app's memory-pressure source: gives back what can be
    /// rebuilt. Read ahead and cached window details (the skips of hung apps stay),
    /// the last good spaces read, the Calendar icon's bitmaps, the app names and the
    /// panel's spare layers; when `critical`, the hidden panel itself, which the next
    /// ⌘⇥ rebuilds. Never during a session, nor while its panel fades out: the strongest
    /// level asked for is kept and acted on when the session ends, or the fade does.
    func releaseMemory(critical: Bool) {
        guard !runner.isActive, panel?.isFading != true else {
            pendingRelease = critical || pendingRelease == true
            return
        }
        pendingRelease = nil
        Self.log.notice("Releasing memory: critical=\(critical, privacy: .public)")
        WindowDetails.releaseMemory()
        WindowSpaces.forgetLastGood()
        CalendarIcon.purgeCache()
        appNames.reset()
        panel?.trimResources()
        guard critical, let panel else { return }
        panel.close()
        self.panel = nil
        isColdShow = true
    }

    private func releasePendingMemory() {
        guard let critical = pendingRelease else { return }
        releaseMemory(critical: critical)
    }

    /// Q: asks the selected app to quit via `NSRunningApplication.terminate()`, so it prompts
    /// to save as usual. The item stays listed until it exits (`appTerminated`). Q beeps instead if it's
    /// refused (an app that isn't switchable, or Finder, which macOS never quits) or the request fails
    /// (`SessionActions`).
    private func quit(_ pid: pid_t) {
        let entry = sessionApps[pid], info = entry?.info
        switch actions.quit(pid, hasQuit: info?.isTerminated ?? false,
                            isSwitchable: info.map { AppFilter.isSwitchable($0, ownPID: ownPID) } ?? false,
                            bundleID: entry?.bundleID) {
        case let .refuse(reason): return beep(reason)
        // Held or repeated, Q presses once; an app that has just quit needs nothing.
        case .alreadyPressing, .gone: return
        case .press: break
        }
        let generation = sessionGeneration
        // The app may come forward to ask about saving, and if it was in front macOS brings another
        // forward as it quits; neither may end the session.
        allowance.quit(pid, frontmost: dependencies.frontmostPID(), at: .now)
        QuitRequest.quit(pid: pid, generation: generation) { [weak self] outcome in
            MainActor.assumeIsolated {
                guard let self, generation == self.sessionGeneration else { return }
                if let reason = self.actions.quitFinished(pid, Self.outcome(outcome)) {
                    self.beep(reason)
                }
            }
        }
    }

    private static func outcome(_ outcome: QuitRequest.Outcome) -> SessionActions.Outcome {
        switch outcome {
        case .sent: .pressed
        case .failed: .failed
        case .stale: .stale
        }
    }

    private static func outcome(_ outcome: WindowDetails.CloseOutcome) -> SessionActions.Outcome {
        switch outcome {
        case .pressed: .pressed
        case .notFound: .notFound
        case .noButton: .noButton
        case .failed: .failed
        case .stale: .stale
        }
    }

    /// Beeps, and logs why once a session (the reasons are fixed text, so public).
    private func beep(_ reason: SessionActions.Refusal) {
        NSSound.beep()
        guard beepsLogged.insert(reason).inserted else { return }
        Self.log.info("\(reason.rawValue, privacy: .public)")
    }

    /// W: presses the window's close button, wherever the window is (on another desktop or a
    /// full-screen space too). It stays listed until the window server
    /// shows it gone (`.windowClosed`); one that asks to save stays. A beep when it can't:
    /// without Accessibility, when no element maps to the window by ID, or with no usable
    /// close button (`SessionActions`).
    private func close(_ item: SwitcherItemID) {
        let classified = item.windowID.flatMap { id in
            sessionWindows.first { $0.window.number == id && $0.window.ownerPID == item.pid }
        }
        switch actions.close(item, listed: classified != nil, trusted: sessionTrusted) {
        case let .refuse(reason): return beep(reason)
        // Held or repeated, W presses once.
        case .alreadyPressing, .gone: return
        case .press: break
        }
        guard let window = classified?.window else { return }
        let id = window.number
        let generation = sessionGeneration
        // The app may come forward to ask about saving; that mustn't end the session.
        allowance.closing(item.pid, at: .now)
        WindowDetails.close(window, generation: generation) { [weak self] outcome in
            MainActor.assumeIsolated {
                guard let self, generation == self.sessionGeneration else { return }
                let (refusal, watch) = self.actions.closeFinished(id, Self.outcome(outcome), stale: WindowDetails.isStale)
                if let refusal { self.beep(refusal) }
                if watch { self.watchClosing(id, generation: generation) }
            }
        }
    }

    /// Looks for the window's going while the session lasts (`SessionActions.watch`).
    private func watchClosing(_ id: CGWindowID, generation: Int) {
        let sameSession = generation == sessionGeneration && runner.isActive
        switch SessionActions.watch(windowExists: sameSession && dependencies.windowExists(id), sameSession: sameSession) {
        case .stop: return
        case .closed: send(.windowClosed(id))
        case .checkAgain:
            DispatchQueue.main.asyncAfter(deadline: .now() + SessionActions.closeCheckInterval.dispatchInterval) {
                [weak self] in
                MainActor.assumeIsolated { self?.watchClosing(id, generation: generation) }
            }
        }
    }

    private func appActivated(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard pid != ownPID else { return }
        mru.activated(pid)
        // Another app coming forward mid-session means focus moved without
        // Tabber, as when ⌘ is released outside a remote window and never seen.
        // The app already in front announced again doesn't count, and doesn't use up an allowance.
        guard runner.isActive, pid != sessionFrontmost else { return }
        if allowance.consume(pid, at: .now) { return }
        Self.log.info("Closing the switcher: \(app.localizedName ?? "another app", privacy: .private) became active")
        send(.cancel)
    }

    private func observeWorkspace() {
        let workspace = NSWorkspace.shared
        let center = dependencies.workspaceCenter
        observations = [
            center.addObserver(of: workspace, for: .didActivateApplication) { [weak self] message in
                self?.appActivated(message.application)
            },
            // Given to the session, which leaves its list as it is (`SwitcherState.Event.appLaunched`).
            center.addObserver(of: workspace, for: .didLaunchApplication) { [weak self] message in
                self?.send(.appLaunched(message.application.processIdentifier))
            },
            center.addObserver(of: workspace, for: .didTerminateApplication) { [weak self] message in
                let pid = message.application.processIdentifier
                WindowDetails.forget(pid: pid)
                self?.appNames.forget(pid)
                self?.mru.removed(pid)
                self?.panel?.forgetIcons(pid: pid)
                self?.send(.appTerminated(pid))
            },
            center.addObserver(of: workspace, for: .willSleep) { [weak self] _ in
                self?.cancelPendingActivation()
                self?.send(.cancel)
            },
            center.addObserver(of: workspace, for: .activeSpaceDidChange) { _ in WindowSpaces.forgetLastGood() },
            center.addObserver(of: workspace, for: .sessionDidResignActive) { [weak self] _ in
                self?.handleSessionLock(.sessionResigned)
            },
            center.addObserver(of: workspace, for: .sessionDidBecomeActive) { [weak self] _ in
                self?.handleSessionLock(.sessionBecameActive)
            },
            center.addObserver(of: workspace, for: .screensDidSleep) { [weak self] _ in await self?.send(.cancel) },
        ]
        // Screen locking and unlocking have no typed messages; deliver immediately even if suspended.
        let targetLockCenter = dependencies.lockCenter ?? DistributedNotificationCenter.default()
        let bridge = LockNotificationBridge(
            center: targetLockCenter,
            onLock: { [weak self] in self?.handleSessionLock(.screenLocked) },
            onUnlock: { [weak self] in self?.handleSessionLock(.screenUnlocked) }
        )
        if let distributed = targetLockCenter as? DistributedNotificationCenter {
            distributed.addObserver(bridge, selector: #selector(LockNotificationBridge.screenLocked(_:)),
                                    name: .screenIsLocked, object: nil, suspensionBehavior: .deliverImmediately)
            distributed.addObserver(bridge, selector: #selector(LockNotificationBridge.screenUnlocked(_:)),
                                    name: .screenIsUnlocked, object: nil, suspensionBehavior: .deliverImmediately)
        } else {
            targetLockCenter.addObserver(bridge, selector: #selector(LockNotificationBridge.screenLocked(_:)),
                                         name: .screenIsLocked, object: nil)
            targetLockCenter.addObserver(bridge, selector: #selector(LockNotificationBridge.screenUnlocked(_:)),
                                         name: .screenIsUnlocked, object: nil)
        }
        lockBridge = bridge
        // Finder's display names are in the user's language.
        localeObserver = dependencies.defaultCenter.addObserver(of: Locale.self, for: .currentLocaleDidChange) {
            [weak self] _ in self?.appNames.reset()
        }
    }

    /// Updates tracked lock/session state; on lock or console resign, cancels any pending activation
    /// or read-ahead, purges cached window titles/AX references, and ends any open switcher session.
    private func handleSessionLock(_ event: SessionLock.Event) {
        sessionLock.note(event)
        switch event {
        case .screenLocked, .sessionResigned:
            cancelPendingActivation()
            warmTask?.cancel()
            warmTask = nil
            WindowDetails.reset()
            send(.cancel)
        case .screenUnlocked, .sessionBecameActive:
            break
        }
    }

    /// Starts from the on-screen window order, front to back, then the apps with no window on
    /// screen (`SwitcherSnapshot.mruOrder`).
    private func seedMRU() {
        let workspace = dependencies.readWorkspace()
        let windows = dependencies.readWindowList(false).windows
        mru = SwitcherSnapshot.take(windows: windows,
                                    apps: workspace.apps, frontmost: workspace.frontmost,
                                    mru: MRUList(), screens: [], policy: VisibilityPolicy(), spaces: nil,
                                    ownPID: ownPID, now: .now, byLaunch: false).mru
        if let frontmost = workspace.frontmost, frontmost.pid != ownPID {
            mru.activated(frontmost.pid)
        }
    }

    /// The app's name as shown, from the cache or resolved now.
    private func name(of entry: AppEntry?) -> String {
        switch entry {
        case let .running(app): appNames.name(of: Self.nameSource(app))
        case let .synthetic(app): app.name
        case nil: ""
        }
    }

    private static func nameSource(_ app: NSRunningApplication) -> AppNameCache.App {
        AppNameCache.App(pid: app.processIdentifier, bundleURL: app.bundleURL, localizedName: app.localizedName)
    }

    /// As the Dock names it: Finder's name for the bundle (its file name, in the
    /// user's language, without ".app"), else the app's own name, else the file name.
    /// Runs on the main thread for a miss, else ahead on a background queue.
    nonisolated private static func resolveName(_ app: AppNameCache.App) -> String {
        AppName.resolve(displayName: app.bundleURL.map { FileManager.default.displayName(atPath: $0.path) },
                        localizedName: app.localizedName,
                        fileName: app.bundleURL?.lastPathComponent)
    }

    /// The "Show" settings and the mode, read at each ⌘⇥.
    private func visibilityPolicy() -> VisibilityPolicy {
        let defaults = dependencies.defaults
        return VisibilityPolicy(showMinimized: defaults.bool(forKey: PrefKey.showMinimized),
                                showHidden: defaults.bool(forKey: PrefKey.showHidden),
                                allDesktops: defaults.bool(forKey: PrefKey.allDesktops),
                                allWindows: defaults.bool(forKey: PrefKey.allWindows),
                                fullScreen: defaults.bool(forKey: PrefKey.showFullScreen),
                                hideAppsWithoutWindows: defaults.bool(forKey: PrefKey.hideAppsWithoutWindows))
    }

    private func currentLayoutStyle() -> WindowsLayoutStyle {
        let defaults = dependencies.defaults
        guard defaults.bool(forKey: PrefKey.allWindows) else { return .icons }
        return WindowsLayoutStyle(preference: defaults.string(forKey: PrefKey.windowsLayout))
    }

    /// Which mode a session runs in, for the behavior tests (which stream info level) and for support.
    private func logWindowOptions(_ policy: VisibilityPolicy, spaces: SpaceSnapshot?, trusted: Bool) {
        let restore = RestoreMode(preference: dependencies.defaults.string(forKey: PrefKey.restoreOnSwitch)).rawValue
        Self.log.info("""
            Window options: showMinimised=\(policy.showMinimized, privacy: .public) \
            showHidden=\(policy.showHidden, privacy: .public) allDesktops=\(policy.allDesktops, privacy: .public) \
            fullScreen=\(policy.fullScreen, privacy: .public) \
            allWindows=\(policy.allWindows, privacy: .public) restore=\(restore, privacy: .public) \
            hideAppsWithoutWindows=\(policy.hideAppsWithoutWindows, privacy: .public) \
            spaces=\(spaces == nil ? "fallback" : "private", privacy: .public) \
            titles=\(trusted ? "accessibility" : "numbered", privacy: .public)
            """)
    }

    /// Why Windows mode's windows have titles or not, for support: counts only, never a title or an app.
    /// From the same windows and read the snapshot matched; nothing is read again.
    private func logTitles(_ report: TitleMatchReport) {
        Self.log.info("""
            Titles: \(report.titled, privacy: .public) of \(report.windows, privacy: .public) windows titled \
            (by ID \(report.matched, privacy: .public) of \(report.ofReadApps, privacy: .public) from read apps; \
            AX windows \(report.accessibilityWindows, privacy: .public) from \(report.apps, privacy: .public) apps; \
            remote \(report.remoteWindows, privacy: .public), mapped \(report.remoteMatched, privacy: .public), \
            re-read \(report.remoteRereads, privacy: .public))
            """)
    }

    /// What switching to the app should restore: the hidden app (always), or a lone
    /// minimized window per the "Restore windows" setting (always, or only with ⌥ held).
    private func restoreAction(for entry: AppEntry, target: CGWindowID? = nil) -> RestoreAction {
        let pid = entry.pid
        let mode = RestoreMode(preference: dependencies.defaults.string(forKey: PrefKey.restoreOnSwitch))
        let optionDown = dependencies.optionIsDown()
        return RestorePlan.action(windows: sessionWindows.filter { $0.window.ownerPID == pid },
                                  isHidden: entry.isHidden,
                                  mode: mode, optionDown: optionDown,
                                  // Without Accessibility, reopening the app is the route.
                                  canUnminimize: sessionTrusted, target: target)
    }
}

/// Receives distributed lock/unlock notifications on any thread with `.deliverImmediately`
/// and hops onto `MainActor` synchronously if already on main or via `Task` otherwise.
nonisolated final class LockNotificationBridge: NSObject, Sendable {
    private let center: NotificationCenter
    private let onLock: @MainActor @Sendable () -> Void
    private let onUnlock: @MainActor @Sendable () -> Void

    init(center: NotificationCenter = DistributedNotificationCenter.default(),
         onLock: @escaping @MainActor @Sendable () -> Void,
         onUnlock: @escaping @MainActor @Sendable () -> Void) {
        self.center = center
        self.onLock = onLock
        self.onUnlock = onUnlock
    }

    deinit {
        center.removeObserver(self)
    }

    @objc func screenLocked(_ note: Notification) {
        Self.dispatch(onLock)
    }

    @objc func screenUnlocked(_ note: Notification) {
        Self.dispatch(onUnlock)
    }

    private static func dispatch(_ action: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(action)
        } else {
            Task { @MainActor in action() }
        }
    }
}

/// Notification names with no constant in the SDK.
private extension Notification.Name {
    /// Posted (distributed) when the screen locks; there's no typed message or public constant for it.
    static let screenIsLocked = Notification.Name("com.apple.screenIsLocked")
    /// Posted (distributed) when the screen unlocks; there's no typed message or public constant for it.
    static let screenIsUnlocked = Notification.Name("com.apple.screenIsUnlocked")
}
