import Foundation
import Testing
@testable import Tabber

@Suite struct InstanceOwnershipTests {
    private typealias Rival = InstanceOwnership.Rival
    private let early = Date(timeIntervalSinceReferenceDate: 100)
    private var late: Date { early.addingTimeInterval(5) }
    private static let allChecks: [InstanceOwnership.RivalCheck] = [.verified, .mismatched, .replacedOnDisk, .unreadable]

    @Test func aCopyWithNoRivalsOwnsTheShortcut() {
        #expect(InstanceOwnership.decide(selfPID: 500, selfLaunched: early, rivals: []) == .own)
        #expect(InstanceOwnership.decide(selfPID: 500, selfLaunched: nil, rivals: []) == .own)
    }

    @Test func aLaterCopyHandsOverToAVerifiedEarlierCopy() {
        let rival = Rival(pid: 400, launched: early, check: .verified)
        #expect(InstanceOwnership.decide(selfPID: 500, selfLaunched: late, rivals: [rival]) == .handOver(pid: 400))
    }

    @Test(arguments: [InstanceOwnership.RivalCheck.mismatched, .replacedOnDisk, .unreadable])
    func aLaterCopyIsBlockedByAnEarlierCopyThatFailsVerification(_ check: InstanceOwnership.RivalCheck) {
        let rival = Rival(pid: 400, launched: early, check: check)
        let decision = InstanceOwnership.decide(selfPID: 500, selfLaunched: late, rivals: [rival])
        #expect(decision == .blocked(pid: 400, check: check))
        #expect(decision != .own)
    }

    /// An update replaced the running copy's app: it still owns ⌘⇥ until the user chooses.
    @Test func aRivalReplacedOnDiskBlocksTakeoverLikeAMismatch() {
        let rival = Rival(pid: 400, launched: early, check: .replacedOnDisk)
        #expect(InstanceOwnership.decide(selfPID: 500, selfLaunched: late, rivals: [rival])
            == .blocked(pid: 400, check: .replacedOnDisk))
    }

    @Test(arguments: [InstanceOwnership.RivalCheck.verified, .mismatched, .replacedOnDisk, .unreadable])
    func anEarlierCopyStillOwnsWhateverALaterRivalsCheckSays(_ check: InstanceOwnership.RivalCheck) {
        let rival = Rival(pid: 400, launched: late, check: check)
        #expect(InstanceOwnership.decide(selfPID: 500, selfLaunched: early, rivals: [rival]) == .own)
    }

    /// The invariant: seen from every copy, whatever each one's checks of the others found,
    /// exactly one copy owns ⌘⇥ and every other one defers to that same copy.
    @Test func everyCopyAgreesOnOneOwnerWhateverVerificationSays() {
        let copies: [(pid: pid_t, launched: Date?)] = [
            (pid: 700, launched: late), (pid: 600, launched: nil), (pid: 300, launched: early), (pid: 200, launched: late),
        ]
        let checks = Self.allChecks
        // Each copy's checks of the others, cycling through every check in a different order per copy.
        for offset in 0..<checks.count {
            var owners: [pid_t] = []
            var deferredTo: Set<pid_t> = []
            for (index, copy) in copies.enumerated() {
                let rivals = copies.enumerated().filter { $0.offset != index }.map { other in
                    Rival(pid: other.element.pid, launched: other.element.launched,
                          check: checks[(other.offset + index + offset) % checks.count])
                }
                switch InstanceOwnership.decide(selfPID: copy.pid, selfLaunched: copy.launched, rivals: rivals) {
                case .own: owners.append(copy.pid)
                case let .handOver(pid), let .blocked(pid, _): deferredTo.insert(pid)
                }
            }
            #expect(owners == [300])
            #expect(deferredTo == [300])
        }
    }

    @Test func tiesAndMissingLaunchDatesFollowTheLedgerOrder() {
        // Same launch date: the lower pid owns.
        let tie = Rival(pid: 400, launched: early, check: .mismatched)
        #expect(InstanceOwnership.decide(selfPID: 500, selfLaunched: early, rivals: [tie]) == .blocked(pid: 400, check: .mismatched))
        #expect(InstanceOwnership.decide(selfPID: 300, selfLaunched: early, rivals: [tie]) == .own)
        // No launch date loses to one with a date.
        let undated = Rival(pid: 100, launched: nil, check: .verified)
        #expect(InstanceOwnership.decide(selfPID: 500, selfLaunched: late, rivals: [undated]) == .own)
        let dated = Rival(pid: 900, launched: late, check: .verified)
        #expect(InstanceOwnership.decide(selfPID: 100, selfLaunched: nil, rivals: [dated]) == .handOver(pid: 900))
    }

    @Test func aRivalReportingThisCopysPidIsIgnored() {
        let echo = Rival(pid: 500, launched: early, check: .mismatched)
        #expect(InstanceOwnership.decide(selfPID: 500, selfLaunched: late, rivals: [echo]) == .own)
    }
}
