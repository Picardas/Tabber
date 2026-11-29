import Testing
@testable import Tabber

@Suite struct HandBackRetryTests {
    @Test func retriesBackOffToEveryFiveMinutesAndNeverStop() {
        var retry = HandBackRetry()
        let first = (0..<9).map { _ in retry.next() }
        #expect(first == [1, 2, 4, 8, 16, 32, 60, 120, 300])
        let later = (0..<20).map { _ in retry.next() }
        #expect(later.allSatisfy { $0 == 300 })
        #expect(retry.attempts == 29)
    }

    @Test func tryAgainStartsTheScheduleOver() {
        var retry = HandBackRetry()
        for _ in 0..<12 { _ = retry.next() }
        retry.reset()
        #expect(retry.next() == 1)
    }
}
