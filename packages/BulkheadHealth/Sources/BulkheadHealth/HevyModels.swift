// HevyModels — Codable Hevy API v1 records, backoff-set prescription merging, and template matching.
// INVARIANT: Pure Sendable models with zero UI dependencies; Apple Health remains source of truth for workout timing/HR.
// WHY: Lets Ballast plan & sync routines to Hevy and ingest full set-by-set history/RPE/PRs locally and for ballast-mcp.

import Foundation
import CryptoKit

/// Hevy API v1 returns integer folder IDs in most endpoints and string IDs in some OpenAPI variants.
public enum HevyFolderID: Hashable, Sendable, CustomStringConvertible {
    case int(Int)
    case string(String)

    public var description: String {
        switch self {
        case .int(let n): "\(n)"
        case .string(let s): s
        }
    }

    public var intValue: Int? {
        switch self {
        case .int(let n): n
        case .string(let s): Int(s)
        }
    }
}

extension HevyFolderID: Codable {
    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let n = try? single.decode(Int.self) {
            self = .int(n)
        } else if let d = try? single.decode(Double.self), d.isFinite, let exact = Int(exactly: d) {
            self = .int(exact)
        } else if let s = try? single.decode(String.self) {
            if let parsed = Int(s), String(parsed) == s {
                self = .int(parsed)
            } else {
                self = .string(s)
            }
        } else {
            throw DecodingError.typeMismatch(
                HevyFolderID.self,
                .init(codingPath: decoder.codingPath, debugDescription: "Expected Int or String for HevyFolderID")
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        switch self {
        case .int(let n): try single.encode(n)
        case .string(let s): try single.encode(s)
        }
    }
}

public enum HevySetType: String, Codable, Equatable, Sendable {
    case normal
    case warmup
    case failure
    case dropset

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self))?.lowercased() ?? "normal"
        self = HevySetType(rawValue: raw) ?? .normal
    }

    public var isWorking: Bool { self != .warmup }

    public var badgeLabel: String {
        switch self {
        case .warmup: "W"
        case .failure: "F"
        case .dropset: "D"
        case .normal: ""
        }
    }
}

public struct HevyExerciseTemplate: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let type: String
    public var usesAssistance: Bool { type == "bodyweight_assisted_reps" || type == "assisted_bodyweight_reps" }
    public let primaryMuscleGroup: String
    public let secondaryMuscleGroups: [String]
    public let equipment: String?
    public let isCustom: Bool

    enum CodingKeys: String, CodingKey {
        case id, title, type, equipment
        case primaryMuscleGroup = "primary_muscle_group"
        case secondaryMuscleGroups = "secondary_muscle_groups"
        case isCustom = "is_custom"
    }

    public init(
        id: String,
        title: String,
        type: String = "weight_reps",
        primaryMuscleGroup: String = "other",
        secondaryMuscleGroups: [String] = [],
        equipment: String? = nil,
        isCustom: Bool = false
    ) {
        self.id = id
        self.title = title
        self.type = type
        self.primaryMuscleGroup = primaryMuscleGroup
        self.secondaryMuscleGroups = secondaryMuscleGroups
        self.equipment = equipment
        self.isCustom = isCustom
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "weight_reps"
        primaryMuscleGroup = try c.decodeIfPresent(String.self, forKey: .primaryMuscleGroup) ?? "other"
        secondaryMuscleGroups = try c.decodeIfPresent([String].self, forKey: .secondaryMuscleGroups) ?? []
        equipment = try c.decodeIfPresent(String.self, forKey: .equipment)
        isCustom = try c.decodeIfPresent(Bool.self, forKey: .isCustom) ?? false
    }
}

public struct HevyLoggedSet: Codable, Equatable, Sendable {
    public let index: Int
    public let type: HevySetType
    public let weightKg: Double?
    public let reps: Int?
    public let distanceMeters: Double?
    public let durationSeconds: Int?
    public let rpe: Double?

    enum CodingKeys: String, CodingKey {
        case index, type, reps, rpe
        case weightKg = "weight_kg"
        case distanceMeters = "distance_meters"
        case durationSeconds = "duration_seconds"
    }

    public init(
        index: Int,
        type: HevySetType = .normal,
        weightKg: Double? = nil,
        reps: Int? = nil,
        distanceMeters: Double? = nil,
        durationSeconds: Int? = nil,
        rpe: Double? = nil
    ) {
        self.index = index
        self.type = type
        self.weightKg = weightKg
        self.reps = reps
        self.distanceMeters = distanceMeters
        self.durationSeconds = durationSeconds
        self.rpe = rpe
    }

    private static func decodeFlexibleInt(_ c: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) -> Int? {
        if let n = try? c.decodeIfPresent(Int.self, forKey: key) { return n }
        if let d = try? c.decodeIfPresent(Double.self, forKey: key), d.isFinite,
           let rounded = Int(exactly: d.rounded()) {
            return rounded
        }
        return nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = Self.decodeFlexibleInt(c, key: .index) ?? 0
        type = try c.decodeIfPresent(HevySetType.self, forKey: .type) ?? .normal
        weightKg = try c.decodeIfPresent(Double.self, forKey: .weightKg)
        reps = Self.decodeFlexibleInt(c, key: .reps)
        distanceMeters = try c.decodeIfPresent(Double.self, forKey: .distanceMeters)
        durationSeconds = Self.decodeFlexibleInt(c, key: .durationSeconds)
        rpe = try c.decodeIfPresent(Double.self, forKey: .rpe)
    }

    public var isPerformed: Bool {
        type.isWorking && ((reps ?? 0) > 0 || (durationSeconds ?? 0) > 0 || (distanceMeters ?? 0) > 0)
    }

    public var tonnageKg: Double {
        guard type.isWorking, let w = weightKg, w > 0, let r = reps, r > 0 else { return 0 }
        return w * Double(r)
    }

    public var estimated1RMKg: Double? {
        guard type.isWorking, let w = weightKg, w > 0, let r = reps, r > 0 else { return nil }
        if r == 1 { return w }
        return w * (1.0 + Double(min(r, 30)) / 30.0)
    }
}

public struct HevyLoggedExercise: Codable, Equatable, Sendable {
    public let index: Int
    public let title: String
    public let notes: String?
    public let exerciseTemplateId: String
    public let supersetId: Int?
    public let sets: [HevyLoggedSet]

    enum CodingKeys: String, CodingKey {
        case index, title, notes, sets
        case exerciseTemplateId = "exercise_template_id"
        case supersetId = "superset_id"
    }

    public init(
        index: Int,
        title: String,
        notes: String? = nil,
        exerciseTemplateId: String,
        supersetId: Int? = nil,
        sets: [HevyLoggedSet]
    ) {
        self.index = index
        self.title = title
        self.notes = notes
        self.exerciseTemplateId = exerciseTemplateId
        self.supersetId = supersetId
        self.sets = sets
    }

    private static func decodeFlexibleInt(_ c: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) -> Int? {
        if let n = try? c.decodeIfPresent(Int.self, forKey: key) { return n }
        if let d = try? c.decodeIfPresent(Double.self, forKey: key), d.isFinite,
           let rounded = Int(exactly: d.rounded()) {
            return rounded
        }
        return nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = Self.decodeFlexibleInt(c, key: .index) ?? 0
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Exercise"
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        exerciseTemplateId = try c.decodeIfPresent(String.self, forKey: .exerciseTemplateId) ?? ""
        supersetId = Self.decodeFlexibleInt(c, key: .supersetId)
        sets = try c.decodeIfPresent([HevyLoggedSet].self, forKey: .sets) ?? []
    }

    public var workingSets: [HevyLoggedSet] {
        sets.filter(\.isPerformed)
    }

    public var tonnageKg: Double {
        sets.reduce(0) { $0 + $1.tonnageKg }
    }

    public var best1RMKg: Double? {
        sets.compactMap(\.estimated1RMKg).max()
    }
}

public struct HevyWorkoutRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let description: String?
    public let startTime: Date
    public let endTime: Date
    public let updatedAt: Date?
    public let createdAt: Date?
    public let routineId: String?
    public let exercises: [HevyLoggedExercise]
    public var linkedHealthWorkoutID: UUID?
    public var linkedSessionID: UUID?

    enum CodingKeys: String, CodingKey {
        case id, title, description, exercises
        case startTime = "start_time"
        case endTime = "end_time"
        case updatedAt = "updated_at"
        case createdAt = "created_at"
        case routineId = "routine_id"
        case linkedHealthWorkoutID = "linked_health_workout_id"
        case linkedSessionID = "linked_session_id"
    }

    public init(
        id: String,
        title: String,
        description: String? = nil,
        startTime: Date,
        endTime: Date,
        updatedAt: Date? = nil,
        createdAt: Date? = nil,
        routineId: String? = nil,
        exercises: [HevyLoggedExercise],
        linkedHealthWorkoutID: UUID? = nil,
        linkedSessionID: UUID? = nil
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.startTime = startTime
        self.endTime = endTime
        self.updatedAt = updatedAt
        self.createdAt = createdAt
        self.routineId = routineId
        self.exercises = exercises
        self.linkedHealthWorkoutID = linkedHealthWorkoutID
        self.linkedSessionID = linkedSessionID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Strength Workout"
        description = try c.decodeIfPresent(String.self, forKey: .description)
        startTime = try Self.decodeDate(c, key: .startTime)
        endTime = try Self.decodeDate(c, key: .endTime)
        updatedAt = try? Self.decodeDate(c, key: .updatedAt)
        createdAt = try? Self.decodeDate(c, key: .createdAt)
        routineId = try c.decodeIfPresent(String.self, forKey: .routineId)
        exercises = try c.decodeIfPresent([HevyLoggedExercise].self, forKey: .exercises) ?? []
        linkedHealthWorkoutID = try c.decodeIfPresent(UUID.self, forKey: .linkedHealthWorkoutID)
        linkedSessionID = try c.decodeIfPresent(UUID.self, forKey: .linkedSessionID)
    }

    private static func decodeDate(_ c: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) throws -> Date {
        if let date = try? c.decode(Date.self, forKey: key) { return date }
        let raw = try c.decode(String.self, forKey: key)
        if let parsed = BulkheadHealthCodec.parseISO8601(raw) { return parsed }
        throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "Invalid ISO8601 date: \(raw)")
    }

    public var durationSeconds: Double {
        max(0, endTime.timeIntervalSince(startTime))
    }

    public var workingSetCount: Int {
        exercises.reduce(0) { $0 + $1.workingSets.count }
    }

    public var totalSetCount: Int {
        exercises.reduce(0) { $0 + $1.sets.count }
    }

    public var totalTonnageKg: Double { totalTonnageKg(templates: [:]) }

    public func totalTonnageKg(templates: [String: HevyExerciseTemplate]) -> Double {
        exercises.reduce(0) { total, exercise in
            total + (templates[exercise.exerciseTemplateId]?.usesAssistance == true ? 0 : exercise.tonnageKg)
        }
    }

    public var dayString: String {
        BulkheadHealthCodec.dayString(from: startTime)
    }
}

public struct HevyRoutineFolderRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: HevyFolderID
    public let title: String
    public let index: Int

    public init(id: HevyFolderID, title: String, index: Int = 0) {
        self.id = id
        self.title = title
        self.index = index
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(HevyFolderID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        if let n = try? c.decodeIfPresent(Int.self, forKey: .index) {
            index = n
        } else if let d = try? c.decodeIfPresent(Double.self, forKey: .index), d.isFinite,
                  let rounded = Int(exactly: d.rounded()) {
            index = rounded
        } else {
            index = 0
        }
    }
}

public struct HevySyncState: Codable, Equatable, Sendable {
    public var folderID: HevyFolderID?
    public var routineIDBySlot: [String: String]
    public var routineDigestBySlot: [String: String]
    public var lastEventCursor: String?
    public var lastSyncedAt: Date?
    public var totalWorkoutsSynced: Int
    public var workoutLinkByHealthID: [String: String]
    public var healthLinkByHevyID: [String: String]
    public var cachedTemplates: [HevyExerciseTemplate]
    public var templatesUpdatedAt: Date?

    public init(
        folderID: HevyFolderID? = nil,
        routineIDBySlot: [String: String] = [:],
        routineDigestBySlot: [String: String] = [:],
        lastEventCursor: String? = nil,
        lastSyncedAt: Date? = nil,
        totalWorkoutsSynced: Int = 0,
        workoutLinkByHealthID: [String: String] = [:],
        healthLinkByHevyID: [String: String] = [:],
        cachedTemplates: [HevyExerciseTemplate] = [],
        templatesUpdatedAt: Date? = nil
    ) {
        self.folderID = folderID
        self.routineIDBySlot = routineIDBySlot
        self.routineDigestBySlot = routineDigestBySlot
        self.lastEventCursor = lastEventCursor
        self.lastSyncedAt = lastSyncedAt
        self.totalWorkoutsSynced = totalWorkoutsSynced
        self.workoutLinkByHealthID = workoutLinkByHealthID
        self.healthLinkByHevyID = healthLinkByHevyID
        self.cachedTemplates = cachedTemplates
        self.templatesUpdatedAt = templatesUpdatedAt
    }

    public func routineID(for slotID: UUID) -> String? {
        routineIDBySlot[slotID.uuidString]
    }

    public func hevyWorkoutID(forHealthID healthID: UUID) -> String? {
        workoutLinkByHealthID[healthID.uuidString]
    }

    public var templatesByID: [String: HevyExerciseTemplate] {
        Dictionary(cachedTemplates.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    }
}

// MARK: - Merged Top-Set + Backoff Prescription Grouping (Eliminates Duplicate Exercise Cards)

public struct MergedStrengthBlock: Equatable, Sendable {
    public let sourceIndex: Int
    public let sets: Int
    public let minReps: Int
    public let maxReps: Int
    public let seconds: Int?
    public let load: Double?
    public let rpe: Double?
    public let rir: Double?
    public let isBackoff: Bool

    public init(
        sourceIndex: Int,
        sets: Int,
        minReps: Int,
        maxReps: Int,
        seconds: Int?,
        load: Double?,
        rpe: Double?,
        rir: Double?,
        isBackoff: Bool
    ) {
        self.sourceIndex = sourceIndex
        self.sets = sets
        self.minReps = minReps
        self.maxReps = maxReps
        self.seconds = seconds
        self.load = load
        self.rpe = rpe
        self.rir = rir
        self.isBackoff = isBackoff
    }
}

public struct MergedStrengthExercise: Equatable, Identifiable, Sendable {
    public var id: Int { primaryIndex }
    public let primaryIndex: Int
    public let sourceIndices: [Int]
    public let primary: StrengthExercise
    public let warmups: [WarmupSet]
    public let blocks: [MergedStrengthBlock]

    public var name: String { primary.name }

    public var totalWorkingSets: Int {
        blocks.reduce(0) { $0 + $1.sets }
    }

    /// Groups consecutive identical-exercise prescriptions (e.g., 3x6 @ 90kg + 1x10 @ 60kg backoff)
    /// into one unified exercise card for Ballast UI and one unified Hevy routine exercise.
    public static func group(_ exercises: [StrengthExercise]) -> [MergedStrengthExercise] {
        var result: [MergedStrengthExercise] = []
        for (idx, ex) in exercises.enumerated() {
            if let last = result.last, canMerge(last.primary, with: ex) {
                let isBackoff: Bool = {
                    if let prevLoad = last.blocks.last?.load, let nextLoad = ex.load, nextLoad < prevLoad {
                        return true
                    }
                    return ex.minReps > (last.blocks.last?.maxReps ?? ex.minReps)
                }()
                let nextBlock = MergedStrengthBlock(
                    sourceIndex: idx,
                    sets: ex.sets,
                    minReps: ex.minReps,
                    maxReps: ex.maxReps,
                    seconds: ex.seconds,
                    load: ex.load,
                    rpe: ex.rpe,
                    rir: ex.rir,
                    isBackoff: isBackoff
                )
                result[result.count - 1] = MergedStrengthExercise(
                    primaryIndex: last.primaryIndex,
                    sourceIndices: last.sourceIndices + [idx],
                    primary: last.primary,
                    warmups: last.warmups + (ex.warmups ?? []),
                    blocks: last.blocks + [nextBlock]
                )
            } else {
                let firstBlock = MergedStrengthBlock(
                    sourceIndex: idx,
                    sets: ex.sets,
                    minReps: ex.minReps,
                    maxReps: ex.maxReps,
                    seconds: ex.seconds,
                    load: ex.load,
                    rpe: ex.rpe,
                    rir: ex.rir,
                    isBackoff: false
                )
                result.append(MergedStrengthExercise(
                    primaryIndex: idx,
                    sourceIndices: [idx],
                    primary: ex,
                    warmups: ex.warmups ?? [],
                    blocks: [firstBlock]
                ))
            }
        }
        return result
    }

    private static func canMerge(_ a: StrengthExercise, with b: StrengthExercise) -> Bool {
        let sameGroup = (a.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            == (b.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard sameGroup, a.unit.lowercased() == b.unit.lowercased(), (a.seconds != nil) == (b.seconds != nil) else {
            return false
        }
        if let va = a.variantID, let vb = b.variantID {
            return va == vb && a.stationID == b.stationID
        }
        return normalizeName(a.name) == normalizeName(b.name)
    }

    public static func normalizeName(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public func compactSummary(unitOverride: String? = nil) -> String {
        let u = unitOverride ?? primary.unit
        let parts: [String] = blocks.map { block in
            let repsText: String
            if let secs = block.seconds {
                repsText = "\(secs)s"
            } else if block.minReps == block.maxReps {
                repsText = "\(block.minReps)"
            } else {
                repsText = "\(block.minReps)–\(block.maxReps)"
            }
            let loadText = block.load.map { " @ \(BarbellPlateLoad.formatWeight($0)) \(u)" } ?? ""
            let suffix = block.isBackoff ? " backoff" : ""
            return "\(block.sets)×\(repsText)\(loadText)\(suffix)"
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Deterministic Exercise Template & Muscle Mapper

public enum HevyExerciseMatcher: Sendable {
    private static let canonicalTitlesByVariant: [String: [String]] = [
        "pushup": ["Push Up", "Push-Up"],
        "bench.bar": ["Bench Press (Barbell)", "Barbell Bench Press"],
        "bench.db": ["Bench Press (Dumbbell)", "Dumbbell Bench Press"],
        "bench.incline.db": ["Incline Bench Press (Dumbbell)", "Incline Dumbbell Bench Press"],
        "press.bar": ["Overhead Press (Barbell)", "Standing Military Press (Barbell)"],
        "press.db": ["Shoulder Press (Dumbbell)", "Seated Overhead Press (Dumbbell)"],
        "press.stack": ["Chest Press (Machine)"],
        "squat.back": ["Squat (Barbell)", "Back Squat (Barbell)"],
        "squat.front": ["Front Squat", "Front Squat (Barbell)"],
        "squat.split": ["Bulgarian Split Squat", "Split Squat (Dumbbell)"],
        "lunge": ["Reverse Lunge (Bodyweight)", "Lunge (Bodyweight)"],
        "leg.press": ["Leg Press (Machine)"],
        "leg.curl": ["Seated Leg Curl (Machine)", "Lying Leg Curl (Machine)"],
        "hinge.deadlift": ["Deadlift (Barbell)", "Conventional Deadlift (Barbell)"],
        "hinge.rdl": ["Romanian Deadlift (Barbell)"],
        "hinge.db": ["Romanian Deadlift (Dumbbell)"],
        "bridge": ["Glute Bridge"],
        "pullup": ["Pull Up", "Pull-Up", "Pull Up (Weighted)", "Chin Up", "Chin-Up"],
        "pullup.assisted": ["Pull Up (Assisted)"],
        "dip.assisted": ["Chest Dip (Assisted)", "Triceps Dip (Assisted)", "Chest Dip", "Triceps Dip"],
        "row.bar": ["Bent Over Row (Barbell)", "Barbell Row"],
        "row.db": ["Bent Over Row (Dumbbell)", "Dumbbell Row", "Single Arm Dumbbell Row"],
        "row.stack": ["Seated Cable Row - V Grip (Cable)", "Seated Row (Cable)", "Seated Row (Machine)"],
        "pulldown": ["Lat Pulldown (Cable)"],
        "raise.db": ["Lateral Raise (Dumbbell)"],
        "curl.db": ["Hammer Curl (Dumbbell)", "Bicep Curl (Dumbbell)"],
        "extension.stack": ["Triceps Pushdown", "Triceps Rope Pushdown"],
        "plank": ["Plank"],
        "carry.db": ["Farmers Walk"]
    ]

    private static let explicitEquipmentTokens: Set<String> = [
        "barbell", "dumbbell", "kettlebell", "cable", "machine", "bodyweight", "smith", "band", "trx", "suspension"
    ]

    private static let exclusiveModifierGroups: [Set<String>] = [
        ["incline", "decline", "flat"],
        ["seated", "standing", "lying"],
        ["front", "back"]
    ]

    /// Expands common strength abbreviations (`DB`, `RDL`, `OHP`) and normalizes plurals/typos for deterministic matching.
    static func normalizedTokens(_ raw: String) -> [String] {
        let base = MergedStrengthExercise.normalizeName(raw)
        var out: [String] = []
        for token in base.split(separator: " ").map(String.init) {
            switch token {
            case "db", "dumbell", "dumbells", "dumbbells": out.append("dumbbell")
            case "bb", "barbells": out.append("barbell")
            case "kb", "kettlebells": out.append("kettlebell")
            case "bw": out.append("bodyweight")
            case "rdl", "rdls": out.append(contentsOf: ["romanian", "deadlift"])
            case "ohp": out.append(contentsOf: ["overhead", "press"])
            case "pullups", "pullup": out.append(contentsOf: ["pull", "up"])
            case "chinups", "chinup": out.append(contentsOf: ["chin", "up"])
            case "pushups", "pushup": out.append(contentsOf: ["push", "up"])
            case "flies", "flys", "flyes": out.append("fly")
            case "carries": out.append("carry")
            case "calves": out.append("calf")
            case "presses": out.append("press")
            case "crunches": out.append("crunch")
            case "biceps": out.append("bicep")
            case "triceps": out.append("tricep")
            case "glutes": out.append("glute")
            case "lats": out.append("lat")
            case "hips": out.append("hip")
            default:
                if token.count > 3, token.hasSuffix("s"), !token.hasSuffix("ss"), token != "abs" {
                    out.append(String(token.dropLast()))
                } else {
                    out.append(token)
                }
            }
        }
        return out
    }

    private static func normalizedEquipmentTag(_ raw: String?) -> String? {
        guard let raw else { return nil }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "barbell": return "barbell"
        case "dumbbell": return "dumbbell"
        case "kettlebell": return "kettlebell"
        case "cable": return "cable"
        case "machine": return "machine"
        case "resistance_band", "band": return "band"
        case "suspension", "trx": return "suspension"
        default: return nil
        }
    }

    public static func match(
        exercise: StrengthExercise,
        library: StrengthLibrary,
        templates: [HevyExerciseTemplate]
    ) -> HevyExerciseTemplate? {
        guard !templates.isEmpty else { return nil }
        let normalizedQuery = MergedStrengthExercise.normalizeName(exercise.name)
        let variant = library.variant(exercise.variantID)

        // 1. Exact title match
        if let exact = templates.first(where: { MergedStrengthExercise.normalizeName($0.title) == normalizedQuery }) {
            return exact
        }

        // 2. Canonical variant alias match
        if let vid = exercise.variantID, let aliases = canonicalTitlesByVariant[vid] {
            for alias in aliases {
                let normAlias = MergedStrengthExercise.normalizeName(alias)
                if let hit = templates.first(where: { MergedStrengthExercise.normalizeName($0.title) == normAlias }) {
                    return hit
                }
            }
        }

        let queryTokens = Set(normalizedTokens(exercise.name))
        guard !queryTokens.isEmpty else { return nil }
        let wantedEquipment: String? = switch variant?.kind {
        case .barbell: "barbell"
        case .dumbbell: "dumbbell"
        case .stack: "cable"
        case .bodyweight, .assistance: "none"
        case nil: nil
        }

        // 3. Order-independent exact token-set match (after abbreviation & plural normalization)
        let tokenSetMatches = templates.filter { Set(normalizedTokens($0.title)) == queryTokens }
        if !tokenSetMatches.isEmpty {
            if let wantedEquipment,
               let eqHit = tokenSetMatches.first(where: { $0.equipment?.lowercased() == wantedEquipment }) {
                return eqHit
            }
            return tokenSetMatches.first(where: { !$0.isCustom }) ?? tokenSetMatches.first
        }

        var queryEquipment = queryTokens.intersection(explicitEquipmentTokens)
        if let wantedEquipment, wantedEquipment != "none" {
            queryEquipment.insert(wantedEquipment)
        }

        // 4. High-precision token overlap with strict equipment and positional modifier vetoes
        var best: (template: HevyExerciseTemplate, score: Double)?
        for tpl in templates {
            let tplNorm = MergedStrengthExercise.normalizeName(tpl.title)
            let tplTokens = Set(normalizedTokens(tpl.title))
            guard !tplTokens.isEmpty else { continue }

            var tplEquipment = tplTokens.intersection(explicitEquipmentTokens)
            if let eqTag = normalizedEquipmentTag(tpl.equipment) {
                tplEquipment.insert(eqTag)
            }
            if !queryEquipment.isEmpty && !tplEquipment.isEmpty && queryEquipment.isDisjoint(with: tplEquipment) {
                continue
            }

            var modifierConflict = false
            for group in exclusiveModifierGroups {
                let qMods = queryTokens.intersection(group)
                let tMods = tplTokens.intersection(group)
                if !qMods.isEmpty && !tMods.isEmpty && qMods.isDisjoint(with: tMods) {
                    modifierConflict = true
                    break
                }
            }
            if modifierConflict { continue }

            let intersection = queryTokens.intersection(tplTokens).count
            guard intersection > 0 else { continue }
            let union = queryTokens.union(tplTokens).count
            let baseJaccard = Double(intersection) / Double(union)
            guard baseJaccard >= 0.60 else { continue }
            var score = baseJaccard
            if let wantedEquipment, tpl.equipment?.lowercased() == wantedEquipment || tplNorm.contains(wantedEquipment) {
                score += 0.15
            }
            let isBetter: Bool
            if let current = best {
                isBetter = score > current.score + 0.0001
                    || (abs(score - current.score) <= 0.0001 && !tpl.isCustom && current.template.isCustom)
            } else {
                isBetter = true
            }
            if isBetter {
                best = (tpl, score)
            }
        }
        return best?.template
    }

    /// Reverse-matches a Hevy exercise title back to a Ballast LiftVariant for accurate primary/secondary anatomy.
    public static func matchVariant(title: String, library: StrengthLibrary) -> LiftVariant? {
        let normalizedTitle = MergedStrengthExercise.normalizeName(title)
        guard !normalizedTitle.isEmpty else { return nil }
        let allVariants = StrengthLibrary.standard + library.custom

        for (variantID, aliases) in canonicalTitlesByVariant {
            if aliases.contains(where: { MergedStrengthExercise.normalizeName($0) == normalizedTitle }),
               let variant = library.variant(variantID) {
                return variant
            }
        }

        for variant in allVariants {
            if MergedStrengthExercise.normalizeName(variant.name) == normalizedTitle
                || variant.aliases.contains(where: { MergedStrengthExercise.normalizeName($0) == normalizedTitle }) {
                return variant
            }
        }

        let titleTokens = Set(normalizedTitle.split(separator: " ").map(String.init))
        guard !titleTokens.isEmpty else { return nil }
        var best: (variant: LiftVariant, score: Double)?
        for variant in allVariants {
            let equipToken: String = switch variant.kind {
            case .barbell: "barbell"
            case .dumbbell: "dumbbell"
            case .stack: "cable"
            case .bodyweight, .assistance: ""
            }
            let varNorm = MergedStrengthExercise.normalizeName(variant.name + (equipToken.isEmpty ? "" : " " + equipToken))
            let varTokens = Set(varNorm.split(separator: " ").map(String.init))
            let inter = titleTokens.intersection(varTokens).count
            guard inter > 0 else { continue }
            let union = titleTokens.union(varTokens).count
            let score = Double(inter) / Double(union)
            if score >= 0.55, score > (best?.score ?? 0) {
                best = (variant, score)
            }
        }
        return best?.variant
    }

    public static func muscleGroups(fromHevySlug raw: String) -> [MuscleGroup] {
        mapHevyMuscle(raw)
    }

    /// Maps a Hevy muscle group slug (`upper_back`, `quadriceps`, `shoulders`, etc.) to Ballast's anatomical MuscleGroup.
    public static func mapHevyMuscle(_ raw: String) -> [MuscleGroup] {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "chest": return [.chest]
        case "shoulders": return [.frontDelts, .sideDelts]
        case "triceps": return [.triceps]
        case "biceps": return [.biceps]
        case "forearms": return [.forearms]
        case "lats": return [.lats]
        case "upper_back": return [.upperBack]
        case "traps": return [.traps]
        case "lower_back": return [.lowerBack]
        case "quadriceps": return [.quads]
        case "hamstrings": return [.hamstrings]
        case "glutes": return [.glutes]
        case "adductors": return [.adductors]
        case "calves": return [.calves]
        case "abdominals": return [.core]
        default: return []
        }
    }

    public static func hevyMuscleSlug(for muscle: MuscleGroup?) -> String {
        switch muscle {
        case .chest: "chest"
        case .frontDelts, .sideDelts, .rearDelts: "shoulders"
        case .triceps: "triceps"
        case .lats: "lats"
        case .upperBack: "upper_back"
        case .traps: "traps"
        case .biceps: "biceps"
        case .forearms: "forearms"
        case .quads: "quadriceps"
        case .hamstrings: "hamstrings"
        case .glutes: "glutes"
        case .adductors: "adductors"
        case .calves: "calves"
        case .lowerBack: "lower_back"
        case .core: "abdominals"
        case nil: "other"
        }
    }

    public static func hevyEquipmentSlug(for kind: LiftEquipment?) -> String {
        switch kind {
        case .barbell: "barbell"
        case .dumbbell: "dumbbell"
        case .stack: "machine"
        case .bodyweight, .assistance, nil: "none"
        }
    }
}
