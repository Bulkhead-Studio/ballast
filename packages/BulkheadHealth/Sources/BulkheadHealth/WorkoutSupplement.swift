// WorkoutSupplement — Generic Ballast-owned training semantics supplementing any Apple Health workout.
// INVARIANT: Stores only non-HealthKit semantics (notes, tags, sport details); never duplicates HealthKit samples.
// WHY: Supports strength, running, cycling, and every Apple Health activity under one extensible workout model.

import Foundation

public enum WorkoutSportCategory: String, CaseIterable, Codable, Equatable, Sendable {
    case strength
    case running
    case cycling
    case swimming
    case cardio
    case mobility
    case sports
    case other
}

public struct WorkoutActivityDescriptor: Equatable, Sendable {
    public let canonicalName: String
    public let displayName: String
    public let symbolName: String
    public let category: WorkoutSportCategory

    public init(canonicalName: String, displayName: String, symbolName: String, category: WorkoutSportCategory) {
        self.canonicalName = canonicalName
        self.displayName = displayName
        self.symbolName = symbolName
        self.category = category
    }
}

public enum WorkoutActivityCatalog: Sendable {
    public static let known: [String: WorkoutActivityDescriptor] = {
        let items: [WorkoutActivityDescriptor] = [
            .init(canonicalName: "running", displayName: "Running", symbolName: "figure.run", category: .running),
            .init(canonicalName: "strength_training", displayName: "Strength Training", symbolName: "dumbbell.fill", category: .strength),
            .init(canonicalName: "functional_strength", displayName: "Functional Strength", symbolName: "dumbbell.fill", category: .strength),
            .init(canonicalName: "cycling", displayName: "Cycling", symbolName: "figure.outdoor.cycle", category: .cycling),
            .init(canonicalName: "walking", displayName: "Walking", symbolName: "figure.walk", category: .cardio),
            .init(canonicalName: "hiking", displayName: "Hiking", symbolName: "figure.hiking", category: .cardio),
            .init(canonicalName: "swimming", displayName: "Swimming", symbolName: "figure.pool.swim", category: .swimming),
            .init(canonicalName: "rowing", displayName: "Rowing", symbolName: "figure.indoor.rowing", category: .cardio),
            .init(canonicalName: "elliptical", displayName: "Elliptical", symbolName: "figure.elliptical", category: .cardio),
            .init(canonicalName: "stair_climbing", displayName: "Stair Climbing", symbolName: "figure.stair.stepper", category: .cardio),
            .init(canonicalName: "hiit", displayName: "HIIT", symbolName: "figure.highintensity.intervaltraining", category: .cardio),
            .init(canonicalName: "cross_training", displayName: "Cross Training", symbolName: "figure.cross.training", category: .cardio),
            .init(canonicalName: "mixed_cardio", displayName: "Mixed Cardio", symbolName: "figure.mixed.cardio", category: .cardio),
            .init(canonicalName: "core_training", displayName: "Core Training", symbolName: "figure.core.training", category: .cardio),
            .init(canonicalName: "yoga", displayName: "Yoga", symbolName: "figure.yoga", category: .mobility),
            .init(canonicalName: "pilates", displayName: "Pilates", symbolName: "figure.pilates", category: .mobility),
            .init(canonicalName: "flexibility", displayName: "Flexibility", symbolName: "figure.flexibility", category: .mobility),
            .init(canonicalName: "mind_and_body", displayName: "Mind & Body", symbolName: "figure.mind.and.body", category: .mobility),
            .init(canonicalName: "cooldown", displayName: "Cooldown", symbolName: "figure.cooldown", category: .mobility),
            .init(canonicalName: "climbing", displayName: "Climbing", symbolName: "figure.climbing", category: .sports),
            .init(canonicalName: "tennis", displayName: "Tennis", symbolName: "figure.tennis", category: .sports),
            .init(canonicalName: "pickleball", displayName: "Pickleball", symbolName: "figure.pickleball", category: .sports),
            .init(canonicalName: "racquetball", displayName: "Racquetball", symbolName: "figure.racquetball", category: .sports),
            .init(canonicalName: "squash", displayName: "Squash", symbolName: "figure.squash", category: .sports),
            .init(canonicalName: "badminton", displayName: "Badminton", symbolName: "figure.badminton", category: .sports),
            .init(canonicalName: "table_tennis", displayName: "Table Tennis", symbolName: "figure.table.tennis", category: .sports),
            .init(canonicalName: "soccer", displayName: "Soccer", symbolName: "figure.indoor.soccer", category: .sports),
            .init(canonicalName: "basketball", displayName: "Basketball", symbolName: "figure.basketball", category: .sports),
            .init(canonicalName: "volleyball", displayName: "Volleyball", symbolName: "figure.volleyball", category: .sports),
            .init(canonicalName: "golf", displayName: "Golf", symbolName: "figure.golf", category: .sports),
            .init(canonicalName: "boxing", displayName: "Boxing", symbolName: "figure.boxing", category: .sports),
            .init(canonicalName: "martial_arts", displayName: "Martial Arts", symbolName: "figure.martial.arts", category: .sports),
            .init(canonicalName: "kickboxing", displayName: "Kickboxing", symbolName: "figure.kickboxing", category: .sports),
            .init(canonicalName: "jump_rope", displayName: "Jump Rope", symbolName: "figure.jumprope", category: .cardio),
            .init(canonicalName: "dance", displayName: "Dance", symbolName: "figure.dance", category: .cardio),
            .init(canonicalName: "downhill_skiing", displayName: "Downhill Skiing", symbolName: "figure.skiing.downhill", category: .sports),
            .init(canonicalName: "cross_country_skiing", displayName: "Cross-Country Skiing", symbolName: "figure.skiing.crosscountry", category: .cardio),
            .init(canonicalName: "snowboarding", displayName: "Snowboarding", symbolName: "figure.snowboarding", category: .sports),
            .init(canonicalName: "skating", displayName: "Skating", symbolName: "figure.skating", category: .sports),
            .init(canonicalName: "surfing", displayName: "Surfing", symbolName: "figure.surfing", category: .sports),
            .init(canonicalName: "paddle_sports", displayName: "Paddle Sports", symbolName: "figure.rower", category: .cardio),
            .init(canonicalName: "triathlon", displayName: "Triathlon", symbolName: "figure.run", category: .cardio),
            .init(canonicalName: "multisport", displayName: "Multisport", symbolName: "figure.mixed.cardio", category: .cardio),
            .init(canonicalName: "other", displayName: "Workout", symbolName: "figure.mixed.cardio", category: .other)
        ]
        return Dictionary(uniqueKeysWithValues: items.map { ($0.canonicalName, $0) })
    }()

    public static func descriptor(for activityType: String) -> WorkoutActivityDescriptor {
        let key = activityType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let found = known[key] { return found }
        let label = key.isEmpty ? "Workout" : key.replacingOccurrences(of: "_", with: " ").capitalized
        return WorkoutActivityDescriptor(canonicalName: key.isEmpty ? "other" : key,
                                         displayName: label, symbolName: "figure.mixed.cardio", category: .other)
    }

    public static func isStrength(_ activityType: String) -> Bool {
        ["strength_training", "functional_strength", "strength", "traditional_strength", "functionalstrength"]
            .contains(activityType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public static func isRunning(_ activityType: String) -> Bool {
        ["running", "run"].contains(activityType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

public struct StrengthSupplementDetails: Codable, Equatable, Sendable {
    public var gym: String?
    public var focus: String?

    public init(gym: String? = nil, focus: String? = nil) {
        self.gym = gym
        self.focus = focus
    }
}

public struct RunningSupplementDetails: Codable, Equatable, Sendable {
    public var surface: String?
    public var shoe: String?
    public var targetPaceSecondsPerKm: Double?

    public init(surface: String? = nil, shoe: String? = nil, targetPaceSecondsPerKm: Double? = nil) {
        self.surface = surface
        self.shoe = shoe
        self.targetPaceSecondsPerKm = targetPaceSecondsPerKm
    }
}

public struct CyclingSupplementDetails: Codable, Equatable, Sendable {
    public var bike: String?
    public var ftpWatts: Double?
    public var targetPowerWatts: Double?

    public init(bike: String? = nil, ftpWatts: Double? = nil, targetPowerWatts: Double? = nil) {
        self.bike = bike
        self.ftpWatts = ftpWatts
        self.targetPowerWatts = targetPowerWatts
    }
}

public struct GenericSupplementDetails: Codable, Equatable, Sendable {
    public var gear: String?
    public var location: String?
    public var metrics: [String: String]

    public init(gear: String? = nil, location: String? = nil, metrics: [String: String] = [:]) {
        self.gear = gear
        self.location = location
        self.metrics = metrics
    }
}

public enum WorkoutSportDetails: Codable, Equatable, Sendable {
    case strength(StrengthSupplementDetails)
    case running(RunningSupplementDetails)
    case cycling(CyclingSupplementDetails)
    case generic(GenericSupplementDetails)
}

/// Ballast-owned workout semantics keyed 1:1 to an Apple Health workout's externalUUID.
public struct WorkoutSupplement: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID { workoutID }
    public let workoutID: UUID
    public var title: String?
    public var notes: String?
    public var tags: [String]
    public var perceivedDifficulty: Int?
    public var sportDetails: WorkoutSportDetails?
    public var updatedAt: Date

    public init(
        workoutID: UUID,
        title: String? = nil,
        notes: String? = nil,
        tags: [String] = [],
        perceivedDifficulty: Int? = nil,
        sportDetails: WorkoutSportDetails? = nil,
        updatedAt: Date = Date()
    ) {
        self.workoutID = workoutID
        self.title = title
        self.notes = notes
        self.tags = tags
        self.perceivedDifficulty = perceivedDifficulty
        self.sportDetails = sportDetails
        self.updatedAt = updatedAt
    }

    public var isEmpty: Bool {
        let hasTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let hasNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        return !hasTitle && !hasNotes && tags.isEmpty && perceivedDifficulty == nil && sportDetails == nil
    }

    public func validated() throws -> WorkoutSupplement {
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTitle = cleanTitle?.isEmpty == true ? nil : cleanTitle
        let cleanNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedNotes = cleanNotes?.isEmpty == true ? nil : cleanNotes
        guard (normalizedTitle?.count ?? 0) <= 120 else {
            throw TrainingError.invalid("title", "Workout title must be 120 characters or fewer.")
        }
        guard (normalizedNotes?.count ?? 0) <= 2000 else {
            throw TrainingError.invalid("notes", "Workout notes must be 2000 characters or fewer.")
        }
        if let diff = perceivedDifficulty, !(1...10).contains(diff) {
            throw TrainingError.invalid("perceivedDifficulty", "Perceived difficulty must be between 1 and 10.")
        }
        var seenTags = Set<String>()
        var normalizedTags: [String] = []
        for raw in tags {
            let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !tag.isEmpty else { continue }
            guard tag.count <= 48 else {
                throw TrainingError.invalid("tags", "Each workout tag must be 48 characters or fewer.")
            }
            if seenTags.insert(tag).inserted { normalizedTags.append(tag) }
        }
        guard normalizedTags.count <= 24 else {
            throw TrainingError.invalid("tags", "Use up to 24 workout tags.")
        }
        if case .generic(let details) = sportDetails {
            guard details.metrics.count <= 16,
                  details.metrics.allSatisfy({ !$0.key.isEmpty && $0.key.count <= 48 && $0.value.count <= 120 }) else {
                throw TrainingError.invalid("sportDetails", "Use up to 16 short metric pairs.")
            }
        }
        return WorkoutSupplement(
            workoutID: workoutID,
            title: normalizedTitle,
            notes: normalizedNotes,
            tags: normalizedTags,
            perceivedDifficulty: perceivedDifficulty,
            sportDetails: sportDetails,
            updatedAt: updatedAt
        )
    }
}

/// Read-only unified view joining an Apple Health workout, its optional planned session,
/// performed strength sets, generic supplement, and derived muscle volume.
public struct UnifiedWorkout: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let activityType: String
    public let displayName: String
    public let health: WorkoutDeltaRecord?
    public let sessionID: UUID?
    public let plannedTitle: String?
    public let programID: UUID?
    public let lift: LiftRecord?
    public let supplement: WorkoutSupplement?
    public let muscleVolume: [MuscleVolumeEntry]

    public init(
        health: WorkoutDeltaRecord? = nil,
        entry: TrainingEntry? = nil,
        supplement: WorkoutSupplement? = nil,
        library: StrengthLibrary = StrengthLibrary()
    ) {
        let resolvedID = health?.externalUUID ?? entry?.lift?.id ?? entry?.id ?? supplement?.workoutID ?? UUID()
        let resolvedActivity = health?.activityType ?? entry?.slot.activity ?? "other"
        let descriptor = WorkoutActivityCatalog.descriptor(for: resolvedActivity)
        let resolvedName = supplement?.title
            ?? health?.brandName
            ?? entry?.slot.title
            ?? descriptor.displayName

        self.id = resolvedID
        self.activityType = resolvedActivity
        self.displayName = resolvedName
        self.health = health
        self.sessionID = entry?.id ?? health?.trainingPlanID
        self.plannedTitle = entry?.slot.title
        self.programID = entry?.slot.programID
        self.lift = entry?.lift
        self.supplement = supplement
        self.muscleVolume = entry?.lift.map { MuscleVolumeEngine.workoutVolume(lift: $0, library: library) } ?? []
    }
}
