import Darwin
import Dispatch
import Foundation
import Synchronization
import os

/// Runs TabberGuard (`Contents/Helpers/TabberGuard`), which gives ⌘⇥ back to
/// macOS if Tabber dies without quitting: a crash or a force quit, where
/// Tabber's own restore can't run. The pipe is `ShortcutGuardProtocol`.
///
/// Started before Tabber turns the system ⌘⇥ off, which it does only once the
/// helper is ready; told about a normal quit with `cleanExit()`, and stopped with
/// `stop(restored:)` when Tabber doesn't take ⌘⇥ after all.
/// If the helper dies while Tabber runs, `onLost` is called (it may have turned ⌘⇥
/// back on already); the owner restarts it when no session is open.
///
/// The state machine is `GuardSupervisor` (Model, unit-tested); this type gives it the real
/// process launch, its queue and the main thread, and logs what it reports.
final class ShortcutGuard {
    private nonisolated static let log = Logger(category: "ShortcutGuard")
    /// The lock wait, the launch and the ready read, one start at a time.
    private nonisolated static let queue = DispatchQueue(label: "com.picardas.Tabber.ShortcutGuard",
                                                         qos: .userInitiated, autoreleaseFrequency: .workItem)

    private let supervisor = GuardSupervisor(
        launcher: TabberGuardLauncher(url: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TabberGuard")),
        launchQueue: { ShortcutGuard.queue.async(execute: $0) },
        toMain: { DispatchQueue.main.async(execute: $0) })

    init() {
        supervisor.onEvent = { event in
            switch event {
            case .restartsUsedUp:
                Self.log.error("TabberGuard ended unexpectedly \(GuardSupervisor.lossLimit, privacy: .public) times; ⌘⇥ stays with macOS until Try Again")
            case .leavingRestoreToHelper:
                Self.log.error("⌘⇥ may still be off; leaving the restore to TabberGuard")
            case let .endedUnexpectedly(status):
                Self.log.error("TabberGuard ended unexpectedly (status \(status, privacy: .public))")
            }
        }
    }

    /// Called on the main thread when the running helper ends unexpectedly.
    var onLost: (() -> Void)? {
        get { supervisor.onLost }
        set { supervisor.onLost = newValue }
    }

    /// A helper is running and said it's ready.
    var isReady: Bool { supervisor.isReady }

    /// TabberGuard ended unexpectedly `GuardSupervisor.lossLimit` times this run: nothing is
    /// started again until `resetLosses()`.
    var lossesUsedUp: Bool { supervisor.lossesUsedUp }

    /// The user chose to try again (Try Again, Resume): the losses start over.
    func resetLosses() {
        supervisor.resetLosses()
    }

    /// Starts the helper if it isn't running, and calls `completion` on the main
    /// thread, once, with whether it's running and ready; never if a later `start`
    /// or a `stop` comes first.
    func start(completion: @escaping @MainActor (Bool) -> Void) {
        supervisor.start(completion: completion)
    }

    /// Restarts after `onLost`, unless the losses are used up (`GuardSupervisor.lossLimit`);
    /// then `completion` gets false, later on the main thread.
    func restartAfterLoss(completion: @escaping @MainActor (Bool) -> Void) {
        supervisor.restartAfterLoss(completion: completion)
    }

    /// Tells TabberGuard whether symbolic hot key 27 is currently suspended by Tabber.
    func setWindowCycleArmed(_ armed: Bool) {
        supervisor.setWindowCycleArmed(armed)
    }

    /// A normal quit: Tabber restores ⌘⇥ itself (again, if an earlier try failed),
    /// and the helper just exits, or restores if Tabber couldn't.
    func cleanExit() {
        stop(restored: NativeSwitcher.restore())
    }

    /// Ends the helper. With `restored` (Tabber gave ⌘⇥ back, or never took it) it's
    /// told to exit without restoring; otherwise the pipe just closes, and the EOF
    /// makes it restore, as if Tabber had died.
    func stop(restored: Bool) {
        supervisor.stop(restored: restored)
    }

    /// `stop(restored:)` after Tabber gave ⌘⇥ back or never took it: tries the
    /// restore again, which does nothing once the marker is gone.
    func stop() {
        stop(restored: NativeSwitcher.restore())
    }
}

/// Launches the real TabberGuard for `GuardSupervisor`, on its launch queue.
private nonisolated struct TabberGuardLauncher: GuardLauncher {
    private static let log = Logger(category: "ShortcutGuard")
    /// How long a new Tabber waits for an old helper (still restoring) to finish.
    static let lockWait: Duration = .seconds(3)
    /// Reaps spawned TabberGuard children.
    private static let exitQueue = DispatchQueue(label: "com.picardas.Tabber.ShortcutGuard.exit",
                                                 qos: .utility, autoreleaseFrequency: .workItem)
    /// Active exit watchers, retained until cancelled after reaping so children are always reaped.
    private static let activeWatchers = Mutex<[UUID: any DispatchSourceProcess]>([:])

    let url: URL

    func waitForEarlierHelper() {
        let url = ShortcutGuardProtocol.lockURL
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        } catch {
            // The wait below then finds no lock file, and doesn't wait.
            let error = error as NSError
            Self.log.error("Creating the lock's folder failed: \(error.domain, privacy: .public) \(error.code, privacy: .public)")
        }
        if GuardLock(path: url.path).waitForRelease(timeout: Self.lockWait) == .timedOut {
            Self.log.error("An earlier TabberGuard is still running; going ahead")
        }
    }

    func spawn(onEnd: @escaping @Sendable (Int32) -> Void) -> (any GuardHelper)? {
        let child: HelperRun.PipedChild
        switch HelperRun.spawnPiped(path: url.path, arguments: []) {
        case let .started(started):
            child = started
        case let .failed(code):
            Self.log.error("TabberGuard didn't start: errno \(code, privacy: .public)")
            return nil
        }

        let process = HelperRun.ChildProcess(pid: child.pid)
        let helper = ProcessGuardHelper(process: process, writeFD: child.writeFD, readFD: child.readFD)
        Self.watchExit(process: process, helper: helper, onEnd: onEnd)
        return helper
    }

    /// Watches `process` on `exitQueue`, reaping it when it exits and reporting its status.
    /// (Dispatch reports an exit at once for a child that has already ended.)
    private static func watchExit(process: HelperRun.ChildProcess, helper: ProcessGuardHelper,
                                  onEnd: @escaping @Sendable (Int32) -> Void) {
        let source = DispatchSource.makeProcessSource(identifier: process.pid, eventMask: .exit, queue: exitQueue)
        let token = UUID()
        activeWatchers.withLock { $0[token] = source }
        source.setCancelHandler {
            _ = activeWatchers.withLock { $0.removeValue(forKey: token) }
        }
        source.setEventHandler { [weak source, weak helper] in
            let clock = ContinuousClock()
            let deadline = clock.now + HelperRun.reapWait
            var status = process.reapNow()
            while status == nil, clock.now < deadline {
                _ = poll(nil, 0, 5)
                status = process.reapNow()
            }
            source?.cancel()
            helper?.markExited()
            let exitCode: Int32 = switch status ?? .gone {
            case let .exited(code): code
            case let .signaled(signal): signal
            case .gone: -1
            }
            onEnd(exitCode)
        }
        source.activate()
    }
}

/// A running TabberGuard process and Tabber's ends of its pipes.
private nonisolated final class ProcessGuardHelper: GuardHelper, Sendable {
    private static let log = Logger(category: "ShortcutGuard")

    private struct State {
        var writeFD: Int32?
        var readFD: Int32?
        var running = true
    }

    private let process: HelperRun.ChildProcess
    private let state: Mutex<State>

    init(process: HelperRun.ChildProcess, writeFD: Int32, readFD: Int32) {
        self.process = process
        self.state = Mutex(State(writeFD: writeFD, readFD: readFD))
    }

    deinit {
        let (writeFD, readFD) = state.withLock { state -> (Int32?, Int32?) in
            let fds = (state.writeFD, state.readFD)
            state.writeFD = nil
            state.readFD = nil
            return fds
        }
        if let writeFD { Self.closeFD(writeFD, "Tabber's end of the pipe") }
        if let readFD { Self.closeFD(readFD, "the helper's stdout") }
    }

    var isRunning: Bool {
        state.withLock { $0.running }
    }

    func markExited() {
        state.withLock { $0.running = false }
    }

    func waitUntilReady(timeout: Duration) -> Bool {
        let readFD = state.withLock { state -> Int32? in
            let fd = state.readFD
            state.readFD = nil
            return fd
        }
        guard let readFD else { return false }
        let isReady = ShortcutGuardProtocol.readReady(fd: readFD, timeout: timeout)
        Self.closeFD(readFD, "the helper's stdout")
        if isReady {
            Self.log.notice("TabberGuard ready (pid \(self.process.pid, privacy: .public))")
        } else {
            Self.log.error("TabberGuard didn't report ready; Tabber won't take ⌘⇥ without it")
        }
        return isReady
    }

    func send(_ byte: UInt8) {
        state.withLock { state in
            guard let writeFD = state.writeFD else { return }
            var value = byte
            while Darwin.write(writeFD, &value, 1) == -1 && errno == EINTR {}
        }
    }

    func end(sendingQuit: Bool) {
        let writeFD = state.withLock { state -> Int32? in
            let fd = state.writeFD
            state.writeFD = nil
            return fd
        }
        guard let writeFD else { return }
        if sendingQuit {
            var byte = ShortcutGuardProtocol.cleanQuit
            while Darwin.write(writeFD, &byte, 1) == -1 && errno == EINTR {}
        }
        Self.closeFD(writeFD, "Tabber's end of the pipe")
    }

    func kill() {
        if process.kill(SIGKILL) {
            Self.log.notice("Ended a TabberGuard that never said ready (pid \(self.process.pid, privacy: .public))")
        }
    }

    /// Closes one end of a pipe, logging a failure rather than dropping it.
    private static func closeFD(_ fd: Int32, _ name: String) {
        if Darwin.close(fd) == -1 {
            log.error("Closing \(name, privacy: .public) failed: errno \(errno, privacy: .public)")
        }
    }
}
