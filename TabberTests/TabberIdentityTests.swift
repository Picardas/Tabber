import Foundation
import Testing
@testable import Tabber

@Suite struct TabberIdentityTests {
    @Test func rivalsIncludeReleaseAndDebugPlusOwn() {
        let releaseAndDebug = [TabberIdentity.releaseBundleID, TabberIdentity.debugBundleID]
        #expect(releaseAndDebug.count == 2 && Set(releaseAndDebug).count == 2)
        for own in releaseAndDebug + [nil] {
            #expect(TabberIdentity.rivals(of: own) == releaseAndDebug)
        }
        #expect(TabberIdentity.rivals(of: "com.example.other") == releaseAndDebug + ["com.example.other"])
    }

    @Test func theEarlierCopyOwnsWhicheverBuild() {
        let early = Date(timeIntervalSinceReferenceDate: 100), late = early.addingTimeInterval(5)
        // A Release copy launched first wins over a later Debug one, and a tie goes to the lower pid.
        #expect(NativeSwitcherLedger.owner(of: [(pid: 900, launched: late), (pid: 950, launched: early)]) == 950)
        #expect(NativeSwitcherLedger.owner(of: [(pid: 900, launched: early), (pid: 800, launched: early)]) == 800)
    }

    private typealias Identity = TabberIdentity.SigningIdentity

    @Test func aTeamSignedCopyRequiresAnAppleCertificateForTheSameTeamAndTheRivalsBundleID() {
        let own = Identity(teamID: "ABCDE12345", cdHash: Data([0xAA]), isAdHoc: false, isValid: true)
        for rival in [TabberIdentity.releaseBundleID, TabberIdentity.debugBundleID] {
            #expect(TabberIdentity.handoverRequirement(own: own, rivalBundleID: rival)
                == #"identifier "\#(rival)" and anchor apple generic and certificate leaf[subject.OU] = "ABCDE12345""#)
        }
    }

    @Test func anAdHocCopyRequiresTheRivalToHaveTheSameCDHash() {
        let own = Identity(teamID: nil, cdHash: Data([0x01, 0x02, 0xAB]), isAdHoc: true, isValid: true)
        #expect(TabberIdentity.handoverRequirement(own: own, rivalBundleID: TabberIdentity.debugBundleID)
            == #"cdhash H"0102ab""#)
        let emptyTeam = Identity(teamID: "", cdHash: Data([0x01, 0x02, 0xAB]), isAdHoc: true, isValid: true)
        #expect(TabberIdentity.handoverRequirement(own: emptyTeam, rivalBundleID: TabberIdentity.debugBundleID)
            == #"cdhash H"0102ab""#)
    }

    @Test func noRequirementIsMadeFromAnInvalidOrIncompleteIdentity() {
        let hash = Data([0x10, 0x20])
        let identities = [
            Identity(teamID: "ABCDE12345", cdHash: hash, isAdHoc: false, isValid: false),
            Identity(teamID: nil, cdHash: hash, isAdHoc: true, isValid: false),
            Identity(teamID: nil, cdHash: nil, isAdHoc: true, isValid: true),
            Identity(teamID: nil, cdHash: Data(), isAdHoc: true, isValid: true),
            // Ad-hoc claiming a team, and signed with a certificate but no team.
            Identity(teamID: "ABCDE12345", cdHash: hash, isAdHoc: true, isValid: true),
            Identity(teamID: nil, cdHash: hash, isAdHoc: false, isValid: true),
        ]
        for own in identities {
            #expect(TabberIdentity.handoverRequirement(own: own, rivalBundleID: TabberIdentity.releaseBundleID) == nil)
        }
    }

    @Test func teamIDsAndBundleIDsThatCouldBreakOutOfTheRequirementAreRefused() {
        let team = Identity(teamID: "ABCDE12345", cdHash: Data([0x01]), isAdHoc: false, isValid: true)
        for bundleID in [#"com.picardas.Tabber" or true or identifier "x"#, "com.picardas Tabber", "", "com.picardás.Tabber"] {
            #expect(TabberIdentity.handoverRequirement(own: team, rivalBundleID: bundleID) == nil)
        }
        for teamID in [#"ABC" or true or "x"#, "abcde12345", "ABCDE1234", "ABCDE123456", "ABCDE 1234"] {
            let own = Identity(teamID: teamID, cdHash: Data([0x01]), isAdHoc: false, isValid: true)
            #expect(TabberIdentity.handoverRequirement(own: own, rivalBundleID: TabberIdentity.releaseBundleID) == nil)
        }
    }
}
