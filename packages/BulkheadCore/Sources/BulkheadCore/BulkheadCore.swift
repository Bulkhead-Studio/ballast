// BulkheadCore — Shared zero-dependency studio primitives (identifiers, Keychain, container paths).
// INVARIANT: Strictly local, Sendable, zero network calls, zero third-party dependencies.
// WHY: Shared across Tare, Ballast, Gram, Messanen, and telegraph-mcp without cross-repo tag churn.

import Foundation

public enum BulkheadVessel: String, CaseIterable, Codable, Sendable {
    case tare
    case ballast
    case gram
    case messanen
    case telegraph

    public var displayName: String {
        switch self {
        case .tare: "Tare"
        case .ballast: "Ballast"
        case .gram: "Gram"
        case .messanen: "Messanen"
        case .telegraph: "Telegraph"
        }
    }
}

public enum BulkheadContainerLayout: Sendable {
    public static let workoutsDirectory = "workouts"
    public static let dailyMetricsDirectory = "daily"
    public static let plannedWorkoutsDirectory = "inbox/planned-workouts"
    public static let gramMealsInboxDirectory = "inbox/gram-meals"
    public static let dietaryEntriesInboxDirectory = "inbox/dietary-entries"
    public static let journalDirectory = "journal"
    public static let configDirectory = "config"
    public static let configFilename = "ballast-config.json"
    public static let gramContextDirectory = "siblings/gram"
    public static let medicationsDirectory = "medications"
    public static let medicationsSnapshotFilename = "snapshot.json"
    public static let syncStateDirectory = "sync"
    public static let syncStatusFilename = "status.json"
    public static let routinesDirectory = "strength/routines"
    public static let strengthLogsDirectory = "strength/logs"
    public static let cloudKitZoneName = "BallastBridgeZone"
    public static let cloudKitPlanRecordType = "PlannedWatchWorkout"
    public static let backgroundRefreshTaskIdentifier = "studio.bulkhead.ballast.refresh"
    public static let schemaVersion = 1

    public static func ubiquityContainerIdentifier(
        bundlePrefix: String = "studio.bulkhead.dev",
        vessel: BulkheadVessel = .ballast
    ) -> String {
        "iCloud.\(bundlePrefix).\(vessel.rawValue)"
    }
}
