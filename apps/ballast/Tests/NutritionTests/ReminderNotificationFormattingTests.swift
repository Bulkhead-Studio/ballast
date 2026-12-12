import Testing
@testable import Ballast

@Suite("Reminder Notification Formatting")
struct ReminderNotificationFormattingTests {

    @Test("Preview title uses emoji and custom title")
    func previewTitleUsesEmojiAndTitle() {
        let reminder = ReminderSchedule(title: "Log lunch", emoji: "🥗", timeSeconds: 46800, isEnabled: true)
        #expect(NutritionNotifications.previewTitle(for: reminder) == "🥗 Log lunch")
    }

    @Test("Preview body shows empty-state copy")
    func previewBodyEmptyState() {
        let reminder = ReminderSchedule(title: "Log breakfast", emoji: "🥣", timeSeconds: 28800, isEnabled: true)
        let body = NutritionNotifications.previewBody(
            for: reminder,
            log: nil,
            targets: DayTargets(protein: 7, carb: 3.5, fat: 3.5)
        )
        #expect(body == "✍️ Nothing logged yet today. Tap to start.")
    }

    @Test("Preview body shows remaining points")
    func previewBodyRemainingPoints() {
        let reminder = ReminderSchedule(title: "Log dinner", emoji: "🍽️", timeSeconds: 68400, isEnabled: true)
        let log = DailyLog(dateString: "2026-04-01")
        log.proteinPoints = 5
        log.carbPoints = 2
        log.fatPoints = 2.5

        let body = NutritionNotifications.previewBody(
            for: reminder,
            log: log,
            targets: DayTargets(protein: 7, carb: 3.5, fat: 3.5)
        )
        // 2P (400) + 1.5C (300) + 1F (120) = 820 kcal
        #expect(body == "📍 Still left: 2P + 1.5C + 1F (820 kcal to go)")
    }

    @Test("Preview body celebrates completed targets")
    func previewBodyCompletedTargets() {
        let reminder = ReminderSchedule(title: "Log dinner", emoji: "🍽️", timeSeconds: 68400, isEnabled: true)
        let log = DailyLog(dateString: "2026-04-01")
        log.proteinPoints = 7
        log.carbPoints = 3.5
        log.fatPoints = 3.5

        let body = NutritionNotifications.previewBody(
            for: reminder,
            log: log,
            targets: DayTargets(protein: 7, carb: 3.5, fat: 3.5)
        )
        #expect(body == "🎯 Targets already hit. 7P + 3.5C + 3.5F")
    }
}
