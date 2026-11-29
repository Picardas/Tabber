import AppKit
import Dispatch
import Foundation
import os
import Synchronization

/// Q in the switcher: asks the selected app to quit via `NSRunningApplication.terminate()`,
/// so an app with unsaved work asks first.
///
/// Off the main thread on a serial queue: a stopped or hung app can't hold Tabber up.
/// Sent only while `generation` is still the one it was asked under and the app is still
/// running with that pid.
nonisolated enum QuitRequest {
    /// How a quit request went.
    enum Outcome: Sendable, Equatable {
        /// The quit request was sent (the app may still ask about saving).
        case sent
        /// `terminate()` returned false, or `pid` is Tabber itself.
        case failed
        /// The app quit, or a newer session took over, before the request.
        case stale
    }

    private static let log = Logger(category: "QuitRequest")
    /// Q's quit requests, one at a time.
    private static let queue = DispatchQueue(label: "com.picardas.Tabber.QuitRequest", qos: .userInitiated,
                                             autoreleaseFrequency: .workItem)
    /// Bumped when a session begins: a request still queued from an earlier one is dropped.
    private static let current = Atomic<Int>(0)

    /// A new session: anything asked for before is no longer wanted.
    static func newGeneration() -> Int {
        current.add(1, ordering: .relaxed).newValue
    }

    /// Asks `pid` to quit in the background; `completion` runs on the main thread.
    static func quit(pid: pid_t, generation: Int, completion: @escaping @Sendable (Outcome) -> Void) {
        queue.async {
            let outcome = quitNow(pid: pid, generation: generation)
            log.info("Quit: \(String(describing: outcome), privacy: .public)")
            DispatchQueue.main.async { completion(outcome) }
        }
    }

    /// The quit request itself, on `queue`.
    private static func quitNow(pid: pid_t, generation: Int) -> Outcome {
        guard pid != getpid() else { return .failed }
        guard current.load(ordering: .relaxed) == generation,
              let running = NSRunningApplication(processIdentifier: pid), !running.isTerminated
        else { return .stale }
        return running.terminate() ? .sent : .failed
    }
}
