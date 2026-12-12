// CloudKitPushCoordinator — Private CloudKit silent push seam waking iPhone on agent-written plans.
// INVARIANT: Uses CKDatabaseSubscription on privateCloudDatabase with content-available silent push;
// degrades cleanly to BGAppRefreshTask + foreground inbox scan when iCloud/CloudKit is unavailable.
// WHY: Lets Mac telegraph-mcp wake Ballast on iPhone to push WorkoutKit plans to Apple Watch with 0% idle polling.

import Foundation
import BulkheadCore
#if canImport(CloudKit)
import CloudKit
#endif

public enum CloudKitSubscriptionState: String, Codable, Equatable, Sendable {
    case active
    case unavailableNoAccount
    case disabled
    case failed
}

public struct CloudKitPushResult: Equatable, Sendable {
    public let state: CloudKitSubscriptionState
    public let detail: String

    public init(state: CloudKitSubscriptionState, detail: String) {
        self.state = state
        self.detail = detail
    }
}

public protocol CloudKitPushCoordinating: Sendable {
    func ensurePrivateSubscription() async -> CloudKitPushResult
    func publishPlanNudge(planID: UUID, scheduledFor: Date) async throws
    func isBallastPlanNotification(userInfo: [AnyHashable: Any]) -> Bool
}

public struct NoopCloudKitPushCoordinator: CloudKitPushCoordinating {
    public init() {}

    public func ensurePrivateSubscription() async -> CloudKitPushResult {
        CloudKitPushResult(state: .disabled, detail: "CloudKit push disabled")
    }

    public func publishPlanNudge(planID: UUID, scheduledFor: Date) async throws {}

    public func isBallastPlanNotification(userInfo: [AnyHashable: Any]) -> Bool {
        false
    }
}

#if canImport(CloudKit)
public final class LiveCloudKitPushCoordinator: CloudKitPushCoordinating, @unchecked Sendable {
    public static let subscriptionID = "ballast-private-planned-workouts-v1"

    private let containerIdentifier: String?

    public init(containerIdentifier: String? = nil) {
        self.containerIdentifier = containerIdentifier
    }

    private func container() -> CKContainer {
        if let containerIdentifier, !containerIdentifier.isEmpty {
            return CKContainer(identifier: containerIdentifier)
        }
        return CKContainer.default()
    }

    public func ensurePrivateSubscription() async -> CloudKitPushResult {
        let ckContainer = container()
        do {
            let status = try await ckContainer.accountStatus()
            guard status == .available else {
                return CloudKitPushResult(
                    state: .unavailableNoAccount,
                    detail: "iCloud account unavailable (BGAppRefresh + app-open fallback active)"
                )
            }

            let db = ckContainer.privateCloudDatabase
            let subscription = CKDatabaseSubscription(subscriptionID: Self.subscriptionID)
            subscription.recordType = BulkheadContainerLayout.cloudKitPlanRecordType

            let notificationInfo = CKSubscription.NotificationInfo()
            notificationInfo.shouldSendContentAvailable = true
            subscription.notificationInfo = notificationInfo

            _ = try await db.save(subscription)
            return CloudKitPushResult(
                state: .active,
                detail: "Private CloudKit silent push subscription active"
            )
        } catch {
            return CloudKitPushResult(
                state: .failed,
                detail: "CloudKit fallback active: \(error.localizedDescription)"
            )
        }
    }

    /// Writes a lightweight Private CloudKit nudge record so the user's iPhone receives a
    /// silent push and checks for pending programme changes.
    public func publishPlanNudge(planID: UUID, scheduledFor: Date) async throws {
        let ckContainer = container()
        let status = try await ckContainer.accountStatus()
        guard status == .available else { return }

        let zoneID = CKRecordZone.ID(
            zoneName: BulkheadContainerLayout.cloudKitZoneName,
            ownerName: CKCurrentUserDefaultName
        )
        let db = ckContainer.privateCloudDatabase
        _ = try? await db.save(CKRecordZone(zoneID: zoneID))

        let recordID = CKRecord.ID(recordName: planID.uuidString.lowercased(), zoneID: zoneID)
        let record = CKRecord(recordType: BulkheadContainerLayout.cloudKitPlanRecordType, recordID: recordID)
        record["planID"] = planID.uuidString.lowercased() as CKRecordValue
        record["scheduledFor"] = scheduledFor as CKRecordValue
        record["updatedAt"] = Date() as CKRecordValue
        _ = try await db.save(record)
    }

    public func isBallastPlanNotification(userInfo: [AnyHashable: Any]) -> Bool {
        guard let notification = CKNotification(fromRemoteNotificationDictionary: userInfo) else {
            return false
        }
        return notification.subscriptionID == Self.subscriptionID || notification.notificationType == .database
    }
}
#endif
