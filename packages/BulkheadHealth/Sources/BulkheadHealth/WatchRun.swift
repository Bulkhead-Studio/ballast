// WatchRun — Bounded offline cardio targets and an identity shared with Apple Health.
// INVARIANT: The execution ID belongs to one recording. Only the prescribed slot ID links the calendar.
// WHY: Ballast Watch owns cardio recording phone-free and reconciles finished workouts in Apple Health.
import Foundation
import HealthKit

public struct WatchRunPlan: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let day: String
    public let timeZone: String
    public let steps: [PlannedWorkoutStep]
    public let activity: String?
    public let indoor: Bool?
    public let time: String?

    public var resolvedActivity: String { activity ?? "running" }
    public var isIndoor: Bool { indoor ?? false }

    public var symbolName: String {
        switch resolvedActivity {
        case "cycling": "bicycle"
        case "walking": "figure.walk"
        case "swimming": "figure.pool.swim"
        default: isIndoor ? "figure.run.treadmill" : "figure.run"
        }
    }

    public var activityLabel: String {
        switch resolvedActivity {
        case "cycling": isIndoor ? "Indoor Ride" : "Outdoor Ride"
        case "walking": isIndoor ? "Indoor Walk" : "Outdoor Walk"
        case "swimming": isIndoor ? "Pool Swim" : "Open Water"
        default: isIndoor ? "Indoor Run" : "Outdoor Run"
        }
    }

    public var shortSummary: String {
        guard !steps.isEmpty else { return "Open" }
        if steps.count == 1, let only = steps.first {
            let base = Self.stepGoalSummary(only)
            if let alert = Self.stepAlertSummary(only) {
                return "\(base) · \(alert)"
            }
            return base
        }
        return "\(steps.count) steps"
    }

    public static func canonicalCardioActivity(_ raw: String) -> String? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "running", "trail_running", "track_running": "running"
        case "cycling", "indoor_cycling": "cycling"
        case "walking": "walking"
        case "swimming", "pool_swimming", "open_water_swimming": "swimming"
        default: nil
        }
    }

    public func isCurrent(at now: Date = .now) -> Bool {
        guard let zone = TimeZone(identifier: timeZone) else { return false }
        return day == BulkheadHealthCodec.dayString(from: now, timeZone: zone)
    }

    public func dayOffset(from now: Date = .now) -> Int? {
        guard let zone = TimeZone(identifier: timeZone),
              let targetDate = BulkheadHealthCodec.date(fromDayString: day, timeZone: zone) else { return nil }
        var local = Calendar(identifier: .gregorian)
        local.timeZone = zone
        let todayStart = local.startOfDay(for: now)
        let targetStart = local.startOfDay(for: targetDate)
        return local.dateComponents([.day], from: todayStart, to: targetStart).day
    }

    public static func upcoming(in calendar: TrainingCalendar, now: Date = .now) -> [Self] {
        let entries = calendar.entries.filter {
            guard $0.status == .planned, $0.workoutID == nil,
                  Self.canonicalCardioActivity($0.slot.activity) != nil,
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
        guard let canonical = Self.canonicalCardioActivity(slot.activity) else { return nil }
        id = slot.id
        title = String(slot.title.prefix(70))
        day = slot.day
        timeZone = slot.timeZone
        activity = canonical == "running" ? nil : canonical
        let resolvedIndoor = slot.indoor || slot.activity.lowercased() == "indoor_cycling" || slot.activity.lowercased() == "pool_swimming"
        indoor = resolvedIndoor ? true : nil
        time = slot.time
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
        guard !stages.isEmpty, stages.count <= 128, stages.allSatisfy(Self.isSupportedStep) else { return nil }
        steps = stages
    }

    private static func isSupportedStep(_ step: PlannedWorkoutStep) -> Bool {
        if step.goalKind != .open, (step.goalValue ?? 0) <= 0 {
            return false
        }
        guard let alert = step.alertKind else { return true }
        switch alert {
        case .heartRateZone:
            guard let raw = step.alertMin ?? step.alertMax, let z = Int(exactly: raw), (1...5).contains(z) else { return false }
            return true
        case .heartRateRange, .powerRangeWatts, .cadenceRange:
            guard let low = step.alertMin, let high = step.alertMax, low > 0, high >= low else { return false }
            return true
        case .paceRangeSecondsPerKm:
            guard let first = step.alertMin, let second = step.alertMax, first > 0, second > 0 else { return false }
            return true
        }
    }

    private static func stepGoalSummary(_ step: PlannedWorkoutStep) -> String {
        switch step.goalKind {
        case .open:
            return "Open"
        case .timeSeconds:
            let sec = Int((step.goalValue ?? 0).rounded())
            if sec >= 3600 { return String(format: "%dh %dm", sec / 3600, (sec % 3600) / 60) }
            if sec % 60 == 0 { return "\(sec / 60) min" }
            return String(format: "%d:%02d", sec / 60, sec % 60)
        case .distanceMeters:
            let m = step.goalValue ?? 0
            if m >= 1000 { return String(format: "%.1f km", m / 1000) }
            return "\(Int(m.rounded())) m"
        case .energyKcal:
            return "\(Int((step.goalValue ?? 0).rounded())) kcal"
        }
    }

    private static func stepAlertSummary(_ step: PlannedWorkoutStep) -> String? {
        guard let kind = step.alertKind else { return nil }
        switch kind {
        case .heartRateZone:
            guard let raw = step.alertMin ?? step.alertMax else { return nil }
            return "Z\(Int(raw.rounded()))"
        case .heartRateRange:
            guard let low = step.alertMin, let high = step.alertMax else { return nil }
            return "\(Int(low.rounded()))–\(Int(high.rounded())) bpm"
        case .paceRangeSecondsPerKm:
            guard let a = step.alertMin, let b = step.alertMax else { return nil }
            let fast = min(a, b), slow = max(a, b)
            return fast == slow ? "\(clock(fast))/km" : "\(clock(fast))–\(clock(slow))"
        case .powerRangeWatts:
            guard let low = step.alertMin, let high = step.alertMax else { return nil }
            return "\(Int(low.rounded()))–\(Int(high.rounded())) W"
        case .cadenceRange:
            guard let low = step.alertMin, let high = step.alertMax else { return nil }
            return "\(Int(low.rounded()))–\(Int(high.rounded())) spm"
        }
    }

    private static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1_000_000 else { return "–:––" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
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
    public private(set) var startKcal = 0.0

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

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        plan = try c.decodeIfPresent(WatchRunPlan.self, forKey: .plan)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        includeRoute = try c.decode(Bool.self, forKey: .includeRoute)
        activityType = try c.decodeIfPresent(String.self, forKey: .activityType)
        indoor = try c.decodeIfPresent(Bool.self, forKey: .indoor)
        saving = try c.decodeIfPresent(Bool.self, forKey: .saving) ?? false
        index = try c.decodeIfPresent(Int.self, forKey: .index) ?? 0
        startSeconds = try c.decodeIfPresent(Double.self, forKey: .startSeconds) ?? 0.0
        startMetres = try c.decodeIfPresent(Double.self, forKey: .startMetres) ?? 0.0
        startKcal = try c.decodeIfPresent(Double.self, forKey: .startKcal) ?? 0.0
    }

    public var current: PlannedWorkoutStep? {
        guard let steps = plan?.steps, steps.indices.contains(index) else { return nil }
        return steps[index]
    }

    public var nextStep: PlannedWorkoutStep? {
        guard let steps = plan?.steps, steps.indices.contains(index + 1) else { return nil }
        return steps[index + 1]
    }

    public var totalSteps: Int { plan?.steps.count ?? 0 }

    public mutating func advance(
        seconds: Double,
        metres: Double,
        activeKcal: Double = 0,
        manual: Bool = false
    ) -> Bool {
        guard !saving, let step = current, seconds.isFinite, metres.isFinite, activeKcal.isFinite else { return false }
        if !manual {
            guard let goal = step.goalValue, goal > 0 else { return false }
            switch step.goalKind {
            case .timeSeconds: guard seconds >= startSeconds, seconds - startSeconds >= goal else { return false }
            case .distanceMeters: guard metres >= startMetres, metres - startMetres >= goal else { return false }
            case .energyKcal: guard activeKcal >= startKcal, activeKcal - startKcal >= goal else { return false }
            case .open: return false
            }
        }
        index += 1
        startSeconds = max(startSeconds, seconds)
        startMetres = max(startMetres, metres)
        startKcal = max(startKcal, activeKcal)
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
