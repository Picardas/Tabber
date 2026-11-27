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

    @Test func canHandOverMatchesTeamID() {
        let hashA = Data([0xAA, 0xBB])
        let hashB = Data([0xCC, 0xDD])
        let own = TabberIdentity.SigningIdentity(teamID: "TEAM123456", cdHash: hashA, isAdHoc: false, isValid: true)
        let sameTeamDifferentBuild = TabberIdentity.SigningIdentity(teamID: "TEAM123456", cdHash: hashB, isAdHoc: false, isValid: true)
        let otherTeam = TabberIdentity.SigningIdentity(teamID: "OTHER99999", cdHash: hashA, isAdHoc: false, isValid: true)
        let adHocSameHash = TabberIdentity.SigningIdentity(teamID: nil, cdHash: hashA, isAdHoc: true, isValid: true)
        let adHocClaimingTeam = TabberIdentity.SigningIdentity(teamID: "TEAM123456", cdHash: hashA, isAdHoc: true, isValid: true)

        #expect(TabberIdentity.canHandOver(own: own, rival: sameTeamDifferentBuild))
        #expect(!TabberIdentity.canHandOver(own: own, rival: otherTeam))
        #expect(!TabberIdentity.canHandOver(own: own, rival: adHocSameHash))
        #expect(!TabberIdentity.canHandOver(own: own, rival: adHocClaimingTeam))
        #expect(!TabberIdentity.canHandOver(own: adHocClaimingTeam, rival: own))
    }

    @Test func canHandOverAdHocRequiresMatchingCDHashAndNoTeam() {
        let hashA = Data([0x01, 0x02, 0x03])
        let hashB = Data([0x04, 0x05, 0x06])
        let adHocA = TabberIdentity.SigningIdentity(teamID: nil, cdHash: hashA, isAdHoc: true, isValid: true)
        let adHocEmptyTeamA = TabberIdentity.SigningIdentity(teamID: "", cdHash: hashA, isAdHoc: true, isValid: true)
        let adHocB = TabberIdentity.SigningIdentity(teamID: nil, cdHash: hashB, isAdHoc: true, isValid: true)
        let adHocNoHash = TabberIdentity.SigningIdentity(teamID: nil, cdHash: nil, isAdHoc: true, isValid: true)
        let adHocEmptyHash = TabberIdentity.SigningIdentity(teamID: nil, cdHash: Data(), isAdHoc: true, isValid: true)
        let teamSameHash = TabberIdentity.SigningIdentity(teamID: "TEAM123456", cdHash: hashA, isAdHoc: false, isValid: true)

        #expect(TabberIdentity.canHandOver(own: adHocA, rival: adHocA))
        #expect(TabberIdentity.canHandOver(own: adHocA, rival: adHocEmptyTeamA))
        #expect(TabberIdentity.canHandOver(own: adHocEmptyTeamA, rival: adHocA))
        #expect(!TabberIdentity.canHandOver(own: adHocA, rival: adHocB))
        #expect(!TabberIdentity.canHandOver(own: adHocA, rival: adHocNoHash))
        #expect(!TabberIdentity.canHandOver(own: adHocNoHash, rival: adHocNoHash))
        #expect(!TabberIdentity.canHandOver(own: adHocEmptyHash, rival: adHocEmptyHash))
        #expect(!TabberIdentity.canHandOver(own: adHocA, rival: teamSameHash))
    }

    @Test func canHandOverRejectsNilOrInvalidIdentities() {
        let hash = Data([0x10, 0x20])
        let validTeam = TabberIdentity.SigningIdentity(teamID: "TEAM123456", cdHash: hash, isAdHoc: false, isValid: true)
        let invalidTeam = TabberIdentity.SigningIdentity(teamID: "TEAM123456", cdHash: hash, isAdHoc: false, isValid: false)
        let validAdHoc = TabberIdentity.SigningIdentity(teamID: nil, cdHash: hash, isAdHoc: true, isValid: true)
        let invalidAdHoc = TabberIdentity.SigningIdentity(teamID: nil, cdHash: hash, isAdHoc: true, isValid: false)

        #expect(!TabberIdentity.canHandOver(own: nil, rival: validTeam))
        #expect(!TabberIdentity.canHandOver(own: validTeam, rival: nil))
        #expect(!TabberIdentity.canHandOver(own: nil, rival: nil))
        #expect(!TabberIdentity.canHandOver(own: invalidTeam, rival: validTeam))
        #expect(!TabberIdentity.canHandOver(own: validTeam, rival: invalidTeam))
        #expect(!TabberIdentity.canHandOver(own: invalidAdHoc, rival: validAdHoc))
        #expect(!TabberIdentity.canHandOver(own: validAdHoc, rival: invalidAdHoc))
    }
}
