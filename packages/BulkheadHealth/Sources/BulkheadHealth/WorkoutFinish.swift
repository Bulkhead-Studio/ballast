// WorkoutFinish — A minimal completion signal for a receiver or a local reviewer.
// INVARIANT: Phone, Watch and Health use the same execution UUID. No targets or vitals leave in this signal.
// WHY: A linked Health workout can arrive before or after the final set batch.
import Foundation

public struct WorkoutFinish: Codable, Equatable, Sendable, Identifiable {
    public enum Sport: String, Codable, Sendable { case strength, run }
    public let id: UUID
    public let finishedAt: Date
    public let sport: Sport
    public let sessionID: UUID?
    public let hevyWorkoutID: String?
    public let title: String?
    public let workingSets: Int?
    public let tonnageKg: Double?

    public init(
        id: UUID,
        finishedAt: Date,
        sport: Sport,
        sessionID: UUID? = nil,
        hevyWorkoutID: String? = nil,
        title: String? = nil,
        workingSets: Int? = nil,
        tonnageKg: Double? = nil
    ) {
        self.id = id
        self.finishedAt = finishedAt
        self.sport = sport
        self.sessionID = sessionID
        self.hevyWorkoutID = hevyWorkoutID
        self.title = title
        self.workingSets = workingSets
        self.tonnageKg = tonnageKg
    }

    public init?(_ workout: WorkoutDeltaRecord, hevy: HevyWorkoutRecord? = nil) {
        guard workout.end > workout.start else { return nil }
        let kind: Sport
        switch workout.activityType {
        case "running": kind = .run
        case "strength_training", "functional_strength", "strength": kind = .strength
        default: return nil
        }
        self.init(
            id: workout.externalUUID,
            finishedAt: workout.end,
            sport: kind,
            sessionID: hevy?.linkedSessionID ?? workout.trainingPlanID,
            hevyWorkoutID: hevy?.id,
            title: hevy?.title ?? workout.workoutPlanName,
            workingSets: hevy?.workingSetCount,
            tonnageKg: hevy.map { ($0.totalTonnageKg * 10.0).rounded() / 10.0 }
        )
    }

    public init?(_ entry: TrainingEntry) {
        guard let log = entry.lift, let end = log.finishedAt, entry.status == .completed,
              log.rows.contains(where: { $0.performance != nil }) else { return nil }
        self.init(id: log.id, finishedAt: end, sport: .strength, sessionID: entry.id, title: entry.slot.title)
    }

    public static func from(hevy: HevyWorkoutRecord, healthWorkoutID: UUID? = nil) -> WorkoutFinish? {
        guard let executionID = healthWorkoutID ?? hevy.linkedHealthWorkoutID ?? UUID(uuidString: hevy.id) else {
            return nil
        }
        return WorkoutFinish(
            id: executionID,
            finishedAt: hevy.endTime,
            sport: .strength,
            sessionID: hevy.linkedSessionID,
            hevyWorkoutID: hevy.id,
            title: hevy.title,
            workingSets: hevy.workingSetCount,
            tonnageKg: (hevy.totalTonnageKg * 10.0).rounded() / 10.0
        )
    }
}

struct WorkoutDeliveryState: Codable, Sendable {
    var pending: [PendingWebhookDelivery] = []
    var reviews: [WorkoutFinish] = []
    var seen: [UUID: Date] = [:]
    var through = Date.distantPast

    // Evict by time and reject out-of-window replays rather than reawakening old automations.
    mutating func remember(_ event: WorkoutFinish) -> Bool {
        guard event.finishedAt > through, seen[event.id] == nil else { return false }
        seen[event.id] = event.finishedAt
        if seen.count > 1024, let oldest = seen.values.min() {
            through = oldest
            seen = seen.filter { $0.value > oldest }
        }
        return true
    }
}
