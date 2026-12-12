// GramTargets — the point goals shared by Gram and its delegated nutrition tools.
// INVARIANT: Only the target fields cross this boundary. Profiles and history stay in SwiftData.
// WHY: An agent changing Tuesday must preserve the rest of the week and the user's manual edits.

import Foundation

public enum GramDayType: String, CaseIterable, Codable, Identifiable, Sendable {
    case training, rest, social
    public var id: String { rawValue }
}

public struct GramDayTargets: Codable, Equatable, Sendable {
    public var protein: Double
    public var carb: Double
    public var fat: Double

    public init(protein: Double, carb: Double, fat: Double) {
        self.protein = protein
        self.carb = carb
        self.fat = fat
    }
}

public struct GramTargets: Codable, Equatable, Sendable {
    public internal(set) var revision: UUID
    public private(set) var base: GramDayTargets
    public private(set) var weekly: Bool
    public private(set) var assignments: [Int: GramDayType]
    public private(set) var profiles: [String: GramDayTargets]

    public init(revision: UUID, base: GramDayTargets, weekly: Bool,
                assignments: [Int: GramDayType], profiles: [GramDayType: GramDayTargets]) {
        self.revision = revision
        self.base = base
        self.weekly = weekly
        self.assignments = assignments
        self.profiles = Dictionary(uniqueKeysWithValues: profiles.map { ($0.key.rawValue, $0.value) })
    }

    func applying(_ patch: GramTargetPatch, revision: UUID) throws -> GramTargets {
        guard patch.base != nil || patch.weekly != nil || patch.assignments?.isEmpty == false ||
                patch.profiles?.isEmpty == false else { throw GramTargetError.invalid }
        var next = self
        next.revision = revision
        if let points = patch.base { next.base = try points.applying(to: base) }
        if let weekly = patch.weekly { next.weekly = weekly }
        for (day, kind) in patch.assignments ?? [:] {
            guard (1...7).contains(day) else { throw GramTargetError.invalid }
            next.assignments[day] = kind
        }
        for (kind, points) in patch.profiles ?? [:] {
            guard GramDayType(rawValue: kind) != nil else { throw GramTargetError.invalid }
            next.profiles[kind] = try points.applying(to: profiles[kind] ?? next.base)
        }
        return next
    }
}

public struct GramTargetPatch: Codable, Equatable, Sendable {
    struct Points: Codable, Equatable, Sendable {
        let protein: Double?
        let carb: Double?
        let fat: Double?

        func applying(to current: GramDayTargets) throws -> GramDayTargets {
            // Same half-point steps and ranges as QuickGoalsSection.
            let values = [protein, carb, fat].compactMap { $0 }
            guard !values.isEmpty, (protein ?? 1) >= 1,
                  values.allSatisfy({ (0.5...20).contains($0) && ($0 * 2).rounded() == $0 * 2 })
            else { throw GramTargetError.invalid }
            return GramDayTargets(protein: protein ?? current.protein, carb: carb ?? current.carb, fat: fat ?? current.fat)
        }
    }

    let base: Points?
    let weekly: Bool?
    let assignments: [Int: GramDayType]?
    let profiles: [String: Points]?
}

public enum GramTargetError: Error, LocalizedError, Equatable {
    case disabled, unavailable, invalid, stale, conflict, unknown

    public var errorDescription: String? {
        switch self {
        case .disabled: "Enable nutrition access in Ballast to use point targets."
        case .unavailable: "Open Ballast on iPhone to publish the current targets."
        case .invalid: "Use half-point increments from 1 to 20 for protein and 0.5 to 20 for carbs and fat."
        case .stale: "Targets changed. Read the latest revision before editing."
        case .conflict: "Use a new change ID for a different edit."
        case .unknown: "Change not found."
        }
    }
}
