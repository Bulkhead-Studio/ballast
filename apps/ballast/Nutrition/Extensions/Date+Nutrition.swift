// Date+Nutrition · Calendar-local YYYY-MM-DD key formatting and parsing without UTC midnight drift.
// INVARIANT: All daily log keys and HealthKit day boundaries resolve in the user's local calendar.
// WHY: ISO8601 Date parsing defaults to UTC, which shifts dates backwards in negative UTC offsets.

import Foundation

extension Date {
    /// Returns local calendar "YYYY-MM-DD" string (e.g. "2026-12-09").
    var isoDateString: String {
        isoDateString(calendar: .current)
    }

    func isoDateString(calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: self)
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        return "\(year.formatted(.number.grouping(.never).precision(.integerLength(4))))-\(month.formatted(.number.grouping(.never).precision(.integerLength(2))))-\(day.formatted(.number.grouping(.never).precision(.integerLength(2))))"
    }

    /// Parses a local calendar "YYYY-MM-DD" key into local start-of-day.
    static func fromISODateString(_ dateString: String, calendar: Calendar = .current) -> Date? {
        let parts = dateString.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
            return nil
        }
        let components = DateComponents(calendar: calendar, timeZone: calendar.timeZone, year: year, month: month, day: day)
        return calendar.date(from: components).map { calendar.startOfDay(for: $0) }
    }
}
