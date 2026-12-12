// BallastNotificationDelegate — Route each opt-in notification to its feature.
// INVARIANT: A notification action must never enable a disabled feature.
// WHY: The notification centre has one delegate for the entire app.
import Foundation
@preconcurrency import UserNotifications

final class BallastNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let held = notification.request.content.categoryIdentifier == ScaleNotifications.heldWeighInCategoryID
        completion(held ? [.banner] : [])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completion: @escaping () -> Void
    ) {
        let content = response.notification.request.content
        let action = response.actionIdentifier
        if content.categoryIdentifier == "GRAM_REMINDER" {
            nonisolated(unsafe) let finish = completion
            Task { @MainActor in
                NutritionNotifications.handleAction(action)
                finish()
            }
            return
        }
        let key: String
        switch content.categoryIdentifier {
        case ScaleNotifications.heldWeighInCategoryID: key = ScaleNotifications.heldWeighInIDKey
        case ScaleNotifications.syncedWeighInCategoryID where action == ScaleNotifications.undoSyncActionID:
            key = ScaleNotifications.syncedWeighInIDKey
        default: return completion()
        }
        guard let raw = content.userInfo[key] as? String, let id = UUID(uuidString: raw) else {
            return completion()
        }
        nonisolated(unsafe) let finish = completion
        Task { @MainActor in
            defer { finish() }
            guard let engine = ScaleRuntime.shared.engine else { return }
            if key == ScaleNotifications.syncedWeighInIDKey {
                await engine.undoAutoSyncedWeighIn(id: id)
                return
            }
            engine.pruneExpiredHeldWeighIns()
            guard engine.heldWeighIns.contains(where: { $0.id == id }) else { return }
            switch action {
            case ScaleNotifications.approveActionID: await engine.approveHeldWeighIn(id: id)
            case ScaleNotifications.dismissActionID: engine.discardHeldWeighIn(id: id)
            case UNNotificationDefaultActionIdentifier:
                engine.pendingOpenHeldSheet = true
                NotificationCenter.default.post(name: .openScaleReview, object: nil)
            default: break
            }
        }
    }
}
