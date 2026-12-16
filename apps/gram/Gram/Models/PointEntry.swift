import Foundation
import SwiftData

/// A single timestamped point change. Positive delta = add, negative = subtract.
@Model
final class PointEntry {
    var id: UUID = UUID()
    var timestamp: Date = Date()
    var category: PointCategory
    var delta: Double

    /// True when this entry was logged as part of a Cheat Meal group.
    var isCheatMealComponent: Bool = false

    /// Optional label for Custom Dial entries or Cheat Meal grouping.
    var label: String?

    /// Optional emoji for meal-logged entries (e.g. "🍗").
    var emoji: String?

    /// Groups multiple macro entries that came from the same logged meal into one row.
    var mealGroupId: UUID?

    /// User-written annotation shown below the entry in the log.
    var note: String?

    @Relationship(inverse: \DailyLog.entries)
    var log: DailyLog?

    init(category: PointCategory, delta: Double, timestamp: Date = Date()) {
        self.category = category
        self.delta = delta
        self.timestamp = timestamp
    }
}
