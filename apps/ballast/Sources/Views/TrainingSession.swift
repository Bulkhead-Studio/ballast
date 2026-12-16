// TrainingSession — One chronological schedule across Ballast and WorkoutKit.
// INVARIANT: Only an identical plan ID and scheduled minute identify the same occurrence.
// WHY: A programme can repeat a session and include different activities on the same day.

import Foundation
import BulkheadHealth

struct TrainingSession: Identifiable {
    struct ID: Hashable {
        let planID: UUID
        let minute: Date?

        init(_ planID: UUID, _ date: Date?) {
            self.planID = planID
            minute = date.flatMap { Calendar.current.dateInterval(of: .minute, for: $0)?.start }
        }
    }

    let id: ID
    let title: String
    let activity: String
    let status: PlannedWorkoutStatus
    let slot: TrainingSlot?
    let delivery: TrainingDelivery

    var deliveryLabel: String {
        if status == .scheduled { return "Scheduled" }
        if let slot, slot.time == nil { return "Needs time" }
        switch delivery {
        case .capacity: return "Watch full"
        case .outsideWindow: return "Outside 7 days"
        case .unavailable: return "Unavailable"
        case .unconfirmed, .scheduled: return "Unconfirmed"
        default: return "Pending"
        }
    }

    func isUpcoming(at now: Date) -> Bool {
        guard let date = id.minute, status == .pending || status == .scheduled else { return false }
        if let slot, slot.time == nil {
            return slot.day >= BulkheadHealthCodec.dayString(from: now, timeZone: TimeZone(identifier: slot.timeZone) ?? .current)
        }
        return Calendar.current.compare(date, to: now, toGranularity: .minute) != .orderedAscending
    }

    // A stale Watch copy can still appear scheduled after a skip, cancellation or finish.
    // Retain those matching calendar rows through the merge, then check isUpcoming.
    static func upcomingSchedule(entries: [TrainingEntry], watch: [ScheduledWatchPlanSummary],
                                 features: BallastFeatures) -> [Self] {
        let scheduled = features.running ? watch : []
        let ids = Set(scheduled.map(\.id))
        let candidates = entries.filter { features.allows($0.slot) && ($0.status == .planned || ids.contains($0.id)) }
        return schedule(entries: candidates, watch: scheduled)
    }

    static func schedule(entries: [TrainingEntry], watch: [ScheduledWatchPlanSummary]) -> [Self] {
        var rows: [ID: Self] = [:]
        let occurrences = Dictionary(grouping: watch) { ID($0.id, $0.scheduledDate) }
        for item in watch {
            let id = ID(item.id, item.scheduledDate)
            rows[id] = Self(id: id, title: item.displayName, activity: item.activityType,
                            status: item.isComplete ? .completed : .scheduled, slot: nil, delivery: .scheduled)
        }
        for entry in entries {
            let slot = entry.slot
            let id = ID(slot.id, slot.date)
            if entry.status == .cancelled || entry.status == .skipped {
                rows[id] = nil
                continue
            }
            let status: PlannedWorkoutStatus
            if entry.status == .completed || rows[id]?.status == .completed {
                status = .completed
            } else if entry.delivery == .scheduled, let plan = slot.watchPlan,
                      let matches = occurrences[id], matches.count == 1, matches[0].matches(plan) {
                status = .scheduled
            } else {
                status = .pending
            }
            rows[id] = Self(id: id, title: slot.title, activity: slot.activity, status: status, slot: slot, delivery: entry.delivery)
        }
        return rows.values.sorted {
            let a = $0.orderKey, b = $1.orderKey
            return a < b
        }
    }

    private var orderKey: (Date, Int, String) {
        var instant = id.minute ?? .distantFuture
        if let slot, slot.time == nil, let zone = TimeZone(identifier: slot.timeZone) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            instant = calendar.dateInterval(of: .day, for: instant)?.end.addingTimeInterval(-1) ?? instant
        }
        return (instant, slot?.order ?? 0, id.planID.uuidString)
    }
}
