import Foundation

/// The day a live Calendar icon shows, so a cached icon is used only while it's still today's:
/// the era, year, month and day of a moment in a calendar (the user's, which follows the time
/// zone and the calendar system as they change).
nonisolated struct CalendarIconDay: Equatable, Sendable {
    private let components: DateComponents

    init(_ date: Date, in calendar: Calendar) {
        components = calendar.dateComponents([.era, .year, .month, .day], from: date)
    }

    /// Whether `date`, in `calendar`, is still this day.
    func isCurrent(at date: Date, in calendar: Calendar) -> Bool {
        self == CalendarIconDay(date, in: calendar)
    }
}
