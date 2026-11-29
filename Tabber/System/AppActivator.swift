import AppKit
import Darwin
import Dispatch
import Foundation
import os

/// Brings apps forward and hides them (Q goes through `QuitRequest`). Never acts on Tabber itself.
final class AppActivator {
    nonisolated private static let log = Logger(category: "AppActivator")
    /// Tabber's own pid: never activated or hidden.
    private let ownPID = getpid()
    /// The pending check that retries activation if it wasn't granted.
    private var fallback: Task<Void, Never>?
    /// The pending timeout for in-flight window work (`WindowActionPlan.wait`).
    private var windowWorkTimeout: Task<Void, Never>?
    /// The generation currently waiting on window work to finish on the main actor.
    private var pendingWindowGeneration: Int?
    /// Bumped by every activation, so window work or fallback for an earlier one that finishes
    /// late doesn't act, or reopen its app, over a later switch.
    nonisolated private let generations = ActivationGenerations()

    /// Where a window switch points: the window, found again by its ID (`WindowDetails`).
    struct WindowTarget {
        var window: WindowInfo
    }

    /// Cancels any pending window-work timeout or activation fallback and advances the generation
    /// so late in-flight work won't act.
    func cancelPending() {
        clearPendingTasks()
        _ = generations.next()
    }

    private func clearPendingTasks() {
        fallback?.cancel()
        fallback = nil
        windowWorkTimeout?.cancel()
        windowWorkTimeout = nil
        pendingWindowGeneration = nil
    }

    /// Brings the app forward, restoring what `restore` says: unhiding it,
    /// un-minimizing one window (through Accessibility), or reopening it so the
    /// app brings back a minimized window (as a Dock click does). With `window`
    /// (the all-windows mode), that window is raised first and only it comes
    /// forward; without Accessibility the app is activated as usual. `trusted` is the permission
    /// as the session's ⌘⇥ read it (`WindowDetails.isTrusted`, once per ⌘⇥).
    func activate(_ app: NSRunningApplication, restore: RestoreAction = .unhide, window: WindowTarget? = nil,
                  unminimizing: WindowTarget? = nil, trusted: Bool) {
        guard isActionable(app) else { return }
        clearPendingTasks()
        let current = generations.next()
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let decision = ActivationFallback(target: app.processIdentifier, frontmostAtCommit: frontmost,
                                          ownPID: ownPID)
        if case .unhide = restore, app.isHidden { app.unhide() }
        let raising: WindowTarget?, unminimize: WindowTarget?
        switch WindowActionPlan.start(restore: restore, trusted: trusted, raiseTarget: window != nil,
                                      unminimizeTarget: unminimizing != nil) {
        case .reopen:
            open(app)
            return
        case .bringForward:
            bringForward(app, options: [.activateAllWindows], decision: decision, trusted: trusted,
                         generation: current)
            return
        case let .windowWork(raise, restoring):
            raising = raise ? window : nil
            unminimize = restoring ? unminimizing : nil
        }
        // Accessibility calls can wait on the app, so they run off the main thread.
        // Activation waits for them briefly via `windowWorkTimeout` without stalling
        // the main thread on commit, then goes ahead so macOS honors the switch promptly.
        let pid = app.processIdentifier
        guard !app.isTerminated else { return }
        let started = ContinuousClock.now
        let progress = WindowActionProgress()
        let generations = generations
        let needsRaise = raising != nil
        pendingWindowGeneration = current
        windowWorkTimeout = Task { [weak self] in
            try? await Task.sleep(for: WindowActionPlan.wait)
            guard let self, !Task.isCancelled else { return }
            let restored = progress.stopWaiting()
            self.finishWindowWork(restored: restored, raising: needsRaise, app: app, decision: decision,
                                  trusted: trusted, generation: current)
        }
        // A global queue rather than a serial one of its own: a hung app's window work (up to
        // `WindowDetails.relaxedDeadline`) mustn't hold up the next activation's.
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            // Re-check each window's owner PID before acting in case the app exited or recycled.
            let isCurrent = { generations.isCurrent(current) }
            // A global queue's thread drains its pool only now and then: Accessibility's values go with the
            // work.
            let outcome = autoreleasepool {
                var restored = isCurrent()
                if restored, let unminimize, unminimize.window.ownerPID == pid {
                    restored = WindowDetails.unminimize(unminimize.window, trusted: trusted)
                }
                var raised = false
                if restored, isCurrent(), let raising, raising.window.ownerPID == pid {
                    raised = WindowDetails.raise(raising.window, trusted: trusted)
                }
                return (restored: restored, raised: raised)
            }
            let late = progress.finish(restored: outcome.restored)
            // Per switch, so debug.
            Self.log.debug("""
                Window action: unminimize=\(unminimize != nil, privacy: .public) \
                restored=\(outcome.restored, privacy: .public) \
                raise=\(raising != nil, privacy: .public) raised=\(outcome.raised, privacy: .public) \
                in \((ContinuousClock.now - started).wholeMilliseconds, privacy: .public) ms \
                late=\(late, privacy: .public)
                """)
            if !late {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.finishWindowWork(restored: outcome.restored, raising: needsRaise, app: app,
                                               decision: decision, trusted: trusted, generation: current)
                    }
                }
            } else if WindowActionPlan.reopensLate(late: late, restored: outcome.restored, isCurrent: isCurrent()) {
                // Activated already, but the window couldn't be brought back: the app's reopen handling may.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, generations.isCurrent(current), !app.isTerminated else { return }
                        self.open(app)
                    }
                }
            }
        }
    }

    private func finishWindowWork(restored: Bool?, raising: Bool, app: NSRunningApplication,
                                  decision: ActivationFallback, trusted: Bool, generation: Int) {
        guard generations.isCurrent(generation), pendingWindowGeneration == generation else { return }
        pendingWindowGeneration = nil
        windowWorkTimeout?.cancel()
        windowWorkTimeout = nil
        guard !app.isTerminated else { return }
        switch WindowActionPlan.finish(restored: restored, raising: raising) {
        case .reopen:
            Self.log.notice("Couldn't un-minimize the window; reopening the app instead")
            open(app)
        case let .bringForward(allWindows):
            // Only the raised window comes forward, not all the app's.
            bringForward(app, options: allWindows ? [.activateAllWindows] : [], decision: decision,
                         trusted: trusted, generation: generation)
        }
    }

    private func bringForward(_ app: NSRunningApplication, options: NSApplication.ActivationOptions,
                              decision: ActivationFallback, trusted: Bool, generation: Int) {
        // Only matters while Tabber is the active app (just after it was opened again).
        if NSApp.isActive { NSApp.yieldActivation(to: app) }
        let requestSent = app.activate(options: options)

        // Cooperative activation may turn a background app's request down;
        // opening the app through Launch Services, as the Dock does, is honored.
        if decision.shouldFallBackNow(requestSent: requestSent, targetAlive: !app.isTerminated,
                                      hasOtherInstance: hasOtherInstance(app)) {
            Self.log.notice("Activation request not sent; opening the app instead")
            open(app)
            return
        }
        guard requestSent else { return }
        fallback = Task { [weak self] in
            try? await Task.sleep(for: ActivationFallback.delay)
            let frontmostNow = NSWorkspace.shared.frontmostApplication?.processIdentifier
            guard let self, !Task.isCancelled, self.generations.isCurrent(generation),
                  decision.laterAction(frontmostNow: frontmostNow, targetAlive: !app.isTerminated) == .retryActivate
            else { return }
            Self.log.notice("Activation not granted; retrying activation")
            if NSApp.isActive { NSApp.yieldActivation(to: app) }
            _ = app.activate(options: options)
            let pid = app.processIdentifier
            let generations = self.generations
            DispatchQueue.global(qos: .userInteractive).async {
                guard generations.isCurrent(generation), !app.isTerminated else { return }
                _ = WindowDetails.makeFrontmost(pid: pid, trusted: trusted)
            }
        }
    }

    /// H: hides the app, as its own ⌘H would.
    func hide(_ app: NSRunningApplication) {
        guard isActionable(app) else { return }
        app.hide()
    }

    /// Opens the running app through Launch Services, as a Dock click does.
    private func open(_ app: NSRunningApplication) {
        guard let url = app.bundleURL else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            if let error {
                let error = error as NSError
                Self.log.error("Opening the app failed: \(error.domain, privacy: .public) \(error.code, privacy: .public)")
            }
        }
    }

    private func hasOtherInstance(_ app: NSRunningApplication) -> Bool {
        guard let bundleID = app.bundleIdentifier else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains { $0.processIdentifier != app.processIdentifier }
    }

    private func isActionable(_ app: NSRunningApplication) -> Bool {
        AppFilter.isSwitchable(AppInfo(app), ownPID: ownPID)
    }
}
