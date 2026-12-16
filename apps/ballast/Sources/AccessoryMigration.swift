// AccessoryMigration — Retire reminders and finish outstanding scale removals.
// INVARIANT: Tare cannot delete Health samples written by Ballast.
// WHY: The old writer can finish a previously queued undo without claiming a new scale.
import Foundation
import HealthKit
@preconcurrency import UserNotifications

enum AccessoryMigration {
    static func isRetired(_ identifier: String) -> Bool {
        identifier.hasPrefix("gram_reminder_") || identifier == "gram_weekly_summary" ||
        identifier.hasPrefix("ballast.scale.held-") || identifier.hasPrefix("ballast.scale.synced-")
    }

    static func retireNotifications() async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter(isRetired)
        let delivered = await center.deliveredNotifications().map(\.request.identifier).filter(isRetired)
        if !pending.isEmpty { center.removePendingNotificationRequests(withIdentifiers: pending) }
        if !delivered.isEmpty { center.removeDeliveredNotifications(withIdentifiers: delivered) }
    }

    static let pendingKey = "ballast.scale.pendingHealthDeletes.v1"

    static func finishUndo() async throws {
        let ids = UserDefaults.standard.stringArray(forKey: pendingKey) ?? []
        let uuids = Set(ids.compactMap(UUID.init(uuidString:)))
        guard !uuids.isEmpty else { return }
        let predicate = HKQuery.predicateForObjects(with: uuids)
        let health = HKHealthStore()
        for identifier: HKQuantityTypeIdentifier in [.bodyMass, .bodyFatPercentage, .bodyMassIndex, .leanBodyMass, .waistCircumference] {
            _ = try await health.deleteObjects(of: HKQuantityType(identifier), predicate: predicate)
        }
        UserDefaults.standard.removeObject(forKey: pendingKey)
    }
}
