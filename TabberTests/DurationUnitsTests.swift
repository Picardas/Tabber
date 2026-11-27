import Dispatch
import Testing
@testable import Tabber

@Suite struct DurationUnitsTests {
    @Test func wholeMillisecondsRoundTowardZero() {
        #expect(Duration.milliseconds(80).wholeMilliseconds == 80)
        #expect((Duration.milliseconds(1) + .microseconds(999)).wholeMilliseconds == 1)
        #expect(Duration.microseconds(999).wholeMilliseconds == 0)
        #expect(Duration.seconds(3).wholeMilliseconds == 3000)
        #expect((Duration.zero - .microseconds(1500)).wholeMilliseconds == -1)
    }

    @Test func secondsAreAFloatingPointNumber() {
        #expect(Duration.milliseconds(500).inSeconds == 0.5)
        #expect(Duration.seconds(2).inSeconds == 2)
        #expect(Duration.milliseconds(50).inSeconds == 0.05)
    }

    @Test func dispatchIntervalsAreToTheNanosecond() {
        #expect(Duration.milliseconds(30).dispatchInterval == .nanoseconds(30_000_000))
        #expect(Duration.seconds(1).dispatchInterval == .nanoseconds(1_000_000_000))
    }
}
