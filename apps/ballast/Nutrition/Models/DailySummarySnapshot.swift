import Foundation

/// Immutable snapshot of a single day used inside WeeklySummary.
/// Stored as JSON-encoded Data in the WeeklySummary model.
struct DailySummarySnapshot: Codable, Equatable, Sendable {
    let dateString: String
    let proteinPoints: Double
    let carbPoints: Double
    let fatPoints: Double
    let alcoholPoints: Double
    let cheatPoints: Double
    let estimatedCalories: Double

    /// Whether the day met all three macro targets (within 1 point; protein overage never penalized).
    let metProtein: Bool
    let metCarb: Bool
    let metFat: Bool

    var metAllTargets: Bool { metProtein && metCarb && metFat }
}
