import Foundation
import SwiftData

/// Generated once per week for the prior completed Monday–Sunday window.
@Model
final class WeeklySummary {
    /// Local ISO date string of the Monday that starts this week ("YYYY-MM-DD").
    var weekStartDate: String

    /// JSON-encoded [DailySummarySnapshot].
    var daysData: Data = Data()

    var adherenceScore: Double = 0   // 0.0 – 1.0
    var averageCalories: Int = 0

    var weightStartKg: Double?
    var weightEndKg: Double?
    var weightTrendDeltaKg: Double?

    var generatedAt: Date = Date()

    init(weekStartDate: String) {
        self.weekStartDate = weekStartDate
    }

    // MARK: - Decoded snapshots

    var days: [DailySummarySnapshot] {
        get {
            (try? JSONDecoder().decode([DailySummarySnapshot].self, from: daysData)) ?? []
        }
        set {
            daysData = (try? JSONEncoder().encode(newValue)) ?? Data()
        }
    }

    // MARK: - Computed

    var starRating: Int {
        switch adherenceScore {
        case 0.9...: 5
        case 0.75...: 4
        case 0.6...: 3
        case 0.4...: 2
        default: 1
        }
    }

    var weekEndDate: String {
        guard let monday = Date.fromISODateString(weekStartDate) else { return weekStartDate }
        let sunday = Calendar.current.date(byAdding: .day, value: 6, to: monday) ?? monday
        return sunday.isoDateString
    }
}
