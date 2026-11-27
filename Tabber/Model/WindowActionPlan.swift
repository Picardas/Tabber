import Foundation
import Synchronization

/// What `AppActivator` does when switching to an app, decided here so every path is tested:
/// whether a window is raised or un-minimized first (through Accessibility, off the main thread),
/// how long activation waits for that, and when the app is reopened instead.
nonisolated enum WindowActionPlan {
    /// How long activation waits for an un-minimize or raise before going ahead.
    static let wait: Duration = .milliseconds(150)

    /// What to do first.
    enum Start: Equatable, Sendable {
        /// Open the app through Launch Services, as a Dock click does: its reopen handling brings
        /// a minimized window back.
        case reopen
        /// Activate it at once: all its windows, as natively.
        case bringForward
        /// Raise or un-minimize a window first, then activate.
        case windowWork(raise: Bool, unminimize: Bool)
    }

    /// The first step for `restore` (unhiding, a side effect of `.unhide`, is the caller's), with
    /// the permission as this ⌘⇥ read it, whether a window to raise was named (Windows mode), and
    /// whether the window to un-minimize was found.
    static func start(restore: RestoreAction, trusted: Bool, raiseTarget: Bool, unminimizeTarget: Bool) -> Start {
        if restore == .reopen { return .reopen }
        let raise = trusted && raiseTarget
        if case .unminimize = restore {
            // The window has to be found to be un-minimized; otherwise the app's reopen handling does it.
            guard trusted, unminimizeTarget else { return .reopen }
            return .windowWork(raise: raise, unminimize: true)
        }
        return raise ? .windowWork(raise: true, unminimize: false) : .bringForward
    }

    /// After waiting for the window work.
    enum Finish: Equatable, Sendable {
        /// The un-minimize failed: reopen the app instead.
        case reopen
        /// Activate: only the raised window when one was, else all the app's windows.
        case bringForward(allWindows: Bool)
    }

    /// `restored` is the work's result, or nil if it wasn't done within `wait` (activation goes
    /// ahead; `reopensLate` then decides). `raising`: a window raise was asked for, done or not.
    static func finish(restored: Bool?, raising: Bool) -> Finish {
        if restored == false { return .reopen }
        return .bringForward(allWindows: !raising)
    }

    /// Window work finished after activation went ahead without it: whether to reopen the app,
    /// which may bring the window back. Only if the window wasn't restored and no later activation
    /// has come since.
    static func reopensLate(late: Bool, restored: Bool, isCurrent: Bool) -> Bool {
        late && !restored && isCurrent
    }
}

/// Where one switch's window work stands, shared by the worker and the waiting main thread.
nonisolated final class WindowActionProgress: Sendable {
    private struct State {
        /// Whether the window was brought back; nil until the work is done.
        var result: Bool?
        /// The main thread stopped waiting before the result came.
        var gaveUp = false
    }
    private let state = Mutex(State())

    init() {}

    /// The worker: records the result. Returns whether it came too late, the main thread having
    /// gone ahead without it.
    func finish(restored: Bool) -> Bool {
        state.withLock { state in
            state.result = restored
            return state.gaveUp
        }
    }

    /// The main thread, done waiting: the result if it came, else nil, and the worker finds it late.
    func stopWaiting() -> Bool? {
        state.withLock { state in
            state.gaveUp = state.result == nil
            return state.result
        }
    }
}

/// Bumped by every activation, so window work for an earlier one that finishes late doesn't act,
/// or reopen its app, over a later switch.
nonisolated final class ActivationGenerations: Sendable {
    private let value = Mutex(0)

    init() {}

    /// A new activation's number.
    func next() -> Int {
        value.withLock { value in
            value += 1
            return value
        }
    }

    /// Whether `generation` is still the latest activation.
    func isCurrent(_ generation: Int) -> Bool {
        value.withLock { $0 == generation }
    }
}
