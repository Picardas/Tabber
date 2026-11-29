import Foundation

/// Tabber's builds. Debug has its own bundle ID (so its settings and
/// Accessibility grant are its own), and running copies compete for ⌘⇥.
nonisolated enum TabberIdentity {
    static let releaseBundleID = "com.picardas.Tabber"
    static let debugBundleID = "com.picardas.Tabber.debug"

    /// This copy's own code-signing properties, from which the requirement a rival must meet is made.
    struct SigningIdentity: Equatable, Sendable {
        var teamID: String?
        var cdHash: Data?
        var isAdHoc: Bool
        /// The signature checked out, including against the requirement made from it.
        var isValid: Bool
    }

    /// Every bundle ID whose running copy competes for ⌘⇥, own included.
    static func rivals(of own: String?) -> [String] {
        var ids = [releaseBundleID, debugBundleID]
        if let own, !ids.contains(own) { ids.append(own) }
        return ids
    }

    /// The code requirement a running rival with `rivalBundleID` must satisfy for this copy to hand
    /// over to it, in Security's requirement language; this copy checks itself against it too.
    /// Team-signed: an Apple-issued certificate for the same team (checked in the certificate, not
    /// the Team ID the signature claims) and the rival's own bundle ID. Not the designated requirement:
    /// that pins this copy's bundle ID and its developer's own certificate, so Debug and Release, or
    /// two developers on one team, would never match. Ad-hoc: the very same code (CDHash).
    /// Nil when the identity can't vouch for anything, or a value could break out of its quotes.
    static func handoverRequirement(own: SigningIdentity, rivalBundleID: String) -> String? {
        guard own.isValid, isBundleID(rivalBundleID) else { return nil }
        let team = own.teamID.flatMap { $0.isEmpty ? nil : $0 }
        if let team {
            guard !own.isAdHoc, isTeamID(team) else { return nil }
            return #"identifier "\#(rivalBundleID)" and anchor apple generic and certificate leaf[subject.OU] = "\#(team)""#
        }
        guard own.isAdHoc, let hash = own.cdHash, !hash.isEmpty else { return nil }
        return #"cdhash H"\#(hash.map { String(format: "%02x", $0) }.joined())""#
    }

    /// Letters, digits, dots and hyphens: nothing that ends a quoted string or starts a clause.
    private static func isBundleID(_ id: String) -> Bool {
        !id.isEmpty && id.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "." || scalar == "-")
        }
    }

    /// Apple's Team IDs: ten uppercase letters and digits.
    private static func isTeamID(_ id: String) -> Bool {
        id.unicodeScalars.count == 10
            && id.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
    }
}
