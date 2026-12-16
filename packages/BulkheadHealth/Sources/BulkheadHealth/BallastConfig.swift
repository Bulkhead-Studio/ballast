// BallastConfig — Synced preferences, opt-in scopes and read-only points context.
// INVARIANT: Configuration and patches are Codable, Sendable value types.
// WHY: SwiftUI, AppIntents and Ballast MCP share the same settings and defaults.

import Foundation
import BulkheadCore

// MARK: - AI Mode & Opt-In Scopes

public enum BallastAIMode: String, Codable, CaseIterable, Equatable, Sendable {
    case off
    case chatGPT
    case onDeviceOnly
    case applePrivateCloudCompute

    public var displayName: String {
        switch self {
        case .off: "Off"
        case .chatGPT: "ChatGPT"
        case .onDeviceOnly: "On-Device Only"
        case .applePrivateCloudCompute: "Apple Private Cloud Compute"
        }
    }
}

public struct BallastScopes: Codable, Equatable, Sendable {
    public var journal: Bool
    public var strength: Bool
    public var ballastMCP: Bool
    public var macHealthBridge: Bool
    public var privateWebhooks: Bool
    public var requireAgentApproval: Bool
    public var openMCPAccess: Bool

    public init(
        journal: Bool = true,
        strength: Bool = false,
        ballastMCP: Bool = false,
        macHealthBridge: Bool = false,
        privateWebhooks: Bool = false,
        requireAgentApproval: Bool = false,
        openMCPAccess: Bool = false
    ) {
        self.journal = journal
        self.strength = strength
        self.ballastMCP = ballastMCP
        self.macHealthBridge = macHealthBridge
        self.privateWebhooks = privateWebhooks
        self.requireAgentApproval = requireAgentApproval
        self.openMCPAccess = openMCPAccess
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        journal = try c.decodeIfPresent(Bool.self, forKey: .journal) ?? true
        strength = try c.decodeIfPresent(Bool.self, forKey: .strength) ?? false
        ballastMCP = try c.decodeIfPresent(Bool.self, forKey: .ballastMCP) ?? false
        macHealthBridge = try c.decodeIfPresent(Bool.self, forKey: .macHealthBridge) ?? false
        privateWebhooks = try c.decodeIfPresent(Bool.self, forKey: .privateWebhooks) ?? false
        requireAgentApproval = try c.decodeIfPresent(Bool.self, forKey: .requireAgentApproval) ?? false
        openMCPAccess = try c.decodeIfPresent(Bool.self, forKey: .openMCPAccess) ?? false
    }
}

public struct BallastConfig: Codable, Equatable, Sendable {
    // WHY: iCloud may deliver the original calendar after we publish the new source selection.
    // Finish exactly once so an obsolete, unprepared copy cannot restore revoked permissions.
    private enum GrantMigration: Codable, Equatable, Sendable {
        case pending(BallastFeatures)
        case complete
    }
    private var grantMigration: GrantMigration?

    var priorGrantFeatures: BallastFeatures? {
        switch grantMigration {
        case .pending(let prior): return prior
        case .complete: return nil
        case nil:
            guard features != .bridge else { return nil }
            // Without a source selection, only an explicit preferences grant can survive.
            return features ?? BallastFeatures(recovery: false, strength: false, running: false)
        }
    }

    public let schemaVersion: Int
    public var scopes: BallastScopes
    public var aiMode: BallastAIMode
    public var features: BallastFeatures?
    public var watchDeliveryEnabled: Bool?
    // Fallback for reserve-based estimates only. Apple's highest workout zone has no upper bound.
    public static let defaultHeartRateCeiling = 190.0
    public var sleepGoalHours: Double
    public var maxHeartRateBPM: Double?
    public var preferredSleepSource: String?
    public var bodyOutlierDiscovery: Bool
    public var vitalsOutlierDiscovery: Bool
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
        updatedAt: Date = Date(),
        watchDeliveryEnabled: Bool? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.scopes = scopes
        self.aiMode = aiMode
        self.sleepGoalHours = max(4.0, min(12.0, sleepGoalHours))
        self.maxHeartRateBPM = maxHeartRateBPM.map { max(130.0, min(225.0, $0)) }
        self.preferredSleepSource = preferredSleepSource
        self.bodyOutlierDiscovery = bodyOutlierDiscovery
        self.vitalsOutlierDiscovery = vitalsOutlierDiscovery
        self.updatedAt = updatedAt
        self.watchDeliveryEnabled = watchDeliveryEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? BulkheadContainerLayout.schemaVersion
        scopes = try c.decodeIfPresent(BallastScopes.self, forKey: .scopes) ?? BallastScopes()
        features = try c.decodeIfPresent(BallastFeatures.self, forKey: .features)
        grantMigration = try c.decodeIfPresent(GrantMigration.self, forKey: .grantMigration)
        watchDeliveryEnabled = try c.decodeIfPresent(Bool.self, forKey: .watchDeliveryEnabled)
        aiMode = try c.decodeIfPresent(BallastAIMode.self, forKey: .aiMode) ?? .off
        sleepGoalHours = max(4.0, min(12.0, try c.decodeIfPresent(Double.self, forKey: .sleepGoalHours) ?? 7.5))
        maxHeartRateBPM = (try c.decodeIfPresent(Double.self, forKey: .maxHeartRateBPM)).map { max(130.0, min(225.0, $0)) }
        preferredSleepSource = try c.decodeIfPresent(String.self, forKey: .preferredSleepSource)
        bodyOutlierDiscovery = try c.decodeIfPresent(Bool.self, forKey: .bodyOutlierDiscovery) ?? false
        vitalsOutlierDiscovery = try c.decodeIfPresent(Bool.self, forKey: .vitalsOutlierDiscovery) ?? false
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public func applying(_ patch: BallastConfigPatch, now: Date = Date()) -> BallastConfig {
        var next = self
        if let selection = patch.features, selection.active {
            if selection == .bridge, features != .bridge {
                if grantMigration == nil, let priorGrantFeatures {
                    next.grantMigration = .pending(priorGrantFeatures)
                }
                if features?.running == false { next.watchDeliveryEnabled = false }
            }
            next.features = selection
        }
        if patch.finishGrantMigration == true { next.grantMigration = .complete }
        if let v = patch.watchDeliveryEnabled { next.watchDeliveryEnabled = v }
        if let v = patch.journalScope { next.scopes.journal = v }
        if let v = patch.strengthScope { next.scopes.strength = v }
        if let v = patch.ballastMCPScope {
            next.scopes.ballastMCP = v
            if !v {
                next.scopes.macHealthBridge = false
                next.scopes.openMCPAccess = false
            }
        }
        if let v = patch.macHealthBridgeScope { next.scopes.macHealthBridge = v && next.scopes.ballastMCP }
        if let v = patch.privateWebhooksScope { next.scopes.privateWebhooks = v }
        if let v = patch.requireAgentApprovalScope { next.scopes.requireAgentApproval = v }
        if let v = patch.openMCPAccessScope { next.scopes.openMCPAccess = v && next.scopes.ballastMCP }
        if let v = patch.aiMode { next.aiMode = v }
        if let v = patch.sleepGoalHours { next.sleepGoalHours = max(4.0, min(12.0, v)) }
        if patch.resetMaxHeartRate == true { next.maxHeartRateBPM = nil }
        else if let v = patch.maxHeartRateBPM { next.maxHeartRateBPM = max(130.0, min(225.0, v)) }
        if let v = patch.preferredSleepSource {
            let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
            next.preferredSleepSource = trimmed.isEmpty ? nil : trimmed
        }
        if let v = patch.bodyOutlierDiscovery { next.bodyOutlierDiscovery = v }
        if let v = patch.vitalsOutlierDiscovery { next.vitalsOutlierDiscovery = v }
        next.updatedAt = now
        return next
    }
}

public struct BallastConfigPatch: Codable, Equatable, Sendable {
    var finishGrantMigration: Bool?
    public var journalScope: Bool?
    public var strengthScope: Bool?
    public var ballastMCPScope: Bool?
    public var macHealthBridgeScope: Bool?
    public var privateWebhooksScope: Bool?
    public var requireAgentApprovalScope: Bool?
    public var openMCPAccessScope: Bool?
    public var aiMode: BallastAIMode?
    public var features: BallastFeatures?
    public var resetMaxHeartRate: Bool?
    public var sleepGoalHours: Double?
    public var maxHeartRateBPM: Double?
    public var preferredSleepSource: String?
    public var bodyOutlierDiscovery: Bool?
    public var vitalsOutlierDiscovery: Bool?
    public var watchDeliveryEnabled: Bool?

    public init(
        journalScope: Bool? = nil,
        strengthScope: Bool? = nil,
        ballastMCPScope: Bool? = nil,
        macHealthBridgeScope: Bool? = nil,
        privateWebhooksScope: Bool? = nil,
        requireAgentApprovalScope: Bool? = nil,
        openMCPAccessScope: Bool? = nil,
        aiMode: BallastAIMode? = nil,
        features: BallastFeatures? = nil,
        resetMaxHeartRate: Bool? = nil,
        sleepGoalHours: Double? = nil,
        maxHeartRateBPM: Double? = nil,
        preferredSleepSource: String? = nil,
        bodyOutlierDiscovery: Bool? = nil,
        vitalsOutlierDiscovery: Bool? = nil,
        watchDeliveryEnabled: Bool? = nil
    ) {
        self.features = features
        self.journalScope = journalScope
        self.strengthScope = strengthScope
        self.ballastMCPScope = ballastMCPScope
        self.macHealthBridgeScope = macHealthBridgeScope
        self.privateWebhooksScope = privateWebhooksScope
        self.requireAgentApprovalScope = requireAgentApprovalScope
        self.openMCPAccessScope = openMCPAccessScope
        self.aiMode = aiMode
        self.resetMaxHeartRate = resetMaxHeartRate
        self.sleepGoalHours = sleepGoalHours
        self.maxHeartRateBPM = maxHeartRateBPM
        self.preferredSleepSource = preferredSleepSource
        self.bodyOutlierDiscovery = bodyOutlierDiscovery
        self.vitalsOutlierDiscovery = vitalsOutlierDiscovery
        self.watchDeliveryEnabled = watchDeliveryEnabled
    }
}

// MARK: - Read-only points context for journal tags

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
