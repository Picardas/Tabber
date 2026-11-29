import ApplicationServices
import Darwin
import Foundation
import os
import Synchronization

/// The window-server ID behind an Accessibility window, through Accessibility's private
/// `_AXUIElementGetWindow`, so windows pair by ID rather
/// than by frame alone. Read-only. What it reports is used only once `AXWindowIDCheck` has
/// accepted it.
///
/// Guards: the `switcher.disableAXWindowID` kill switch, then the `AXWindowIDGate` major-version check,
/// then the runtime `dlsym` lookup, made only past those two (`PrivateAPIGate.order`); then the
/// caller's deadline before each call, and `.cannotComplete` treated as a stall. Status
/// changes and the launch's first call (`AXError` at info) are logged under category `AXWindowID`.
nonisolated enum AXWindowID {
    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    private static let log = Logger(category: "AXWindowID")
    /// Looked up once; nil when this macOS doesn't have it.
    private static let getWindow: GetWindow? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), // RTLD_DEFAULT
                                                     "_AXUIElementGetWindow")
        .map { unsafeBitCast($0, to: GetWindow.self) }
    /// The status last logged, so a change is logged once.
    private static let lastStatus = Mutex<AXWindowIDGate.Status?>(nil)
    /// Whether this launch's first call has been logged.
    private static let firstCallLogged = Mutex(false)

    /// What one call said.
    enum Answer: Equatable {
        case id(CGWindowID)
        /// The call returned this error (the ID isn't used).
        case failed(AXError)
        /// The app didn't answer in time (`.cannotComplete`): the read stalled.
        case stalled
    }

    /// Whether the call can be made now (gate, kill switch, symbol). Logs a change.
    static func status(store: any KeyValueStore = UserDefaults.standard) -> AXWindowIDGate.Status {
        let disabled = store.storedBool(forKey: PrefKey.disableAXWindowID)
        let status = AXWindowIDGate.status(osMajor: MacOS.major, isDisabled: disabled, hasSymbol: getWindow != nil)
        let changed = lastStatus.withLock { last in
            defer { last = status }
            return last != status
        }
        if changed { log.notice("Window IDs from Accessibility: \(status.rawValue, privacy: .public)") }
        return status
    }

    /// Whether the call can be made now (gate, kill switch, symbol). Logs a change. Check
    /// once per read, then call `windowID` for each element.
    static func isAvailable(store: any KeyValueStore = UserDefaults.standard) -> Bool {
        status(store: store) == .available
    }

    static var isAvailable: Bool {
        isAvailable()
    }

    /// The element's window ID. Call only after `isAvailable` said yes.
    static func windowID(of element: AXUIElement) -> Answer {
        guard let getWindow else { return .failed(.apiDisabled) }
        var id: CGWindowID = 0
        let error = getWindow(element, &id)
        logFirst(error, id: id)
        if error == .cannotComplete { return .stalled }
        return error == .success ? .id(id) : .failed(error)
    }

    /// Logs the launch's first call once at info level.
    private static func logFirst(_ error: AXError, id: CGWindowID) {
        guard firstCallLogged.withLock({ logged in
            defer { logged = true }
            return !logged
        }) else { return }
        let outcome = error == .success ? (id == 0 ? "succeeded with ID 0" : "succeeded") : "failed"
        log.info("""
            Window IDs from Accessibility: first call \(outcome, privacy: .public), \
            AXError \(error.rawValue, privacy: .public)
            """)
    }
}
