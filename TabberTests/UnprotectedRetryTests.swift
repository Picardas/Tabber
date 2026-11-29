import Testing
@testable import Tabber

@Suite struct UnprotectedRetryTests {
    @Test func retriesBackOffThenTellTheUserOnce() {
        var retry = UnprotectedRetry()
        let steps = (0..<8).map { _ in retry.next() }
        #expect(steps == [.retry(after: 2), .retry(after: 4), .retry(after: 8), .retry(after: 16),
                          .retry(after: 32), .tellUser, .done, .done])
    }

    @Test func tryAgainStartsTheScheduleOver() {
        var retry = UnprotectedRetry()
        for _ in 0..<7 { _ = retry.next() }
        retry.reset()
        #expect(retry.next() == .retry(after: 2))
    }

    @Test func theRetriesTakeAboutAMinute() {
        #expect(UnprotectedRetry.delays.reduce(0, +) == 62)
    }

    @Test func givingUpTellsTheUserOnceAndStopsTheRetries() {
        var retry = UnprotectedRetry()
        _ = retry.next()
        #expect(retry.giveUp() == .tellUser)
        #expect(retry.next() == .done)
        #expect(retry.giveUp() == .done)
    }

    @Test func givingUpAfterTheRetriesWereUsedUpSaysNothingMore() {
        var retry = UnprotectedRetry()
        let steps = (0..<6).map { _ in retry.next() }
        #expect(steps.last == .tellUser)
        #expect(retry.giveUp() == .done)
    }

    @Test func tryAgainAfterGivingUpRetriesAgain() {
        var retry = UnprotectedRetry()
        _ = retry.giveUp()
        retry.reset()
        #expect(retry.next() == .retry(after: 2))
    }
}
