import Foundation

/// Which running copy owns ⌘⇥, and what this copy does about it. Every live rival counts toward
/// ownership, verified or not, so all copies agree on one owner (the earliest launched, as
/// `NativeSwitcherLedger.owner` orders them). Verification only decides whether a later copy hands
/// over to that owner or refuses, and refusing never means owning.
nonisolated enum InstanceOwnership {
    /// What verifying a running rival's code signature found.
    enum RivalCheck: Equatable, Sendable {
        /// Signed like this copy: handing over to it is safe.
        case verified
        /// Validly signed, but not like this copy (another team, or another ad-hoc build).
        case mismatched
        /// Its app was replaced on disk while it ran (an update, say), so what runs can't be checked.
        case replacedOnDisk
        /// Its signature, or this copy's, couldn't be read or checked.
        case unreadable
    }

    /// Another running copy that competes for ⌘⇥.
    struct Rival: Equatable, Sendable {
        var pid: pid_t
        var launched: Date?
        var check: RivalCheck
    }

    /// What this copy does at launch.
    enum Decision: Equatable, Sendable {
        /// Take ⌘⇥: no earlier copy is running.
        case own
        /// An earlier, verified copy owns ⌘⇥: open its Settings and quit.
        case handOver(pid: pid_t)
        /// An earlier copy owns ⌘⇥ but failed verification: leave ⌘⇥ and its saved state alone, and ask.
        case blocked(pid: pid_t, check: RivalCheck)
    }

    /// The decision for the copy with `selfPID`, given the other live copies.
    static func decide(selfPID: pid_t, selfLaunched: Date?, rivals: [Rival]) -> Decision {
        let others = rivals.filter { $0.pid != selfPID }
        let instances = others.map { (pid: $0.pid, launched: $0.launched) } + [(pid: selfPID, launched: selfLaunched)]
        guard let ownerPID = NativeSwitcherLedger.owner(of: instances), ownerPID != selfPID,
              let owner = others.first(where: { $0.pid == ownerPID })
        else { return .own }
        return owner.check == .verified ? .handOver(pid: owner.pid) : .blocked(pid: owner.pid, check: owner.check)
    }
}
