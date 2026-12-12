import Foundation
import SwiftData

private let reminderNotificationIdentifierPrefix = "gram_reminder_"

@Model
final class ReminderSchedule {
    var id: UUID = UUID()
    var title: String = "Log meal"
    var emoji: String = "⏰"
    var timeSeconds: Int = 72000  // 20:00
    var isEnabled: Bool = false
    var createdAt: Date = Date()

    init(
        title: String,
        emoji: String = "⏰",
        timeSeconds: Int = 72000,
        isEnabled: Bool = false
    ) {
        self.title = title
        self.emoji = emoji
        self.timeSeconds = timeSeconds
        self.isEnabled = isEnabled
    }

    var displayTitle: String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedTitle.isEmpty ? "Log meal" : trimmedTitle
    }

    var displayEmoji: String {
        let trimmedEmoji = emoji.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedEmoji.isEmpty ? "⏰" : trimmedEmoji
    }

    var notificationIdentifier: String {
        "\(reminderNotificationIdentifierPrefix)\(id.uuidString)"
    }

    var timeComponents: DateComponents {
        let hours = timeSeconds / 3600
        let minutes = (timeSeconds % 3600) / 60
        return DateComponents(hour: hours, minute: minutes)
    }
}
