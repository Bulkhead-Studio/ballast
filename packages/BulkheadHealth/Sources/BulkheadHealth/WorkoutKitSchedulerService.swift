// WorkoutKitSchedulerService — Translates PlannedWatchWorkout into validated WorkoutKit plans.
// INVARIANT: Validates supportsActivity/supportsGoal/supportsAlert before touching WorkoutScheduler;
// preserves PlannedWatchWorkout.id 1:1 on WorkoutPlan for deterministic listing & cancellation.
// WHY: Apple's native Watch Workout app owns cardio/running/circuits via WorkoutKit (0 custom GPS watch code).

import Foundation
import BulkheadCore
#if canImport(HealthKit) && canImport(WorkoutKit)
import HealthKit
import WorkoutKit

public enum WorkoutPlanValidationError: Error, Equatable, LocalizedError, Sendable {
    case unsupportedActivity(String)
    case unsupportedGoal(kind: String, activity: String)
    case unsupportedAlert(kind: String, activity: String)
    case missingGoalValue(step: String)
    case invalidAlertRange(step: String)
    case missingBlocksOrSteps
    case invalidIterations(Int)
    case missingPacerParameters
    case invalidPacerValues

    public var errorDescription: String? {
        switch self {
        case .unsupportedActivity(let activity):
            return "Activity '\(activity)' is not supported for this WorkoutKit plan type"
        case .unsupportedGoal(let kind, let activity):
            return "Goal '\(kind)' is not supported by WorkoutKit for '\(activity)'"
        case .unsupportedAlert(let kind, let activity):
            return "Alert '\(kind)' is not supported by WorkoutKit for '\(activity)'"
        case .missingGoalValue(let step):
            return "Step '\(step)' requires a positive goal value"
        case .invalidAlertRange(let step):
            return "Step '\(step)' has an invalid alert min/max range"
        case .missingBlocksOrSteps:
            return "Custom workout must define at least one interval block, warmup, or cooldown"
        case .invalidIterations(let count):
            return "Interval block iterations must be >= 1 (got \(count))"
        case .missingPacerParameters:
            return "Pacer workout requires both pacerDistanceMeters and pacerDurationSeconds"
        case .invalidPacerValues:
            return "Pacer distance and duration must both be > 0"
        }
    }
}

public struct ScheduledWatchPlanSummary: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let displayName: String
    public let activityType: String
    public let scheduledDate: Date?
    public let isComplete: Bool
    public let composition: WorkoutPlan?

    public init(
        id: UUID,
        displayName: String,
        activityType: String,
        scheduledDate: Date?,
        isComplete: Bool,
        composition: WorkoutPlan? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.activityType = activityType
        self.scheduledDate = scheduledDate
        self.isComplete = isComplete
        self.composition = composition
    }
}

public enum WatchSchedulerAuthState: String, Equatable, Sendable {
    case notDetermined
    case restricted
    case denied
    case authorized
    case unsupported
}

public enum WorkoutPlanBuilder: Sendable {
    public static func validate(_ planned: PlannedWatchWorkout) throws {
        _ = try buildWorkoutPlan(from: planned)
    }

    public static func buildWorkoutPlan(from planned: PlannedWatchWorkout) throws -> WorkoutPlan {
        guard let activity = HealthActivityTypeMapper.activityType(from: planned.activityType) else {
            throw WorkoutPlanValidationError.unsupportedActivity(planned.activityType)
        }
        let location: HKWorkoutSessionLocationType = planned.isIndoor ? .indoor : .outdoor

        switch planned.kind {
        case .custom:
            guard CustomWorkout.supportsActivity(activity) else {
                throw WorkoutPlanValidationError.unsupportedActivity(planned.activityType)
            }
            if planned.blocks.isEmpty && planned.warmup == nil && planned.cooldown == nil {
                throw WorkoutPlanValidationError.missingBlocksOrSteps
            }

            let warmup = try planned.warmup.map {
                try buildStep($0, label: "warmup", activity: activity, location: location)
            }
            let cooldown = try planned.cooldown.map {
                try buildStep($0, label: "cooldown", activity: activity, location: location)
            }

            var intervalBlocks: [IntervalBlock] = []
            intervalBlocks.reserveCapacity(planned.blocks.count)
            for (idx, block) in planned.blocks.enumerated() {
                guard block.iterations >= 1 else {
                    throw WorkoutPlanValidationError.invalidIterations(block.iterations)
                }
                let workStep = try buildStep(block.work, label: "block[\(idx)].work", activity: activity, location: location)
                var steps: [IntervalStep] = [IntervalStep(.work, step: workStep)]
                if let recovery = block.recovery {
                    let recoveryStep = try buildStep(recovery, label: "block[\(idx)].recovery", activity: activity, location: location)
                    steps.append(IntervalStep(.recovery, step: recoveryStep))
                }
                intervalBlocks.append(IntervalBlock(steps: steps, iterations: block.iterations))
            }

            let custom = CustomWorkout(
                activity: activity,
                location: location,
                displayName: planned.displayName,
                warmup: warmup,
                blocks: intervalBlocks,
                cooldown: cooldown
            )
            return WorkoutPlan(.custom(custom), id: planned.id)

        case .singleGoal:
            guard SingleGoalWorkout.supportsActivity(activity) else {
                throw WorkoutPlanValidationError.unsupportedActivity(planned.activityType)
            }
            let step = planned.singleGoal ?? PlannedWorkoutStep(goalKind: .open)
            guard step.alertKind == nil, step.alertMin == nil, step.alertMax == nil else {
                throw WorkoutPlanValidationError.unsupportedAlert(kind: "Use a custom interval for alerts", activity: planned.activityType)
            }
            let goal = try buildGoal(step, label: "singleGoal")
            guard SingleGoalWorkout.supportsGoal(goal, activity: activity, location: location) else {
                throw WorkoutPlanValidationError.unsupportedGoal(kind: step.goalKind.rawValue, activity: planned.activityType)
            }
            let single = SingleGoalWorkout(activity: activity, location: location, goal: goal)
            return WorkoutPlan(.goal(single), id: planned.id)

        case .pacer:
            guard PacerWorkout.supportsActivity(activity) else {
                throw WorkoutPlanValidationError.unsupportedActivity(planned.activityType)
            }
            guard let distanceMeters = planned.pacerDistanceMeters,
                  let durationSeconds = planned.pacerDurationSeconds else {
                throw WorkoutPlanValidationError.missingPacerParameters
            }
            guard distanceMeters > 0, durationSeconds > 0 else {
                throw WorkoutPlanValidationError.invalidPacerValues
            }
            let pacer = PacerWorkout(
                activity: activity,
                location: location,
                distance: Measurement(value: distanceMeters, unit: .meters),
                time: Measurement(value: durationSeconds, unit: .seconds)
            )
            return WorkoutPlan(.pacer(pacer), id: planned.id)
        }
    }

    private static func buildStep(
        _ step: PlannedWorkoutStep,
        label: String,
        activity: HKWorkoutActivityType,
        location: HKWorkoutSessionLocationType
    ) throws -> WorkoutStep {
        let goal = try buildGoal(step, label: label)
        guard CustomWorkout.supportsGoal(goal, activity: activity, location: location) else {
            throw WorkoutPlanValidationError.unsupportedGoal(
                kind: step.goalKind.rawValue,
                activity: HealthActivityTypeMapper.canonicalName(for: activity)
            )
        }

        let alert = try buildAlert(step, label: label)
        if let alert, !CustomWorkout.supportsAlert(alert, activity: activity, location: location) {
            throw WorkoutPlanValidationError.unsupportedAlert(
                kind: step.alertKind?.rawValue ?? "unknown",
                activity: HealthActivityTypeMapper.canonicalName(for: activity)
            )
        }

        #if os(iOS) || os(watchOS)
        return WorkoutStep(goal: goal, alert: alert, displayName: step.displayName)
        #else
        return WorkoutStep(goal: goal, alert: alert)
        #endif
    }

    private static func buildGoal(_ step: PlannedWorkoutStep, label: String) throws -> WorkoutGoal {
        switch step.goalKind {
        case .open:
            return .open
        case .timeSeconds:
            guard let seconds = step.goalValue, seconds > 0 else {
                throw WorkoutPlanValidationError.missingGoalValue(step: label)
            }
            return .time(seconds, .seconds)
        case .distanceMeters:
            guard let meters = step.goalValue, meters > 0 else {
                throw WorkoutPlanValidationError.missingGoalValue(step: label)
            }
            return .distance(meters, .meters)
        case .energyKcal:
            guard let kcal = step.goalValue, kcal > 0 else {
                throw WorkoutPlanValidationError.missingGoalValue(step: label)
            }
            return .energy(kcal, .kilocalories)
        }
    }

    private static func buildAlert(_ step: PlannedWorkoutStep, label: String) throws -> (any WorkoutAlert)? {
        guard let kind = step.alertKind else { return nil }
        switch kind {
        case .heartRateZone:
            guard let zoneRaw = step.alertMin ?? step.alertMax else {
                throw WorkoutPlanValidationError.invalidAlertRange(step: label)
            }
            guard let zone = Int(exactly: zoneRaw), (1...5).contains(zone) else {
                throw WorkoutPlanValidationError.invalidAlertRange(step: label)
            }
            return HeartRateZoneAlert(zone: zone)

        case .heartRateRange:
            guard let low = step.alertMin, let high = step.alertMax, low > 0, high >= low else {
                throw WorkoutPlanValidationError.invalidAlertRange(step: label)
            }
            let lower = Measurement(value: low, unit: WorkoutAlertMetric.countPerMinute)
            let upper = Measurement(value: high, unit: WorkoutAlertMetric.countPerMinute)
            return HeartRateRangeAlert(target: lower...upper)

        case .paceRangeSecondsPerKm:
            guard let first = step.alertMin, let second = step.alertMax, first > 0, second > 0 else {
                throw WorkoutPlanValidationError.invalidAlertRange(step: label)
            }
            // Faster pace (smaller s/km) produces higher speed (m/s).
            let fastPace = min(first, second)
            let slowPace = max(first, second)
            let lowerSpeed = Measurement(value: 1000.0 / slowPace, unit: UnitSpeed.metersPerSecond)
            let upperSpeed = Measurement(value: 1000.0 / fastPace, unit: UnitSpeed.metersPerSecond)
            return SpeedRangeAlert(target: lowerSpeed...upperSpeed, metric: .current)

        case .powerRangeWatts:
            guard let low = step.alertMin, let high = step.alertMax, low > 0, high >= low else {
                throw WorkoutPlanValidationError.invalidAlertRange(step: label)
            }
            let lower = Measurement(value: low, unit: UnitPower.watts)
            let upper = Measurement(value: high, unit: UnitPower.watts)
            return PowerRangeAlert(target: lower...upper, metric: .current)

        case .cadenceRange:
            guard let low = step.alertMin, let high = step.alertMax, low > 0, high >= low else {
                throw WorkoutPlanValidationError.invalidAlertRange(step: label)
            }
            let lower = Measurement(value: low, unit: WorkoutAlertMetric.countPerMinute)
            let upper = Measurement(value: high, unit: WorkoutAlertMetric.countPerMinute)
            return CadenceRangeAlert(target: lower...upper)
        }
    }

    public static func scheduleDateComponents(for date: Date, calendar: Calendar = .current) -> DateComponents {
        calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    }
}

public protocol WatchWorkoutScheduling: Sendable {
    func isSupported() -> Bool
    func authorizationState() async -> WatchSchedulerAuthState
    func requestAuthorization() async -> WatchSchedulerAuthState
    func schedule(_ planned: PlannedWatchWorkout) async throws -> WorkoutPlan
    func remove(_ planned: PlannedWatchWorkout) async throws
    func scheduledPlans() async -> [ScheduledWatchPlanSummary]
    var capacity: Int { get }
}

public struct LiveWorkoutKitScheduler: WatchWorkoutScheduling {
    public init() {}

    public func isSupported() -> Bool {
        WorkoutScheduler.isSupported
    }

    public func authorizationState() async -> WatchSchedulerAuthState {
        guard WorkoutScheduler.isSupported else { return .unsupported }
        let state = await WorkoutScheduler.shared.authorizationState
        return mapAuthState(state)
    }

    public func requestAuthorization() async -> WatchSchedulerAuthState {
        guard WorkoutScheduler.isSupported else { return .unsupported }
        let state = await WorkoutScheduler.shared.requestAuthorization()
        return mapAuthState(state)
    }

    public func schedule(_ planned: PlannedWatchWorkout) async throws -> WorkoutPlan {
        let plan = try WorkoutPlanBuilder.buildWorkoutPlan(from: planned)
        let dc = WorkoutPlanBuilder.scheduleDateComponents(for: planned.scheduledFor)
        await WorkoutScheduler.shared.schedule(plan, at: dc)
        return plan
    }

    public func remove(_ planned: PlannedWatchWorkout) async throws {
        guard WorkoutScheduler.isSupported else { return }
        let rows = await WorkoutScheduler.shared.scheduledWorkouts
        for row in rows where row.plan.id == planned.id {
            guard let date = Calendar.current.date(from: row.date),
                  Calendar.current.isDate(date, equalTo: planned.scheduledFor, toGranularity: .minute) else { continue }
            await WorkoutScheduler.shared.remove(row.plan, at: row.date)
        }
    }

    public func scheduledPlans() async -> [ScheduledWatchPlanSummary] {
        guard WorkoutScheduler.isSupported else { return [] }
        let scheduled = await WorkoutScheduler.shared.scheduledWorkouts
        return scheduled.map { entry in
            let title: String
            let activity: HKWorkoutActivityType
            switch entry.plan.workout {
            case .custom(let custom):
                title = custom.displayName ?? HealthActivityTypeMapper.canonicalName(for: custom.activity)
                activity = custom.activity
            case .goal(let single):
                title = HealthActivityTypeMapper.canonicalName(for: single.activity).capitalized
                activity = single.activity
            case .pacer(let pacer):
                title = "Pacer \(HealthActivityTypeMapper.canonicalName(for: pacer.activity).capitalized)"
                activity = pacer.activity
            case .swimBikeRun(let multi):
                title = multi.displayName ?? "Multisport"
                activity = entry.plan.workout.activity
            @unknown default:
                title = "Workout"
                activity = entry.plan.workout.activity
            }
            return ScheduledWatchPlanSummary(
                id: entry.plan.id,
                displayName: title,
                activityType: HealthActivityTypeMapper.canonicalName(for: activity),
                scheduledDate: Calendar.current.date(from: entry.date),
                isComplete: entry.complete,
                composition: entry.plan
            )
        }
    }

    public var capacity: Int { WorkoutScheduler.maxAllowedScheduledWorkoutCount }

    #if os(watchOS)
    /// Native 1-tap launch into Apple Watch's Workout app (verified watchOS-only in iPhoneOS27.2.sdk).
    public func openInWatchWorkoutApp(_ planned: PlannedWatchWorkout) async throws {
        let plan = try WorkoutPlanBuilder.buildWorkoutPlan(from: planned)
        try await plan.openInWorkoutApp()
    }
    #endif

    private func mapAuthState(_ state: WorkoutScheduler.AuthorizationState) -> WatchSchedulerAuthState {
        switch state {
        case .authorized: return .authorized
        case .restricted: return .restricted
        case .denied: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }
}

/// Retires WorkoutKit scheduling in favor of Ballast Watch while silently retracting any legacy
/// Ballast-managed WorkoutKit rows if WorkoutKit was previously authorized. Never prompts or schedules.
public struct BallastWatchOwnedScheduler: WatchWorkoutScheduling {
    public init() {}

    public func isSupported() -> Bool { false }

    public func authorizationState() async -> WatchSchedulerAuthState {
        guard WorkoutScheduler.isSupported else { return .unsupported }
        let state = await WorkoutScheduler.shared.authorizationState
        guard state == .authorized else { return .unsupported }
        let rows = await WorkoutScheduler.shared.scheduledWorkouts
        return rows.isEmpty ? .unsupported : .authorized
    }

    public func requestAuthorization() async -> WatchSchedulerAuthState { .unsupported }

    public func schedule(_ planned: PlannedWatchWorkout) async throws -> WorkoutPlan {
        throw CocoaError(.featureUnsupported)
    }

    public func remove(_ planned: PlannedWatchWorkout) async throws {
        try await LiveWorkoutKitScheduler().remove(planned)
    }

    public func scheduledPlans() async -> [ScheduledWatchPlanSummary] {
        await LiveWorkoutKitScheduler().scheduledPlans()
    }

    public var capacity: Int { 0 }
}

/// Processes agent-written `PlannedWatchWorkout` files in `inbox/planned-workouts/` and synchronizes
/// them with Apple Watch `WorkoutScheduler` (scheduling `.pending` and removing `.cancelled`).
public struct InboxSyncReport: Equatable, Sendable {
    public let scheduledIDs: [UUID]
    public let cancelledIDs: [UUID]
    public let failedIDs: [UUID: String]

    public init(scheduledIDs: [UUID] = [], cancelledIDs: [UUID] = [], failedIDs: [UUID: String] = [:]) {
        self.scheduledIDs = scheduledIDs
        self.cancelledIDs = cancelledIDs
        self.failedIDs = failedIDs
    }
}

#endif
