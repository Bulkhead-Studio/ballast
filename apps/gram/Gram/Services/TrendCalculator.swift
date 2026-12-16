import Foundation

/// Calculates an exponential moving average (EMA) weight trend over Apple Health samples.
enum TrendCalculator {

    /// Compute EMA trend for an array of WeightSample values (sorted ascending by date).
    static func calculateEMA(entries: [WeightSample], window: Int = 10) -> [WeightSample] {
        guard !entries.isEmpty else { return [] }

        let alpha = 2.0 / (Double(window) + 1.0)
        let sorted = entries.sorted { $0.date < $1.date }

        var result: [WeightSample] = []
        result.reserveCapacity(sorted.count)
        var previousTrend = sorted[0].weightKg

        for var entry in sorted {
            let trend = alpha * entry.weightKg + (1 - alpha) * previousTrend
            previousTrend = trend
            entry.trendWeightKg = trend
            result.append(entry)
        }

        return result
    }

    /// Compute the EMA trend value for a single new weight, given the previous trend.
    static func nextTrend(weight: Double, previousTrend: Double, window: Int = 10) -> Double {
        let alpha = 2.0 / (Double(window) + 1.0)
        return alpha * weight + (1 - alpha) * previousTrend
    }
}
