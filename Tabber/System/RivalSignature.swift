import Darwin
import Foundation
import Security
import os

/// Checks, through Security.framework, that a running rival copy is signed like this one before
/// this copy hands ⌘⇥ over to it: by the requirement `TabberIdentity.handoverRequirement` makes
/// (an Apple certificate for the same team, or the same CDHash ad-hoc), not by comparing the Team
/// IDs the signatures claim. The rival is named by its audit token, so every check is of the one
/// process that had the pid when it was looked up, never of a later process given the same pid.
nonisolated enum RivalSignature {
    private static let log = Logger(category: "RivalSignature")

    /// This copy's identity, valid only if its signature checks out and it meets the requirement
    /// made from it: a Team ID claimed in the signature but not in an Apple certificate isn't trusted.
    static func ownIdentity() -> TabberIdentity.SigningIdentity? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              var identity = identity(of: code)
        else { return nil }
        if identity.isValid {
            let text = Bundle.main.bundleIdentifier.flatMap {
                TabberIdentity.handoverRequirement(own: identity, rivalBundleID: $0)
            }
            let requirement = text.flatMap(requirement(from:))
            let status = requirement.map { SecCodeCheckValidity(code, [], $0) }
            if status != errSecSuccess {
                log.error("This copy doesn't meet its own handover requirement: \(status ?? 0, privacy: .public)")
                identity.isValid = false
            }
        }
        return identity
    }

    /// What checking the running copy with `pid` and `bundleID` against `own`'s requirement found.
    static func check(pid: pid_t, bundleID: String, own: TabberIdentity.SigningIdentity?) -> InstanceOwnership.RivalCheck {
        guard let own, own.isValid else { return .unreadable }
        guard let text = TabberIdentity.handoverRequirement(own: own, rivalBundleID: bundleID) else { return .mismatched }
        guard let token = auditToken(of: pid) else {
            log.notice("No audit token for rival pid=\(pid, privacy: .public)")
            return .unreadable
        }
        // Both attributes: Security refuses a token that isn't the pid's.
        let attributes = [kSecGuestAttributeAudit: token, kSecGuestAttributePid: pid] as CFDictionary
        var code: SecCode?
        let copyStatus = SecCodeCopyGuestWithAttributes(nil, attributes, [], &code)
        guard copyStatus == errSecSuccess, let code else {
            log.notice("Rival pid=\(pid, privacy: .public) not found: \(copyStatus, privacy: .public)")
            return .unreadable
        }
        guard let requirement = requirement(from: text) else { return .mismatched }
        let status = SecCodeCheckValidity(code, [], requirement)
        switch status {
        case errSecSuccess:
            return .verified
        case errSecCSStaticCodeChanged:
            log.notice("Rival pid=\(pid, privacy: .public) was replaced on disk")
            return .replacedOnDisk
        case errSecCSReqFailed:
            log.notice("Rival pid=\(pid, privacy: .public) isn't signed like this copy")
            return .mismatched
        default:
            log.notice("Rival pid=\(pid, privacy: .public) couldn't be checked: \(status, privacy: .public)")
            return .unreadable
        }
    }

    /// The Team ID, CDHash and ad-hoc flag of `code`, after checking that its signature is valid.
    private static func identity(of code: SecCode) -> TabberIdentity.SigningIdentity? {
        guard SecCodeCheckValidity(code, [], nil) == errSecSuccess else {
            return TabberIdentity.SigningIdentity(teamID: nil, cdHash: nil, isAdHoc: false, isValid: false)
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation))
        guard SecCodeCopySigningInformation(staticCode, flags, &info) == errSecSuccess,
              let dictionary = info as? [String: Any]
        else { return nil }
        let teamID = dictionary[kSecCodeInfoTeamIdentifier as String] as? String
        let cdHash = dictionary[kSecCodeInfoUnique as String] as? Data
        let rawFlags = (dictionary[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let isAdHoc = SecCodeSignatureFlags(rawValue: rawFlags).contains(.adhoc)
        return TabberIdentity.SigningIdentity(teamID: teamID, cdHash: cdHash, isAdHoc: isAdHoc, isValid: true)
    }

    private static func requirement(from text: String) -> SecRequirement? {
        var requirement: SecRequirement?
        let status = SecRequirementCreateWithString(text as CFString, [], &requirement)
        guard status == errSecSuccess, let requirement else {
            log.error("Handover requirement didn't compile: \(status, privacy: .public)")
            return nil
        }
        return requirement
    }

    /// The audit token of the process with `pid`, through its task name port: public Mach calls that
    /// work for a process of the same user without an entitlement. `NSRunningApplication` has none.
    private static func auditToken(of pid: pid_t) -> Data? {
        guard pid > 0 else { return nil }
        var port = mach_port_name_t(MACH_PORT_NULL)
        guard task_name_for_pid(mach_task_self_, pid, &port) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, port) }
        var token = audit_token_t()
        var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &token) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(port, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return withUnsafeBytes(of: token) { Data($0) }
    }
}
