// WatchRun — Bounded offline targets and an identity shared with Apple Health.
// INVARIANT: The execution ID belongs to one recording. Only the prescribed slot ID links the calendar.
// WHY: Phone handoffs can be delayed or replayed while the Watch records independently.
import Foundation
import HealthKit

public struct WatchRunPlan: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let day: String
    public let timeZone: String
    public let steps: [PlannedWorkoutStep]

    public func isCurrent(at now: Date = .now) -> Bool {
        guard let zone = TimeZone(identifier: timeZone) else { return false }
        return day == BulkheadHealthCodec.dayString(from: now, timeZone: zone)
    }

    public static func upcoming(in calendar: TrainingCalendar, now: Date = .now) -> [Self] {
        let entries = calendar.entries.filter {
            guard $0.status == .planned, $0.workoutID == nil, $0.slot.activity == "running", !$0.slot.indoor,
                  let zone = TimeZone(identifier: $0.slot.timeZone), let date = $0.slot.date else { return false }
            var local = Calendar(identifier: .gregorian)
            local.timeZone = zone
            let start = local.startOfDay(for: now)
            return date >= start && date < (local.date(byAdding: .day, value: 7, to: start) ?? start)
        }.sorted { ($0.slot.day, $0.slot.time ?? "", $0.slot.order, $0.id.uuidString)
            < ($1.slot.day, $1.slot.time ?? "", $1.slot.order, $1.id.uuidString) }

        var budget = 9_000 // Leave room for the lift reservation in the same application context.
        var plans = [Self]()
        for entry in entries {
            guard let plan = Self(entry.slot), let bytes = try? JSONEncoder().encode(plan).count, bytes <= budget else { continue }
            plans.append(plan)
            budget -= bytes
            if plans.count == 7 { break }
        }
        return plans
    }

    public static func plan(for slot: TrainingSlot) -> Self? {
        Self(slot)
    }

    private init?(_ slot: TrainingSlot) {
        id = slot.id
        title = String(slot.title.prefix(70))
        day = slot.day
        timeZone = slot.timeZone
        var stages: [PlannedWorkoutStep] = []
        switch slot.kind {
        case .singleGoal:
            stages.append(slot.goal ?? .init())
        case .pacer:
            guard let distance = slot.distanceMeters, distance > 0,
                  let seconds = slot.durationSeconds, seconds > 0 else { return nil }
            let pace = seconds / distance * 1_000
            stages.append(.init(goalKind: .distanceMeters, goalValue: distance,
                                alertKind: .paceRangeSecondsPerKm, alertMin: pace, alertMax: pace))
        case .custom:
            if let start = slot.warmup { stages.append(start) }
            for block in slot.blocks {
                guard (1...64).contains(block.iterations), stages.count < 128 else { return nil }
                for _ in 0..<block.iterations {
                    stages.append(block.work)
                    if let recovery = block.recovery { stages.append(recovery) }
                }
            }
            if let end = slot.cooldown { stages.append(end) }
        }
        // Leave prescriptions that require other sensors or alerts to WorkoutKit.
        guard !stages.isEmpty, stages.count <= 128, stages.allSatisfy({ step in
            guard step.alertKind == nil || step.alertKind == .heartRateRange || step.alertKind == .paceRangeSecondsPerKm,
                  step.goalKind != .energyKcal else { return false }
            return step.goalKind == .open || (step.goalValue ?? 0) > 0
        }) else { return nil }
        steps = stages
    }

    fileprivate static let metadataKey = "BallastRunPlanID"

    static func planID(metadata: [String: Any]) -> UUID? {
        guard let raw = metadata[HKMetadataKeyExternalUUID] as? String, let id = UUID(uuidString: raw),
              metadata[HKMetadataKeySyncIdentifier] as? String == WatchRunRecord.syncID(id),
              let plan = metadata[metadataKey] as? String else { return nil }
        return UUID(uuidString: plan)
    }

    public static func planID(in workout: HKWorkout) -> UUID? {
        let cardioTypes: Set<HKWorkoutActivityType> = [.running, .cycling, .walking, .swimming]
        guard cardioTypes.contains(workout.workoutActivityType), let bundle = Bundle.main.bundleIdentifier,
              [bundle, bundle + ".watchkitapp"].contains(workout.sourceRevision.source.bundleIdentifier),
              let metadata = workout.metadata else { return nil }
        return planID(metadata: metadata)
    }
}

public struct WatchRunRecord: Codable, Sendable {
    public let id: UUID
    public let plan: WatchRunPlan?
    public let startedAt: Date
    public let includeRoute: Bool
    public let activityType: String?
    public let indoor: Bool?
    public private(set) var saving = false
    public private(set) var index = 0
    public private(set) var startSeconds = 0.0
    public private(set) var startMetres = 0.0

    public var resolvedActivity: String { activityType ?? "running" }
    public var isIndoor: Bool { indoor ?? false }

    public init(
        plan: WatchRunPlan?,
        includeRoute: Bool = false,
        activityType: String = "running",
        indoor: Bool = false,
        now: Date = .now
    ) {
        id = UUID()
        self.plan = plan
        self.includeRoute = includeRoute
        self.activityType = activityType == "running" ? nil : activityType
        self.indoor = indoor ? true : nil
        startedAt = now
    }

    public var current: PlannedWorkoutStep? {
        guard let steps = plan?.steps, steps.indices.contains(index) else { return nil }
        return steps[index]
    }

    public mutating func advance(seconds: Double, metres: Double, manual: Bool = false) -> Bool {
        guard !saving, let step = current, seconds.isFinite, metres.isFinite,
              seconds >= startSeconds, metres >= startMetres else { return false }
        if !manual {
            guard let goal = step.goalValue, goal > 0 else { return false }
            switch step.goalKind {
            case .timeSeconds: guard seconds - startSeconds >= goal else { return false }
            case .distanceMeters: guard metres - startMetres >= goal else { return false }
            default: return false
            }
        }
        index += 1
        startSeconds = seconds
        startMetres = metres
        return true
    }

    public mutating func beginFinish() -> Bool {
        guard !saving else { return false }
        saving = true
        return true
    }

    fileprivate static func syncID(_ id: UUID) -> String { "ballast.run." + id.uuidString.lowercased() }

    public var metadata: [String: Any] {
        var values: [String: Any] = [HKMetadataKeyExternalUUID: id.uuidString,
                                     HKMetadataKeySyncIdentifier: Self.syncID(id), HKMetadataKeySyncVersion: 1]
        values[WatchRunPlan.metadataKey] = plan?.id.uuidString
        return values
    }

    public func matches(metadata: [String: Any]) -> Bool {
        metadata[HKMetadataKeyExternalUUID] as? String == id.uuidString &&
            metadata[HKMetadataKeySyncIdentifier] as? String == Self.syncID(id) &&
            WatchRunPlan.planID(metadata: metadata) == plan?.id
    }
}
