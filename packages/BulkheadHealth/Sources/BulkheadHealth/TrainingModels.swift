// TrainingModels — Calendar intent, programme membership and typed prescriptions.
// INVARIANT: A session ID identifies one occurrence for life, including moves and cancellations.
// WHY: WorkoutKit dates are delivery details. A prescription can exist without a paired device.

import Foundation

public struct TrainingProgram: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var startDay: String
    public var timeZone: String
    public var weeks: Int

    public init(id: UUID = UUID(), name: String, startDay: String, timeZone: String = TimeZone.current.identifier, weeks: Int) {
        self.id = id
        self.name = name
        self.startDay = startDay
        self.timeZone = timeZone
        self.weeks = weeks
    }
}

// Counts use the parent exercise's measurement (reps, reps per side, or seconds).
public struct WarmupSet: Codable, Equatable, Sendable {
    public var count: Int
    public var load: Double?
    public var restSeconds: Int?

    public init(count: Int, load: Double? = nil, restSeconds: Int? = nil) {
        self.count = count
        self.load = load
        self.restSeconds = restSeconds
    }
}

public struct StrengthExercise: Codable, Equatable, Sendable {
    public var name: String
    public var group: String?
    public var sets: Int
    public var minReps: Int
    public var maxReps: Int
    public var load: Double?
    public var unit: String
    public var rpe: Double?
    public var restSeconds: Int?
    public var variantID: String?
    public var stationID: UUID?
    public var pairTotal: Bool?
    public var seconds: Int?
    public var rir: Double?
    public var policy: LiftPolicy?
    public var warmups: [WarmupSet]?
    public var transitionSeconds: Int?

    public init(name: String, group: String? = nil, sets: Int = 3, minReps: Int = 8, maxReps: Int = 10,
                load: Double? = nil, unit: String = "kg", rpe: Double? = nil, restSeconds: Int? = nil) {
        self.name = name
        self.group = group
        self.sets = sets
        self.minReps = minReps
        self.maxReps = maxReps
        self.load = load
        self.unit = unit
        self.rpe = rpe
        self.restSeconds = restSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try c.decode(String.self, forKey: .name),
                  group: try c.decodeIfPresent(String.self, forKey: .group),
                  sets: try c.decodeIfPresent(Int.self, forKey: .sets) ?? 3,
                  minReps: try c.decodeIfPresent(Int.self, forKey: .minReps) ?? 8,
                  maxReps: try c.decodeIfPresent(Int.self, forKey: .maxReps) ?? 10,
                  load: try c.decodeIfPresent(Double.self, forKey: .load),
                  unit: try c.decodeIfPresent(String.self, forKey: .unit) ?? "kg",
                  rpe: try c.decodeIfPresent(Double.self, forKey: .rpe),
                  restSeconds: try c.decodeIfPresent(Int.self, forKey: .restSeconds))
        variantID = try c.decodeIfPresent(String.self, forKey: .variantID)
        stationID = try c.decodeIfPresent(UUID.self, forKey: .stationID)
        pairTotal = try c.decodeIfPresent(Bool.self, forKey: .pairTotal)
        seconds = try c.decodeIfPresent(Int.self, forKey: .seconds)
        rir = try c.decodeIfPresent(Double.self, forKey: .rir)
        policy = try c.decodeIfPresent(LiftPolicy.self, forKey: .policy)
        warmups = try c.decodeIfPresent([WarmupSet].self, forKey: .warmups)
        transitionSeconds = try c.decodeIfPresent(Int.self, forKey: .transitionSeconds)
    }
}

public struct TrainingSlot: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var programID: UUID?
    public var seriesID: UUID?
    public var day: String
    public var time: String?
    public var timeZone: String
    public var order: Int
    public var title: String
    public var activity: String
    public var indoor: Bool
    public var kind: WorkoutPlanKind
    public var goal: PlannedWorkoutStep?
    public var warmup: PlannedWorkoutStep?
    public var blocks: [PlannedIntervalBlock]
    public var cooldown: PlannedWorkoutStep?
    public var distanceMeters: Double?
    public var durationSeconds: Double?
    public var exercises: [StrengthExercise]
    public var notes: String?

    public init(id: UUID = UUID(), programID: UUID? = nil, seriesID: UUID? = nil, day: String, time: String? = nil,
                timeZone: String = TimeZone.current.identifier, order: Int = 0, title: String,
                activity: String = "running", indoor: Bool = false, kind: WorkoutPlanKind = .singleGoal,
                goal: PlannedWorkoutStep? = nil, warmup: PlannedWorkoutStep? = nil,
                blocks: [PlannedIntervalBlock] = [], cooldown: PlannedWorkoutStep? = nil,
                distanceMeters: Double? = nil, durationSeconds: Double? = nil,
                exercises: [StrengthExercise] = [], notes: String? = nil) {
        self.id = id
        self.programID = programID
        self.seriesID = seriesID
        self.day = day
        self.time = time
        self.timeZone = timeZone
        self.order = order
        self.title = title
        self.activity = activity
        self.indoor = indoor
        self.kind = kind
        self.goal = goal
        self.warmup = warmup
        self.blocks = blocks
        self.cooldown = cooldown
        self.distanceMeters = distanceMeters
        self.durationSeconds = durationSeconds
        self.exercises = exercises
        self.notes = notes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id),
                  programID: try c.decodeIfPresent(UUID.self, forKey: .programID),
                  seriesID: try c.decodeIfPresent(UUID.self, forKey: .seriesID),
                  day: try c.decode(String.self, forKey: .day),
                  time: try c.decodeIfPresent(String.self, forKey: .time),
                  timeZone: try c.decode(String.self, forKey: .timeZone),
                  order: try c.decodeIfPresent(Int.self, forKey: .order) ?? 0,
                  title: try c.decode(String.self, forKey: .title),
                  activity: try c.decodeIfPresent(String.self, forKey: .activity) ?? "running",
                  indoor: try c.decodeIfPresent(Bool.self, forKey: .indoor) ?? false,
                  kind: try c.decodeIfPresent(WorkoutPlanKind.self, forKey: .kind) ?? .singleGoal,
                  goal: try c.decodeIfPresent(PlannedWorkoutStep.self, forKey: .goal),
                  warmup: try c.decodeIfPresent(PlannedWorkoutStep.self, forKey: .warmup),
                  blocks: try c.decodeIfPresent([PlannedIntervalBlock].self, forKey: .blocks) ?? [],
                  cooldown: try c.decodeIfPresent(PlannedWorkoutStep.self, forKey: .cooldown),
                  distanceMeters: try c.decodeIfPresent(Double.self, forKey: .distanceMeters),
                  durationSeconds: try c.decodeIfPresent(Double.self, forKey: .durationSeconds),
                  exercises: try c.decodeIfPresent([StrengthExercise].self, forKey: .exercises) ?? [],
                  notes: try c.decodeIfPresent(String.self, forKey: .notes))
    }

    public init(watchPlan p: PlannedWatchWorkout) {
        let clock = Calendar.current.dateComponents([.hour, .minute], from: p.scheduledFor)
        self.init(id: p.id, day: BulkheadHealthCodec.dayString(from: p.scheduledFor),
                  time: String(format: "%02d:%02d", clock.hour ?? 0, clock.minute ?? 0),
                  title: p.displayName, activity: p.activityType, indoor: p.isIndoor, kind: p.kind, goal: p.singleGoal,
                  warmup: p.warmup, blocks: p.blocks, cooldown: p.cooldown, distanceMeters: p.pacerDistanceMeters,
                  durationSeconds: p.pacerDurationSeconds, notes: p.notes)
    }

    // Untimed sessions stay on the calendar until a time is chosen.
    public var date: Date? {
        guard let zone = TimeZone(identifier: timeZone),
              let start = BulkheadHealthCodec.date(fromDayString: day, timeZone: zone),
              BulkheadHealthCodec.dayString(from: start, timeZone: zone) == day else { return nil }
        guard let time else { return start }
        guard time.count == 5, let h = Int(time.prefix(2)), let m = Int(time.suffix(2)),
              (0...23).contains(h), (0...59).contains(m), String(format: "%02d:%02d", h, m) == time else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let match = DateComponents(hour: h, minute: m, second: 0)
        let before = start.addingTimeInterval(-1)
        guard let first = calendar.nextDate(after: before, matching: match, matchingPolicy: .strict, repeatedTimePolicy: .first),
              calendar.isDate(first, inSameDayAs: start),
              first == calendar.nextDate(after: before, matching: match, matchingPolicy: .strict, repeatedTimePolicy: .last)
        else { return nil }
        return first
    }

    public var isStrength: Bool {
        ["strength_training", "strength", "traditional_strength", "functional_strength", "functionalstrength"].contains(activity.lowercased())
    }

    public var watchPlan: PlannedWatchWorkout? {
        guard !isStrength, time != nil, let date else { return nil }
        return prescription(at: date)
    }

    func prescription(at date: Date) -> PlannedWatchWorkout {
        PlannedWatchWorkout(id: id, kind: kind, activityType: activity, isIndoor: indoor, displayName: title,
                            scheduledFor: date, warmup: warmup, blocks: blocks, cooldown: cooldown, singleGoal: goal,
                            pacerDistanceMeters: distanceMeters, pacerDurationSeconds: durationSeconds, notes: notes,
                            createdAt: nil, updatedAt: nil)
    }
}

public enum TrainingStatus: String, Codable, Sendable {
    case planned, skipped, cancelled, completed
}

public enum TrainingDelivery: String, Codable, Sendable {
    case pending, scheduled, outsideWindow, capacity, unavailable, unconfirmed, notApplicable
}

public struct TrainingEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID { slot.id }
    public internal(set) var slot: TrainingSlot
    public internal(set) var pinned = false
    public internal(set) var status: TrainingStatus = .planned
    public internal(set) var delivery: TrainingDelivery = .pending
    public internal(set) var workoutID: UUID?
    public internal(set) var watchCompleted = false
    public internal(set) var lift: LiftRecord?
    var suppressAutoLink = false

    public init(slot: TrainingSlot) { self.slot = slot }
}

public struct TrainingAction: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case program, put, move, cancel, skip, unlock, link, unlink }
    public let kind: Kind
    public var program: TrainingProgram?
    public var slot: TrainingSlot?
    public var id: UUID?
    public var day: String?
    public var time: String?
    public var repeatWeeks: Int?
    public var workoutID: UUID?

    public static func program(_ program: TrainingProgram) -> Self { Self(kind: .program, program: program) }
    public static func put(_ slot: TrainingSlot, repeatWeeks: Int? = nil) -> Self { Self(kind: .put, slot: slot, repeatWeeks: repeatWeeks) }
    public static func skip(_ id: UUID) -> Self { Self(kind: .skip, id: id) }
    public static func cancel(_ id: UUID) -> Self { Self(kind: .cancel, id: id) }
    public static func unlock(_ id: UUID) -> Self { Self(kind: .unlock, id: id) }
    public static func move(_ id: UUID, day: String, time: String?) -> Self { Self(kind: .move, id: id, day: day, time: time) }
    public static func link(_ id: UUID, workoutID: UUID) -> Self { Self(kind: .link, id: id, workoutID: workoutID) }
    public static func unlink(_ id: UUID) -> Self { Self(kind: .unlink, id: id) }
}

public struct TrainingBatch: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let baseRevision: Int
    public let actions: [TrainingAction]
    public let customExercises: [LiftVariant]?

    public init(id: UUID, baseRevision: Int, actions: [TrainingAction], customExercises: [LiftVariant]? = nil) {
        self.customExercises = customExercises
        self.id = id
        self.baseRevision = baseRevision
        self.actions = actions
    }
}

public struct TrainingError: Error, LocalizedError, Equatable, Sendable {
    public let code: String
    public let field: String
    public let message: String
    public var errorDescription: String? { message }
    public init(code: String, field: String, message: String) {
        self.code = code
        self.field = field
        self.message = message
    }
}

public struct TrainingPreview: Codable, Equatable, Sendable {
    public let digest: String
    public let baseRevision: Int
    public var created = 0
    public var updated = 0
    public var cancelled = 0
    public var skipped = 0
    public var affectedIDs: [UUID] = []
    public var watchChanges = 0
    public var requiresApproval = true
}

public struct TrainingReceipt: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let status: String
    public let revision: Int
    public let message: String?
    public let digest: String
    public let agentID: String
    // Preserve the submitted digest for idempotent retries, even after revision or undo.
    public internal(set) var appliedDigest: String?
}

public struct TrainingGrant: Codable, Equatable, Sendable {
    public let agentID: String
    public let programID: UUID
    public let throughDay: String
    public let actions: [String]
    public init(agentID: String, programID: UUID, throughDay: String, actions: [String]) {
        self.agentID = agentID
        self.programID = programID
        self.throughDay = throughDay
        self.actions = actions
    }
}

public struct TrainingOutcome: Codable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let day: String
    public let status: String
    public let workoutID: UUID?
}

public struct TrainingContext: Codable, Equatable, Sendable {
    public let revision: Int
    public let programs: [TrainingProgram]
    public let activities: [String]
    public let actions: [String]
    public let windowDays: Int
    public let capacity: Int?
    public let lastReconciledAt: Date?
    public let authorization: String?
    public let recent: [TrainingOutcome]
    public let upcoming: [TrainingOutcome]
    public let grant: TrainingGrant?
    public let lastHealthSync: Date?
}

public struct TrainingRequest: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID { batch.id }
    public let batch: TrainingBatch
    public let agentID: String
    public let digest: String
    public let submittedAt: Date
    // Older requests remain proposals. A new grant can never promote one to an autonomous edit.
    public let grantID: UUID?
}

struct TrainingUndo: Codable, Equatable, Sendable {
    let revision: Int
    let programs: [TrainingProgram]
    let before: [TrainingEntry]
    let created: [UUID]
    var previousLibrary: StrengthLibrary?
}

public struct TrainingCalendar: Codable, Equatable, Sendable {
    public internal(set) var revision = 0
    public internal(set) var programs: [TrainingProgram] = []
    public internal(set) var entries: [TrainingEntry] = []
    public internal(set) var capacity: Int?
    var externalCount: Int?
    public internal(set) var lastReconciledAt: Date?
    public internal(set) var authorization: String?
    public internal(set) var receipts: [TrainingReceipt] = []
    public internal(set) var grant: TrainingGrant?
    public internal(set) var agentGrants: [String: TelegraphGrant]?
    // An absent field in older calendars grants no HTTP access.
    var statusAccessGrantedAt: [String: Date]?

    public static func validAgentID(_ id: String) -> Bool {
        id.wholeMatch(of: /[a-zA-Z0-9._-]{1,64}/) != nil
    }

    func activeAgentGrant(_ agentID: String, now: Date) -> TelegraphGrant? {
        guard ownerID != nil, Self.validAgentID(agentID),
              let grant = agentGrants?[agentID], grant.agentID == agentID,
              grant.expiresAt.map({ now < $0 }) ?? true else { return nil }
        return grant
    }

    public func statusExpirations(now: Date = Date()) -> [String: Date] {
        (statusAccessGrantedAt ?? [:]).compactMapValues { start in
            let end = start.addingTimeInterval(24 * 3600)
            return start <= now && now < end ? end : nil
        }
    }

    public var canUndo: Bool { undo?.revision == revision }
    public internal(set) var ownerID: UUID?
    var library: StrengthLibrary?
    public var strengthLibrary: StrengthLibrary { library ?? StrengthLibrary() }
    var undo: TrainingUndo?
    var submitted: [String: PlannedWatchWorkout] = [:]
    public init() {}
}
