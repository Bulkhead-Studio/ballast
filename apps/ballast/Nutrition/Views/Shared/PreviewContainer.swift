import SwiftData
import SwiftUI

/// In-memory ModelContainer for Xcode Previews (no duplicate WeightEntry store).
@MainActor
let previewContainer: ModelContainer = {
    let schema = Schema([
        DailyLog.self,
        PointEntry.self,
        ReminderSchedule.self,
        UserGoals.self,
        WeeklySummary.self
    ])
    let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    let container = try! ModelContainer(for: schema, configurations: [config]) // WHY: Xcode Preview-only in-memory SwiftData fixture

    let goals = UserGoals()
    goals.proteinTarget = 7
    goals.carbTarget = 3.5
    goals.fatTarget = 3.5
    goals.targetWeightKg = 79
    container.mainContext.insert(goals)

    let breakfastReminder = ReminderSchedule(title: "Log breakfast", emoji: "🥣", timeSeconds: 28800)
    let lunchReminder = ReminderSchedule(title: "Log lunch", emoji: "🥗", timeSeconds: 46800)
    container.mainContext.insert(breakfastReminder)
    container.mainContext.insert(lunchReminder)

    let calendar = Calendar.current
    let today = calendar.startOfDay(for: .now)

    for dayOffset in stride(from: -119, through: 0, by: 1) {
        guard let date = calendar.date(byAdding: .day, value: dayOffset, to: today) else {
            continue
        }

        let progress = Double(dayOffset + 119)
        let trainingWave = sin(progress / 8.0)
        let weekendWave = cos(progress / 17.0)

        let log = DailyLog(dateString: date.isoDateString)
        log.proteinPoints = max(4, 5.8 + (trainingWave * 0.6))
        log.carbPoints = max(1.5, 3.3 + (weekendWave * 0.55))
        log.fatPoints = max(0.75, 1.9 + (sin(progress / 11.0) * 0.25))
        log.alcoholPoints = dayOffset.isMultiple(of: 12) ? 0.5 : 0
        log.cheatPoints = dayOffset.isMultiple(of: 19) ? 1 : 0
        container.mainContext.insert(log)
    }

    return container
}()

/// In-memory HealthKitService populated with sample body mass readings for Xcode Previews.
@MainActor
let previewHealthKitService: HealthKitService = {
    let service = HealthKitService()
    let calendar = Calendar.current
    let today = calendar.startOfDay(for: .now)
    var samples: [WeightSample] = []

    for dayOffset in stride(from: -119, through: 0, by: 1) {
        guard let date = calendar.date(byAdding: .day, value: dayOffset, to: today) else { continue }
        if dayOffset.isMultiple(of: 2) || dayOffset > -14 {
            let progress = Double(dayOffset + 119)
            let weight = 82.1 - (progress * 0.014) + (sin(progress / 8.0) * 0.14)
            samples.append(
                WeightSample(
                    date: calendar.date(byAdding: .hour, value: 8, to: date) ?? date,
                    weightKg: weight
                )
            )
        }
    }
    service.weightSamples = TrendCalculator.calculateEMA(entries: samples)
    return service
}()
