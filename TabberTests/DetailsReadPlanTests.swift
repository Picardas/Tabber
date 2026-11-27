import Testing
@testable import Tabber

@Suite struct DetailsReadPlanTests {
    /// Every combination of the five settings.
    private static let policies: [VisibilityPolicy] = (0..<32).map { bits in
        VisibilityPolicy(showMinimized: bits & 1 != 0, showHidden: bits & 2 != 0, allDesktops: bits & 4 != 0,
                         allWindows: bits & 8 != 0, fullScreen: bits & 16 != 0)
    }

    /// The read a session ends up using.
    private func used(_ resolution: DetailsReadPlan.Resolution, started: DetailsRead) -> DetailsRead {
        switch resolution {
        case .none: .none
        case .useStarted: started
        case let .readNow(read): read
        }
    }

    @Test func windowsModeStartsItsTitleReadAtOnce() {
        let policy = VisibilityPolicy(allWindows: true)
        for available in [false, true] {
            #expect(DetailsReadPlan.predicted(policy, spacesAvailable: available) == .titles)
            #expect(DetailsReadPlan.resolve(started: .titles, needed: .titles) == .useStarted)
        }
    }

    @Test func spacesThatFailAfterAllAreReadAfterwardsAsBefore() {
        let policy = VisibilityPolicy(showMinimized: true)
        let started = DetailsReadPlan.predicted(policy, spacesAvailable: true)
        #expect(started == .none)
        #expect(DetailsReadPlan.resolve(started: started, needed: policy.detailsRead(hasSpaces: true)) == .none)
        #expect(DetailsReadPlan.resolve(started: started, needed: policy.detailsRead(hasSpaces: false))
            == .readNow(.states))
    }

    @Test func withoutTheSpacesReaderTheStatesReadStartsAtOnce() {
        let policy = VisibilityPolicy(allDesktops: true)
        let started = DetailsReadPlan.predicted(policy, spacesAvailable: false)
        #expect(started == .states)
        #expect(DetailsReadPlan.resolve(started: started, needed: .states) == .useStarted)
        // Spaces that came back anyway (the kill switch turned off meanwhile): the read is ignored.
        #expect(DetailsReadPlan.resolve(started: started, needed: .none) == .none)
    }

    @Test func theReadUsedIsAlwaysTheOneNeededAndNeverRacesAnother() {
        for policy in Self.policies {
            for available in [false, true] {
                for gotSpaces in [false, true] {
                    let started = DetailsReadPlan.predicted(policy, spacesAvailable: available)
                    let needed = policy.detailsRead(hasSpaces: gotSpaces)
                    let resolution = DetailsReadPlan.resolve(started: started, needed: needed)
                    #expect(used(resolution, started: started) == needed)
                    // A read run afterwards never overlaps one started before, which would hold its apps.
                    if case .readNow = resolution { #expect(started == .none) }
                }
            }
        }
    }
}
