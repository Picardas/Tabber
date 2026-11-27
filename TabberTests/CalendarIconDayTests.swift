import Foundation
import Testing
@testable import Tabber

@Suite struct CalendarIconDayTests {
    private static func calendar(_ identifier: Calendar.Identifier = .gregorian, zone: String) -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private static func date(_ text: String) -> Date {
        try! Date(text, strategy: .iso8601)
    }

    @Test func laterTheSameDayIsStillCurrent() {
        let london = Self.calendar(zone: "Europe/London")
        let day = CalendarIconDay(Self.date("2026-11-26T08:00:00Z"), in: london)
        #expect(day.isCurrent(at: Self.date("2026-11-26T23:59:59Z"), in: london))
    }

    @Test func oneSecondPastMidnightIsANewDay() {
        let london = Self.calendar(zone: "Europe/London")
        let day = CalendarIconDay(Self.date("2026-11-26T23:59:59Z"), in: london)
        #expect(!day.isCurrent(at: Self.date("2026-11-27T00:00:00Z"), in: london))
    }

    @Test func aTimeZoneChangeThatChangesTheDateIsANewDay() {
        // 23:30 in London is already the next morning in Tokyo.
        let moment = Self.date("2026-11-26T23:30:00Z")
        let day = CalendarIconDay(moment, in: Self.calendar(zone: "Europe/London"))
        #expect(!day.isCurrent(at: moment, in: Self.calendar(zone: "Asia/Tokyo")))
        // One that keeps the date keeps the icon.
        #expect(day.isCurrent(at: moment, in: Self.calendar(zone: "Europe/Lisbon")))
    }

    @Test func theJapaneseEraBoundaryIsANewDayAndADifferentEra() {
        // Heisei ended on 30 April 2019; Reiwa began on 1 May 2019.
        let japanese = Self.calendar(.japanese, zone: "Asia/Tokyo")
        let lastHeisei = Self.date("2019-04-30T12:00:00+09:00")
        let firstReiwa = Self.date("2019-05-01T00:00:00+09:00")
        let day = CalendarIconDay(lastHeisei, in: japanese)
        #expect(!day.isCurrent(at: firstReiwa, in: japanese))
        #expect(japanese.component(.era, from: lastHeisei) != japanese.component(.era, from: firstReiwa))
    }
}
