import CoreFoundation
import Foundation

/// Whether the screen is locked or the login session is inactive, from workspace and
/// distributed notifications plus the public session dictionary (`CGSessionCopyCurrentDictionary`).
/// Tracking notifications explicitly keeps actions blocked even if the undocumented
/// "CGSSessionScreenIsLocked" key is ever missing or renamed; the dictionary check still catches
/// a lock before its notification arrives. Not being at the console isn't counted: a Screen
/// Sharing login works off the console all the time.
nonisolated struct SessionLock: Equatable, Sendable {
    static let screenIsLockedKey = "CGSSessionScreenIsLocked"

    /// Lock and console-session transitions observed from system notifications.
    enum Event: Equatable, Sendable {
        case screenLocked
        case screenUnlocked
        case sessionResigned
        case sessionBecameActive
    }

    private(set) var screenLocked = false
    private(set) var sessionInactive = false

    mutating func note(_ event: Event) {
        switch event {
        case .screenLocked: screenLocked = true
        case .screenUnlocked: screenLocked = false
        case .sessionResigned: sessionInactive = true
        case .sessionBecameActive: sessionInactive = false
        }
    }

    func isBlocked(session: [String: Any]?) -> Bool {
        if screenLocked || sessionInactive { return true }
        return Self.isBlocked(session)
    }

    /// Like `isBlocked(session:)`, but clears a stale `screenLocked` latch when the session
    /// dictionary explicitly reports `CGSSessionScreenIsLocked == false`. Missing or unreadable
    /// values leave `screenLocked` set, and `sessionInactive` is untouched.
    mutating func isBlockedReconciling(session: [String: Any]?) -> Bool {
        if screenLocked, Self.flag(session?[Self.screenIsLockedKey]) == false {
            screenLocked = false
        }
        return isBlocked(session: session)
    }

    static func isBlocked(_ session: [String: Any]?) -> Bool {
        guard let session else { return false }
        return flag(session[screenIsLockedKey]) == true
    }

    /// A CFBoolean or a number; anything else is unknown.
    private static func flag(_ value: Any?) -> Bool? {
        guard let value else { return nil }
        let object = value as CFTypeRef
        let type = CFGetTypeID(object)
        guard type == CFBooleanGetTypeID() || type == CFNumberGetTypeID() else { return nil }
        return (value as? NSNumber)?.boolValue
    }
}
