import Testing
@testable import Tabber

@Suite struct ShowStagesTests {
    @Test func everyStageThatRanIsListedToATenthOfAMillisecond() {
        let stages = ShowStages(lists: .microseconds(3_240), tags: .microseconds(850), tagsStatus: .usable,
                                details: .microseconds(12_449), detailsRead: .titles)
        #expect(stages.line == "Show stages: lists 3.2 ms, tags 0.9 ms (usable), details 12.4 ms (titles)")
    }

    @Test func aStageThatDidntRunIsLeftOut() {
        // No spaces read: no lists or tags, and no Accessibility read to wait for.
        #expect(ShowStages().line == "Show stages: details none")
        // Tags not back in time: their status, no time; a states read.
        let late = ShowStages(lists: .milliseconds(4), tagsStatus: .late, details: .microseconds(50), detailsRead: .states)
        #expect(late.line == "Show stages: lists 4.0 ms, tags (late), details 0.1 ms (states)")
        // Tags not asked for, or not read, aren't mentioned.
        #expect(ShowStages(lists: .milliseconds(2), tagsStatus: .notRead).line == "Show stages: lists 2.0 ms, details none")
    }

    @Test func millisecondsRoundHalfUpAcrossWholeSeconds() {
        #expect(ShowStages.milliseconds(.zero) == "0.0")
        #expect(ShowStages.milliseconds(.microseconds(49)) == "0.0")
        #expect(ShowStages.milliseconds(.microseconds(50)) == "0.1")
        #expect(ShowStages.milliseconds(.milliseconds(1_234) + .microseconds(560)) == "1234.6")
    }

    /// The rest of the ⌘⇥ path follows the first three stages, which keep their place in order.
    @Test func theRestOfThePathFollowsInOrder() {
        let stages = ShowStages(lists: .microseconds(300), tags: .microseconds(100), tagsStatus: .usable,
                                apps: .microseconds(640), windows: .microseconds(1_120),
                                snapshot: .microseconds(870), draw: .microseconds(9_800))
        #expect(stages.line == "Show stages: lists 0.3 ms, tags 0.1 ms (usable), details none, apps 0.6 ms, "
                + "windows 1.1 ms, snapshot 0.9 ms, draw 9.8 ms")
    }

    @Test func aRestStageNotTimedIsLeftOut() {
        #expect(ShowStages(apps: .milliseconds(1)).line == "Show stages: details none, apps 1.0 ms")
    }
}
