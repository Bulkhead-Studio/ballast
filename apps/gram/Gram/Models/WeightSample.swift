// WeightSample — Pure in-memory body mass sample read directly from Apple Health.
// INVARIANT: Never persisted in SwiftData; Apple Health (written by scales) is the sole SoT.
// WHY: Eliminates duplicate weight storage and keeps Progress trends 100% live from HealthKit.

import Foundation

struct WeightSample: Identifiable, Equatable, Sendable {
    let id: UUID
    let date: Date
    let weightKg: Double
    var trendWeightKg: Double?

    init(
        id: UUID = UUID(),
        date: Date,
        weightKg: Double,
        trendWeightKg: Double? = nil
    ) {
        self.id = id
        self.date = date
        self.weightKg = weightKg
        self.trendWeightKg = trendWeightKg
    }
}
