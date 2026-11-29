import ApplicationServices
import Darwin
import Foundation
import os
import Synchronization

/// Another app's Accessibility element by its element ID, through Accessibility's private
/// `_AXUIElementCreateWithRemoteToken`, so its windows on
/// other desktops and in full screen, which AXWindows doesn't list, get titles and can be
/// raised, unminimized and closed. Read-only but for those actions, which only ever go to an
/// element whose window ID is re-read and matches (`WindowDetails.find`).
///
/// Guards (`AXRemoteWindowsGate`), in order: `switcher.disableAXRemoteWindows`, macOS 27 only, the runtime
/// `dlsym` lookup (made only past those two, `PrivateAPIGate.order`), `AXWindowID` availability, and
/// `RemoteWindowsHealth`. Logs status changes and the launch's first probe
/// (`AXError` at info) under category `AXRemoteElement`.
nonisolated enum AXRemoteElement {
    private typealias Create = @convention(c) (CFData) -> Unmanaged<AXUIElement>?

    private static let log = Logger(category: "AXRemoteElement")
    /// Looked up once; nil when this macOS doesn't have it.
    private static let create: Create? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), // RTLD_DEFAULT
                                               "_AXUIElementCreateWithRemoteToken")
        .map { unsafeBitCast($0, to: Create.self) }
    /// The status last logged, so it's logged once per launch and on a change.
    private static let lastStatus = Mutex<AXRemoteWindowsGate.Status?>(nil)
    private static let health = Mutex(RemoteWindowsHealth())
    /// Whether this launch's first probe has been logged.
    private static let firstProbeLogged = Mutex(false)

    /// Whether remote elements can be used now (`AXRemoteWindowsGate.status`). Logs a change.
    static func status(store: any KeyValueStore = UserDefaults.standard) -> AXRemoteWindowsGate.Status {
        let status = AXRemoteWindowsGate.status(
            osMajor: MacOS.major, isDisabled: store.storedBool(forKey: PrefKey.disableAXRemoteWindows),
            hasSymbol: create != nil, windowIDs: AXWindowID.isAvailable(store: store),
            foundNone: health.withLock(\.foundNone))
        let changed = lastStatus.withLock { last in
            defer { last = status }
            return last != status
        }
        if changed {
            if status == .available {
                log.notice("Remote windows: available")
            } else {
                log.notice("Remote windows: unavailable (\(status.rawValue, privacy: .public)); titles from this desktop only")
            }
        }
        return status
    }

    /// Whether remote elements can be used now. Logs a change. Check once per read or pass.
    static func isAvailable(store: any KeyValueStore = UserDefaults.standard) -> Bool {
        status(store: store) == .available
    }

    static var isAvailable: Bool {
        isAvailable()
    }

    /// A sweep ended (`RemoteWindowScan`): weighed for the run (`RemoteWindowsHealth`).
    static func sweepEnded(foundWindows: Bool, appHasAXWindows: Bool) {
        let turnedOff = health.withLock { $0.sweepEnded(foundWindows: foundWindows, appHasAXWindows: appHasAXWindows) }
        if turnedOff { _ = isAvailable }
    }

    /// The element `element` of `pid`, made from its remote token (+1, released by ARC); nil
    /// without the symbol or when the call gives none.
    static func element(pid: pid_t, element: UInt64) -> AXUIElement? {
        guard let create else { return nil }
        return create(AXRemoteToken.make(pid: pid, element: element) as CFData)?.takeRetainedValue()
    }

    /// What element ID `id` of `pid` is, with each call given `timeout`: its role (one call;
    /// `.cannotComplete` is a stall), then, for a window of that pid, its window ID.
    static func probe(pid: pid_t, id: UInt64, timeout: Duration) -> RemoteWindowScan.Answer {
        guard let element = element(pid: pid, element: id) else { return .none }
        AXUIElementSetMessagingTimeout(element, Float(timeout.inSeconds))
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value)
        logFirst(error)
        switch error {
        case .success: break
        case .cannotComplete: return .stalled
        // It's there, it just has no role.
        case .attributeUnsupported, .noValue: return .other
        default: return .none
        }
        guard let value, CFGetTypeID(value) == CFStringGetTypeID(), (value as? String) == kAXWindowRole as String
        else { return .other }
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return .other }
        return switch AXWindowID.windowID(of: element) {
        case let .id(window): .window(window)
        case .failed: .window(nil)
        case .stalled: .stalled
        }
    }

    /// Logs the launch's first probe once at info level.
    private static func logFirst(_ error: AXError) {
        guard firstProbeLogged.withLock({ logged in
            defer { logged = true }
            return !logged
        }) else { return }
        log.info("Remote windows: first probe AXError \(error.rawValue, privacy: .public)")
    }
}
