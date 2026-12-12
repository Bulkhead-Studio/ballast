// BallastConfig — Synced agentic configuration, opt-in scopes, AI mode, Option B raw-macro inbox,
// and read-only Gram sibling context schema.
// INVARIANT: All types are pure Codable Sendable value types; inbox/dietary-entries/ is strictly
// isolated from Gram's inbox/gram-meals/ so two vessels never ingest the same inbox directory.
// WHY: Lets SwiftUI, AppIntents, FoundationModels, and telegraph-mcp read/update every Ballast setting.

import Foundation
import BulkheadCore
#if canImport(HealthKit)
import HealthKit
#endif

// MARK: - AI Mode & Opt-In Scopes

public enum BallastAIMode: String, Codable, CaseIterable, Equatable, Sendable {
    case off
    case onDeviceOnly
    case applePrivateCloudCompute

    public var displayName: String {
        switch self {
        case .off: "Off"
        case .onDeviceOnly: "On-Device Only"
        case .applePrivateCloudCompute: "Apple Private Cloud Compute"
        }
    }
}

public struct BallastScopes: Codable, Equatable, Sendable {
    public var journal: Bool
    public var strength: Bool
    public var telegraphMCP: Bool
    public var privateWebhooks: Bool
    public var rawMacroMCPWrite: Bool
    public var healthspan: Bool

    public init(
        journal: Bool = true,
        strength: Bool = false,
        telegraphMCP: Bool = true,
        privateWebhooks: Bool = false,
        rawMacroMCPWrite: Bool = false,
        healthspan: Bool = true
    ) {
        self.journal = journal
        self.strength = strength
        self.telegraphMCP = telegraphMCP
        self.privateWebhooks = privateWebhooks
        self.rawMacroMCPWrite = rawMacroMCPWrite
        self.healthspan = healthspan
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        journal = try c.decodeIfPresent(Bool.self, forKey: .journal) ?? true
        strength = try c.decodeIfPresent(Bool.self, forKey: .strength) ?? false
        telegraphMCP = try c.decodeIfPresent(Bool.self, forKey: .telegraphMCP) ?? true
        privateWebhooks = try c.decodeIfPresent(Bool.self, forKey: .privateWebhooks) ?? false
        rawMacroMCPWrite = try c.decodeIfPresent(Bool.self, forKey: .rawMacroMCPWrite) ?? false
        healthspan = try c.decodeIfPresent(Bool.self, forKey: .healthspan) ?? true
    }
}

public struct BallastConfig: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public var scopes: BallastScopes
    public var aiMode: BallastAIMode
    public var sleepGoalHours: Double
    public var maxHeartRateBPM: Double?
    public var preferredSleepSource: String?
    public var bodyOutlierDiscovery: Bool
    public var vitalsOutlierDiscovery: Bool
    public var allowRawMacroWriteAlongsideGram: Bool
    public var updatedAt: Date

    public init(
        schemaVersion: Int = BulkheadContainerLayout.schemaVersion,
        scopes: BallastScopes = BallastScopes(),
        aiMode: BallastAIMode = .off,
        sleepGoalHours: Double = 7.5,
        maxHeartRateBPM: Double? = nil,
        preferredSleepSource: String? = nil,
        bodyOutlierDiscovery: Bool = false,
        vitalsOutlierDiscovery: Bool = false,
        allowRawMacroWriteAlongsideGram: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.scopes = scopes
        self.aiMode = aiMode
        self.sleepGoalHours = max(4.0, min(12.0, sleepGoalHours))
        self.maxHeartRateBPM = maxHeartRateBPM.map { max(130.0, min(225.0, $0)) }
        self.preferredSleepSource = preferredSleepSource
        self.bodyOutlierDiscovery = bodyOutlierDiscovery
        self.vitalsOutlierDiscovery = vitalsOutlierDiscovery
        self.allowRawMacroWriteAlongsideGram = allowRawMacroWriteAlongsideGram
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? BulkheadContainerLayout.schemaVersion
        scopes = try c.decodeIfPresent(BallastScopes.self, forKey: .scopes) ?? BallastScopes()
        aiMode = try c.decodeIfPresent(BallastAIMode.self, forKey: .aiMode) ?? .off
        sleepGoalHours = max(4.0, min(12.0, try c.decodeIfPresent(Double.self, forKey: .sleepGoalHours) ?? 7.5))
        maxHeartRateBPM = (try c.decodeIfPresent(Double.self, forKey: .maxHeartRateBPM)).map { max(130.0, min(225.0, $0)) }
        preferredSleepSource = try c.decodeIfPresent(String.self, forKey: .preferredSleepSource)
        bodyOutlierDiscovery = try c.decodeIfPresent(Bool.self, forKey: .bodyOutlierDiscovery) ?? false
        vitalsOutlierDiscovery = try c.decodeIfPresent(Bool.self, forKey: .vitalsOutlierDiscovery) ?? false
        allowRawMacroWriteAlongsideGram = try c.decodeIfPresent(Bool.self, forKey: .allowRawMacroWriteAlongsideGram) ?? false
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public func applying(_ patch: BallastConfigPatch, now: Date = Date()) -> BallastConfig {
        var next = self
        if let v = patch.journalScope { next.scopes.journal = v }
        if let v = patch.strengthScope { next.scopes.strength = v }
        if let v = patch.telegraphMCPScope { next.scopes.telegraphMCP = v }
        if let v = patch.privateWebhooksScope { next.scopes.privateWebhooks = v }
        if let v = patch.rawMacroMCPWriteScope { next.scopes.rawMacroMCPWrite = v }
        if let v = patch.healthspanScope { next.scopes.healthspan = v }
        if let v = patch.aiMode { next.aiMode = v }
        if let v = patch.sleepGoalHours { next.sleepGoalHours = max(4.0, min(12.0, v)) }
        if let v = patch.maxHeartRateBPM { next.maxHeartRateBPM = max(130.0, min(225.0, v)) }
        if let v = patch.preferredSleepSource {
            let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
            next.preferredSleepSource = trimmed.isEmpty ? nil : trimmed
        }
        if let v = patch.bodyOutlierDiscovery { next.bodyOutlierDiscovery = v }
        if let v = patch.vitalsOutlierDiscovery { next.vitalsOutlierDiscovery = v }
        if let v = patch.allowRawMacroWriteAlongsideGram { next.allowRawMacroWriteAlongsideGram = v }
        next.updatedAt = now
        return next
    }
}

public struct BallastConfigPatch: Codable, Equatable, Sendable {
    public var journalScope: Bool?
    public var strengthScope: Bool?
    public var telegraphMCPScope: Bool?
    public var privateWebhooksScope: Bool?
    public var rawMacroMCPWriteScope: Bool?
    public var healthspanScope: Bool?
    public var aiMode: BallastAIMode?
    public var sleepGoalHours: Double?
    public var maxHeartRateBPM: Double?
    public var preferredSleepSource: String?
    public var bodyOutlierDiscovery: Bool?
    public var vitalsOutlierDiscovery: Bool?
    public var allowRawMacroWriteAlongsideGram: Bool?

    public init(
        journalScope: Bool? = nil,
        strengthScope: Bool? = nil,
        telegraphMCPScope: Bool? = nil,
        privateWebhooksScope: Bool? = nil,
        rawMacroMCPWriteScope: Bool? = nil,
        healthspanScope: Bool? = nil,
        aiMode: BallastAIMode? = nil,
        sleepGoalHours: Double? = nil,
        maxHeartRateBPM: Double? = nil,
        preferredSleepSource: String? = nil,
        bodyOutlierDiscovery: Bool? = nil,
        vitalsOutlierDiscovery: Bool? = nil,
        allowRawMacroWriteAlongsideGram: Bool? = nil
    ) {
        self.journalScope = journalScope
        self.strengthScope = strengthScope
        self.telegraphMCPScope = telegraphMCPScope
        self.privateWebhooksScope = privateWebhooksScope
        self.rawMacroMCPWriteScope = rawMacroMCPWriteScope
        self.healthspanScope = healthspanScope
        self.aiMode = aiMode
        self.sleepGoalHours = sleepGoalHours
        self.maxHeartRateBPM = maxHeartRateBPM
        self.preferredSleepSource = preferredSleepSource
        self.bodyOutlierDiscovery = bodyOutlierDiscovery
        self.vitalsOutlierDiscovery = vitalsOutlierDiscovery
        self.allowRawMacroWriteAlongsideGram = allowRawMacroWriteAlongsideGram
    }
}

// MARK: - Read-Only Gram Sibling Context (Optional Journal Enrichment, Zero Dual Writers)

public struct GramSiblingDailyContext: Codable, Equatable, Identifiable, Sendable {
    public var id: String { day }
    public let day: String
    public let alcoholPoints: Double
    public let cheatPoints: Double
    public let mealCount: Int
    public let lastMealTimestamp: Date?
    public let updatedAt: Date

    public init(
        day: String,
        alcoholPoints: Double = 0,
        cheatPoints: Double = 0,
        mealCount: Int = 0,
        lastMealTimestamp: Date? = nil,
        updatedAt: Date = Date()
    ) {
        self.day = day
        self.alcoholPoints = alcoholPoints
        self.cheatPoints = cheatPoints
        self.mealCount = mealCount
        self.lastMealTimestamp = lastMealTimestamp
        self.updatedAt = updatedAt
    }
}

// MARK: - Option B: Raw-Macro Dietary Entries (Agent -> inbox/dietary-entries/ -> Ballast -> Apple Health Dietary*)

public enum PlannedDietaryEntryStatus: String, Codable, Equatable, Sendable {
    case pending
    case ingested
    case cancelled
    case removed
}

public struct PlannedDietaryEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let delegation: TelegraphDelegation?
    public let dateString: String
    public let label: String
    public let energyKcal: Double?
    public let proteinGrams: Double?
    public let carbohydratesGrams: Double?
    public let fatGrams: Double?
    public let fiberGrams: Double?
    public let waterMilliliters: Double?
    public let loggedAt: Date?
    public let note: String?
    public let status: PlannedDietaryEntryStatus
    public let syncVersion: Int
    public let createdAt: Date?
    public let updatedAt: Date?

    public init(
        id: UUID = UUID(),
        delegation: TelegraphDelegation? = nil,
        dateString: String,
        label: String,
        energyKcal: Double? = nil,
        proteinGrams: Double? = nil,
        carbohydratesGrams: Double? = nil,
        fatGrams: Double? = nil,
        fiberGrams: Double? = nil,
        waterMilliliters: Double? = nil,
        loggedAt: Date? = nil,
        note: String? = nil,
        status: PlannedDietaryEntryStatus = .pending,
        syncVersion: Int = 1,
        createdAt: Date? = nil,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.delegation = delegation
        self.dateString = dateString
        self.label = label
        self.energyKcal = energyKcal
        self.proteinGrams = proteinGrams
        self.carbohydratesGrams = carbohydratesGrams
        self.fatGrams = fatGrams
        self.fiberGrams = fiberGrams
        self.waterMilliliters = waterMilliliters
        self.loggedAt = loggedAt
        self.note = note
        self.status = status
        self.syncVersion = max(1, syncVersion)
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        delegation = try c.decodeIfPresent(TelegraphDelegation.self, forKey: .delegation)
        dateString = try c.decode(String.self, forKey: .dateString)
        label = try c.decode(String.self, forKey: .label)
        energyKcal = try c.decodeIfPresent(Double.self, forKey: .energyKcal)
        proteinGrams = try c.decodeIfPresent(Double.self, forKey: .proteinGrams)
        carbohydratesGrams = try c.decodeIfPresent(Double.self, forKey: .carbohydratesGrams)
        fatGrams = try c.decodeIfPresent(Double.self, forKey: .fatGrams)
        fiberGrams = try c.decodeIfPresent(Double.self, forKey: .fiberGrams)
        waterMilliliters = try c.decodeIfPresent(Double.self, forKey: .waterMilliliters)
        loggedAt = try c.decodeIfPresent(Date.self, forKey: .loggedAt)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        status = try c.decodeIfPresent(PlannedDietaryEntryStatus.self, forKey: .status) ?? .pending
        syncVersion = max(1, try c.decodeIfPresent(Int.self, forKey: .syncVersion) ?? 1)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
    }

    /// Keep only identity and terminal state so a delayed retry cannot restore a cancelled item.
    public var removalReceipt: Self {
        Self(id: id, delegation: delegation, dateString: "", label: "", status: .removed)
    }

    public func withStatus(_ newStatus: PlannedDietaryEntryStatus, updatedAt: Date = Date()) -> PlannedDietaryEntry {
        PlannedDietaryEntry(
            id: id,
            delegation: delegation,
            dateString: dateString,
            label: label,
            energyKcal: energyKcal,
            proteinGrams: proteinGrams,
            carbohydratesGrams: carbohydratesGrams,
            fatGrams: fatGrams,
            fiberGrams: fiberGrams,
            waterMilliliters: waterMilliliters,
            loggedAt: loggedAt,
            note: note,
            status: newStatus,
            syncVersion: syncVersion + 1,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    /// Stable HealthKit sync identifier per metric so updates replace idempotently without duplicates.
    public func healthKitSyncIdentifier(metric: String) -> String {
        "ballast.dietary.\(id.uuidString.lowercased()).\(metric)"
    }
}

public enum DietaryEntryValidationError: Error, LocalizedError, Equatable, Sendable {
    case invalidDateString(String)
    case emptyLabel
    case negativeValue(String)
    case exceedsUpperBound(String, Double)
    case noPositiveValues

    public var errorDescription: String? {
        switch self {
        case .invalidDateString(let raw):
            "Invalid dateString '\(raw)' (expected YYYY-MM-DD calendar date)"
        case .emptyLabel:
            "Dietary entry label must not be empty"
        case .negativeValue(let field):
            "Field '\(field)' must be a finite non-negative number"
        case .exceedsUpperBound(let field, let max):
            "Field '\(field)' exceeds upper bound (\(max))"
        case .noPositiveValues:
            "Dietary entry must include at least one positive kcal, macro, fiber, or water value"
        }
    }
}

public enum DietaryEntryValidator: Sendable {
    public static let maxEnergyKcal: Double = 10_000.0
    public static let maxMacroGrams: Double = 1_000.0
    public static let maxFiberGrams: Double = 200.0
    public static let maxWaterMilliliters: Double = 10_000.0

    public static func validate(_ entry: PlannedDietaryEntry) throws {
        guard GramMealValidator.isValidDayString(entry.dateString) else {
            throw DietaryEntryValidationError.invalidDateString(entry.dateString)
        }
        guard !entry.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DietaryEntryValidationError.emptyLabel
        }

        let bounds: [(String, Double?, Double)] = [
            ("energy_kcal", entry.energyKcal, maxEnergyKcal),
            ("protein_grams", entry.proteinGrams, maxMacroGrams),
            ("carbohydrates_grams", entry.carbohydratesGrams, maxMacroGrams),
            ("fat_grams", entry.fatGrams, maxMacroGrams),
            ("fiber_grams", entry.fiberGrams, maxFiberGrams),
            ("water_milliliters", entry.waterMilliliters, maxWaterMilliliters)
        ]

        var hasPositive = false
        for (name, optionalVal, limit) in bounds {
            guard let val = optionalVal else { continue }
            guard val.isFinite, val >= 0 else {
                throw DietaryEntryValidationError.negativeValue(name)
            }
            guard val <= limit else {
                throw DietaryEntryValidationError.exceedsUpperBound(name, limit)
            }
            if val > 0 { hasPositive = true }
        }

        guard hasPositive else {
            throw DietaryEntryValidationError.noPositiveValues
        }
    }
}

// MARK: - Option B HealthKit Writer Seam (Guarded Against Double-Writing Alongside Gram)

public struct DietaryInboxSyncReport: Equatable, Sendable {
    public let ingestedIDs: [UUID]
    public let skippedBecauseGramInstalledIDs: [UUID]
    public let cancelledIDs: [UUID]
    public let failedIDs: [UUID: String]

    public init(
        ingestedIDs: [UUID] = [],
        skippedBecauseGramInstalledIDs: [UUID] = [],
        cancelledIDs: [UUID] = [],
        failedIDs: [UUID: String] = [:]
    ) {
        self.ingestedIDs = ingestedIDs
        self.skippedBecauseGramInstalledIDs = skippedBecauseGramInstalledIDs
        self.cancelledIDs = cancelledIDs
        self.failedIDs = failedIDs
    }
}

public protocol DietaryHealthKitWriting: Sendable {
    func saveDietaryEntry(_ entry: PlannedDietaryEntry) async throws
}

#if canImport(HealthKit)
public final class LiveDietaryHealthKitWriter: DietaryHealthKitWriting, @unchecked Sendable {
    private let store: HKHealthStore

    public init(store: HKHealthStore = HKHealthStore()) {
        self.store = store
    }

    public func saveDietaryEntry(_ entry: PlannedDietaryEntry) async throws {
        guard HKHealthStore.isHealthDataAvailable() else {
            throw HealthSyncError.healthKitUnavailable
        }
        let timestamp = entry.loggedAt
            ?? BulkheadHealthCodec.date(fromDayString: entry.dateString)?.addingTimeInterval(12 * 3600)
            ?? Date()

        let pairs: [(HealthMetricKind, Double?, String)] = [
            (.dietaryEnergy, entry.energyKcal, "kcal"),
            (.dietaryProtein, entry.proteinGrams, "protein"),
            (.dietaryCarbohydrates, entry.carbohydratesGrams, "carbs"),
            (.dietaryFatTotal, entry.fatGrams, "fat"),
            (.dietaryFiber, entry.fiberGrams, "fiber"),
            (.dietaryWater, entry.waterMilliliters, "water")
        ]

        var samples: [HKQuantitySample] = []
        for (metric, value, key) in pairs {
            guard let value, value > 0, let qt = metric.quantityType else { continue }
            let quantity = HKQuantity(unit: metric.unit, doubleValue: value)
            let metadata: [String: Any] = [
                HKMetadataKeySyncIdentifier: entry.healthKitSyncIdentifier(metric: key),
                HKMetadataKeySyncVersion: entry.syncVersion,
                HKMetadataKeyExternalUUID: entry.id.uuidString,
                HKMetadataKeyFoodType: entry.label
            ]
            samples.append(HKQuantitySample(type: qt, quantity: quantity, start: timestamp, end: timestamp, metadata: metadata))
        }

        guard !samples.isEmpty else { return }
        try await store.save(samples)
    }
}
#endif

public actor DietaryInboxProcessor {
    private let store: any HealthContainerStore
    private let writer: any DietaryHealthKitWriting

    public init(store: any HealthContainerStore, writer: any DietaryHealthKitWriting) {
        self.store = store
        self.writer = writer
    }

    /// Drains `inbox/dietary-entries/` ONLY when `config.scopes.rawMacroMCPWrite` is enabled.
    /// Guard: if `gramInstalled` is true and `allowRawMacroWriteAlongsideGram` is false, pending
    /// entries are safely skipped (not dropped) so Gram and Ballast never double-write macros.
    public func processInbox(
        gramInstalled: Bool,
        now: Date = Date()
    ) async throws -> DietaryInboxSyncReport {
        let config = (try? store.loadConfig()) ?? BallastConfig()
        let entries = try store.loadDietaryEntries(status: nil)

        var ingestedIDs: [UUID] = []
        var skippedIDs: [UUID] = []
        var cancelledIDs: [UUID] = []
        var failedIDs: [UUID: String] = [:]

        for entry in entries {
            if let delegation = entry.delegation, !delegation.isCurrent(in: store, for: .nutritionWrite) { continue }
            switch entry.status {
            case .cancelled:
                do {
                    if entry.delegation != nil {
                        try store.saveDietaryEntry(entry.removalReceipt)
                    } else {
                        try store.deleteDietaryEntry(id: entry.id)
                    }
                    cancelledIDs.append(entry.id)
                } catch {
                    failedIDs[entry.id] = error.localizedDescription
                }

            case .pending:
                guard config.scopes.rawMacroMCPWrite else { continue }
                if gramInstalled && !config.allowRawMacroWriteAlongsideGram {
                    skippedIDs.append(entry.id)
                    continue
                }
                do {
                    try DietaryEntryValidator.validate(entry)
                    try await writer.saveDietaryEntry(entry)
                    try store.saveDietaryEntry(entry.withStatus(.ingested, updatedAt: now))
                    ingestedIDs.append(entry.id)
                } catch {
                    failedIDs[entry.id] = error.localizedDescription
                }

            case .ingested, .removed:
                continue
            }
        }

        return DietaryInboxSyncReport(
            ingestedIDs: ingestedIDs,
            skippedBecauseGramInstalledIDs: skippedIDs,
            cancelledIDs: cancelledIDs,
            failedIDs: failedIDs
        )
    }
}
