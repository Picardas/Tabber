import Foundation

/// Tabber's builds. Debug has its own bundle ID (so its settings and
/// Accessibility grant are its own), and running copies compete for ⌘⇥.
nonisolated enum TabberIdentity {
    static let releaseBundleID = "com.picardas.Tabber"
    static let debugBundleID = "com.picardas.Tabber.debug"

    /// Code-signing properties extracted from a running process to verify single-instance handover.
    struct SigningIdentity: Equatable, Sendable {
        var teamID: String?
        var cdHash: Data?
        var isAdHoc: Bool
        var isValid: Bool
    }

    /// Every bundle ID whose running copy competes for ⌘⇥, own included.
    static func rivals(of own: String?) -> [String] {
        var ids = [releaseBundleID, debugBundleID]
        if let own, !ids.contains(own) { ids.append(own) }
        return ids
    }

    /// Whether this copy may hand over launch/Settings reopening to `rival`.
    /// Requires both signatures to be valid, and either matching non-empty Team IDs (non-ad-hoc)
    /// or, when this copy has no Team ID (unsigned/ad-hoc), the rival also having no Team ID
    /// and a matching non-empty CDHash.
    static func canHandOver(own: SigningIdentity?, rival: SigningIdentity?) -> Bool {
        guard let own, let rival, own.isValid, rival.isValid else { return false }
        let ownTeam = own.teamID.flatMap { $0.isEmpty ? nil : $0 }
        let rivalTeam = rival.teamID.flatMap { $0.isEmpty ? nil : $0 }
        if let ownTeam {
            guard !own.isAdHoc, !rival.isAdHoc else { return false }
            return ownTeam == rivalTeam
        }
        guard rivalTeam == nil,
              let ownHash = own.cdHash, !ownHash.isEmpty,
              rival.cdHash == ownHash
        else { return false }
        return true
    }
}
