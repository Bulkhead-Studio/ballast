import Foundation
import UserNotifications
import WidgetKit

/// Manages local notification scheduling for daily reminders and weekly summaries.
@MainActor
@Observable
final class NutritionNotifications {
    static let reminderIdentifierPrefix = "gram_reminder_"
    private static let reminderCategoryIdentifier = "GRAM_REMINDER"

    enum PermissionStatus: Equatable, Sendable {
        case notDetermined, authorized, denied
    }

    var permissionStatus: PermissionStatus = .notDetermined

    // MARK: - Permission

    func requestPermission() async {
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            permissionStatus = granted ? .authorized : .denied
        } catch {
            permissionStatus = .denied
        }
    }

    func refreshPermissionStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional: permissionStatus = .authorized
        case .denied: permissionStatus = .denied
        default: permissionStatus = .notDetermined
        }
    }

    // MARK: - Daily reminders

    func scheduleReminders(
        reminders: [ReminderSchedule],
        log: DailyLog?,
        targets: DayTargets
    ) async {
        let center = UNUserNotificationCenter.current()
        await clearReminderRequests(using: center)

        let remindersToSchedule = reminders.filter(\.isEnabled)
        guard !remindersToSchedule.isEmpty else { return }

        for reminder in remindersToSchedule {
            guard NutritionConfig.isEnabled() else { return }
            let content = UNMutableNotificationContent()
            content.title = Self.previewTitle(for: reminder)
            content.body = Self.previewBody(for: reminder, log: log, targets: targets)
            content.sound = .default
            content.categoryIdentifier = Self.reminderCategoryIdentifier

            let trigger = UNCalendarNotificationTrigger(dateMatching: reminder.timeComponents, repeats: true)
            let request = UNNotificationRequest(
                identifier: reminder.notificationIdentifier,
                content: content,
                trigger: trigger
            )

            try? await center.add(request)
        }
    }

    nonisolated static func previewTitle(for reminder: ReminderSchedule) -> String {
        "\(reminder.displayEmoji) \(reminder.displayTitle)"
    }

    nonisolated static func previewBody(
        for reminder: ReminderSchedule,
        log: DailyLog?,
        targets: DayTargets
    ) -> String {
        if let log {
            let remainingP = max(0, targets.protein - log.proteinPoints)
            let remainingC = max(0, targets.carb - log.carbPoints)
            let remainingF = max(0, targets.fat - log.fatPoints)
            let allMet = remainingP == 0 && remainingC == 0 && remainingF == 0

            if allMet {
                return "🎯 Targets already hit. \(macroStatus(from: log))"
            }

            let remainingKcal = Int((remainingP * 200) + (remainingC * 200) + (remainingF * 120))
            var parts: [String] = []
            if remainingP > 0 { parts.append("\(remainingP.pointString)P") }
            if remainingC > 0 { parts.append("\(remainingC.pointString)C") }
            if remainingF > 0 { parts.append("\(remainingF.pointString)F") }
            return "📍 Still left: \(parts.joined(separator: " + ")) (\(remainingKcal.formatted(.number)) kcal to go)"
        }

        return "✍️ Nothing logged yet today. Tap to start."
    }

    private nonisolated static func macroStatus(from log: DailyLog) -> String {
        "\(log.proteinPoints.pointString)P + \(log.carbPoints.pointString)C + \(log.fatPoints.pointString)F"
    }

    static func handleAction(_ identifier: String) {
        let category: String
        switch identifier {
        case "LOG_PROTEIN": category = "protein"
        case "LOG_CARB": category = "carb"
        default: return
        }
        guard NutritionSharedStore.recordWidgetTap(categoryRaw: category) != nil else { return }
        NutritionRuntime.reconcile()
        WidgetCenter.shared.reloadAllTimelines()
    }

    static var reminderCategory: UNNotificationCategory {
        let logProtein = UNNotificationAction(
            identifier: "LOG_PROTEIN",
            title: "+1P Protein",
            options: [.foreground]
        )
        let logCarb = UNNotificationAction(
            identifier: "LOG_CARB",
            title: "+1C Carb",
            options: [.foreground]
        )
        return UNNotificationCategory(
            identifier: Self.reminderCategoryIdentifier,
            actions: [logProtein, logCarb],
            intentIdentifiers: []
        )
    }

    private func clearReminderRequests(using center: UNUserNotificationCenter) async {
        let pendingRequests = await center.pendingNotificationRequests()
        let reminderIdentifiers = pendingRequests
            .map(\.identifier)
            .filter { $0.hasPrefix(Self.reminderIdentifierPrefix) }

        guard !reminderIdentifiers.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: reminderIdentifiers)
    }

    // MARK: - Weekly summary

    func scheduleWeeklySummaryNotification(summary: WeeklySummary) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["gram_weekly_summary"])

        guard NutritionConfig.isEnabled() else { return }
        let content = UNMutableNotificationContent()
        content.title = "Weekly nutrition summary"
        let pct = Int(summary.adherenceScore * 100)
        let stars = String(repeating: "★", count: summary.starRating)
        content.body = "\(stars) \(pct)% adherence — avg \(summary.averageCalories) kcal"
        if let delta = summary.weightTrendDeltaKg {
            let sign = delta >= 0 ? "+" : ""
            content.body += " · Weight trend: \(sign)\(delta.formatted(.number.precision(.fractionLength(1)))) kg"
        }
        content.sound = .default

        var components = DateComponents()
        components.weekday = 2  // Monday
        components.hour = 9
        components.minute = 0

        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(
            identifier: "gram_weekly_summary",
            content: content,
            trigger: trigger
        )
        try? await center.add(request)
    }

    // MARK: - Cancel

    func cancelIfDisabled() async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        guard !NutritionConfig.isEnabled() else { return }
        let identifiers = pending.map(\.identifier).filter {
            $0.hasPrefix(Self.reminderIdentifierPrefix) || $0 == "gram_weekly_summary"
        }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func cancelReminderNotifications() async {
        let center = UNUserNotificationCenter.current()
        await clearReminderRequests(using: center)
    }
}
