import Foundation

/// Generates WeeklySummary records from DailyLog data and live Apple Health weight samples.
enum WeeklySummaryService {

    static func generateSummary(
        for weekStart: Date,
        logs: [DailyLog],
        goals: UserGoals,
        weights: [WeightSample],
        calendar: Calendar = .current
    ) -> WeeklySummary {
        let startDay = calendar.startOfDay(for: weekStart)
        let summary = WeeklySummary(weekStartDate: isoString(startDay, calendar: calendar))

        var snapshots: [DailySummarySnapshot] = []
        var totalCalories = 0.0
        var daysOnTarget = 0

        for dayOffset in 0..<7 {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: startDay) else { continue }
            let dateStr = isoString(day, calendar: calendar)
            let targets = goals.targetsFor(date: day, calendar: calendar)
            let log = logs.first { $0.dateString == dateStr }

            let p = log?.proteinPoints ?? 0
            let c = log?.carbPoints ?? 0
            let f = log?.fatPoints ?? 0
            let a = log?.alcoholPoints ?? 0
            let x = log?.cheatPoints ?? 0
            let kcal = (p * 200) + (c * 200) + (f * 120) + (a * 200) + (x * 200)

            // Protein: overage is fine (never penalized), underage = miss.
            let metP = p >= targets.protein
            let metC = abs(c - targets.carb) <= 1.0
            let metF = abs(f - targets.fat) <= 1.0

            let snapshot = DailySummarySnapshot(
                dateString: dateStr,
                proteinPoints: p,
                carbPoints: c,
                fatPoints: f,
                alcoholPoints: a,
                cheatPoints: x,
                estimatedCalories: kcal,
                metProtein: metP,
                metCarb: metC,
                metFat: metF
            )
            snapshots.append(snapshot)
            totalCalories += kcal
            if metP && metC && metF { daysOnTarget += 1 }
        }

        summary.days = snapshots
        summary.adherenceScore = Double(daysOnTarget) / 7.0
        summary.averageCalories = Int(totalCalories / 7.0)

        let weekEndExclusive = calendar.date(byAdding: .day, value: 7, to: startDay) ?? startDay
        let weekWeights = weights
            .filter { $0.date >= startDay && $0.date < weekEndExclusive }
            .sorted { $0.date < $1.date }

        summary.weightStartKg = weekWeights.first?.weightKg
        summary.weightEndKg = weekWeights.last?.weightKg
        if let start = weekWeights.first?.trendWeightKg,
           let end = weekWeights.last?.trendWeightKg {
            summary.weightTrendDeltaKg = end - start
        }

        summary.generatedAt = .now
        return summary
    }

    /// Returns the Monday of the most recently completed week.
    static func lastCompletedWeekStart(now: Date = .now, calendar: Calendar = .current) -> Date? {
        let today = calendar.startOfDay(for: now)
        let weekday = calendar.component(.weekday, from: today)
        // weekday: 1=Sun, 2=Mon … 7=Sat -> days back to Monday of previous week
        let daysToLastMonday = weekday == 1 ? 13 : (weekday - 2) + 7
        return calendar.date(byAdding: .day, value: -daysToLastMonday, to: today)
    }

    static func needsGeneration(existing summaries: [WeeklySummary], now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard let lastMonday = lastCompletedWeekStart(now: now, calendar: calendar) else { return false }
        let key = isoString(lastMonday, calendar: calendar)
        return !summaries.contains { $0.weekStartDate == key }
    }

    static func isoString(_ date: Date, calendar: Calendar = .current) -> String {
        date.isoDateString(calendar: calendar)
    }
}
