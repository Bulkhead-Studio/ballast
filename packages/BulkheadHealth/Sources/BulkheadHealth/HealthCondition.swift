// HealthCondition — Medical conditions and active episode tracking (e.g., HS flares, allergies).
// INVARIANT: Stored in Ballast's private iCloud container; never duplicates Apple Health clinical records.
// WHY: Replaces generic habit journaling with lightweight, agent-readable medical context.

import Foundation
import BulkheadCore

public enum HealthConditionKind: String, Codable, CaseIterable, Equatable, Sendable {
    case chronic
    case allergy
    case other

    public var displayName: String {
        switch self {
        case .chronic: "Condition"
        case .allergy: "Allergy"
        case .other: "Other"
        }
    }

    public var symbolName: String {
        switch self {
        case .chronic: "cross.case.fill"
        case .allergy: "allergens"
        case .other: "stethoscope"
        }
    }
}

public enum EpisodeSeverity: String, Codable, CaseIterable, Equatable, Sendable {
    case mild
    case moderate
    case severe

    public var displayName: String {
        switch self {
        case .mild: "Mild"
        case .moderate: "Moderate"
        case .severe: "Severe"
        }
    }
}

public struct ConditionEpisode: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let startedAt: Date
    public var endedAt: Date?
    public var severity: EpisodeSeverity
    public var notes: String?

    public var isActive: Bool { endedAt == nil }

    public init(
        id: UUID = UUID(),
        startedAt: Date = Date(),
        endedAt: Date? = nil,
        severity: EpisodeSeverity = .moderate,
        notes: String? = nil
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.severity = severity
        self.notes = notes
    }
}

public struct HealthCondition: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var kind: HealthConditionKind
    public var notes: String?
    public var episodes: [ConditionEpisode]
    public var updatedAt: Date

    public var activeEpisode: ConditionEpisode? {
        episodes.first { $0.isActive }
    }

    public var isActiveEpisode: Bool {
        activeEpisode != nil
    }

    public init(
        id: UUID = UUID(),
        name: String,
        kind: HealthConditionKind = .chronic,
        notes: String? = nil,
        episodes: [ConditionEpisode] = [],
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.notes = notes
        self.episodes = episodes
        self.updatedAt = updatedAt
    }

    public static let commonPresets: [(name: String, kind: HealthConditionKind)] = [
        ("Hidradenitis Suppurativa (HS)", .chronic),
        ("Seasonal Allergies", .allergy),
        ("Food Allergy", .allergy),
        ("Migraine", .chronic),
        ("Asthma", .chronic)
    ]
}

public struct HealthConditionsSnapshot: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public var updatedAt: Date
    public var conditions: [HealthCondition]

    public var activeConditions: [HealthCondition] {
        conditions.filter(\.isActiveEpisode)
    }

    public static let empty = HealthConditionsSnapshot(updatedAt: .distantPast, conditions: [])

    public init(
        schemaVersion: Int = BulkheadContainerLayout.schemaVersion,
        updatedAt: Date = .distantPast,
        conditions: [HealthCondition] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.conditions = conditions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? BulkheadContainerLayout.schemaVersion
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
        conditions = try c.decodeIfPresent([HealthCondition].self, forKey: .conditions) ?? []
    }
}
