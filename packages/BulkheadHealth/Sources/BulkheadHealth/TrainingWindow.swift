// TrainingWindow — Project the next seven local calendar days into the device's finite schedule.
// INVARIANT: Remove only managed occurrences, then re-read capacity and verify additions.
// WHY: WorkoutScheduler has no success return. Never confuse submission with confirmation.

import Foundation
import WorkoutKit

extension TrainingCalendar {
    public func manages(_ row: ScheduledWatchPlanSummary) -> Bool {
        guard let date = row.scheduledDate else { return false }
        let last = submitted[row.id.uuidString]?.scheduledFor
        if let last, Calendar.current.isDate(last, equalTo: date, toGranularity: .minute) { return true }
        guard let entry = entries.first(where: { $0.id == row.id }), let plan = entry.slot.watchPlan else { return false }
        return Calendar.current.isDate(plan.scheduledFor, equalTo: date, toGranularity: .minute)
    }

    // Preview and delivery use the same order. Reserve space for unmanaged rows.
    func watchTargets(now: Date) -> [UUID: PlannedWatchWorkout] {
        let limit = max(0, (capacity ?? Int.max) - (externalCount ?? 0))
        let candidates = entries.compactMap { entry -> PlannedWatchWorkout? in
            guard entry.status == .planned, let plan = entry.slot.watchPlan,
                  entry.slot.inWindow(now: now, date: plan.scheduledFor),
                  entry.delivery == .scheduled || !plan.hasPassed(now) else { return nil }
            return plan
        }.sorted {
            let lhs = $0.scheduledFor < now ? 1 : 0
            let rhs = $1.scheduledFor < now ? 1 : 0
            return (lhs, $0.scheduledFor, $0.id.uuidString) < (rhs, $1.scheduledFor, $1.id.uuidString)
        }
        return Dictionary(uniqueKeysWithValues: candidates.prefix(limit).map { ($0.id, $0) })
    }
}

private extension TrainingSlot {
    func inWindow(now: Date, date: Date) -> Bool {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = TimeZone(identifier: timeZone) ?? .current
        let start = local.startOfDay(for: now)
        return date >= start && date < (local.date(byAdding: .day, value: 7, to: start) ?? start)
    }
}

struct TrainingWindow {
    let router: BallastCommandRouter
    let scheduler: any WatchWorkoutScheduling

    func reconcile(_ original: TrainingCalendar, snapshot: Data?, access: WatchSchedulerAuthState,
                   rows: [ScheduledWatchPlanSummary], now: Date, runningEnabled: Bool) async throws -> InboxSyncReport {
        var snapshot = snapshot
        if !scheduler.isSupported() {
            var calendar = original
            calendar.authorization = WatchSchedulerAuthState.unsupported.rawValue
            calendar.capacity = 0
            calendar.externalCount = 0
            for i in calendar.entries.indices {
                calendar.entries[i].delivery = .notApplicable
            }
            var removed = Set<UUID>()
            var failures: [UUID: String] = [:]
            if !original.submitted.isEmpty && access == .authorized {
                let candidates = Dictionary(grouping: rows.filter(original.manages), by: \.id)
                for (id, matches) in candidates {
                    let prior = calendar.submitted[id.uuidString]
                    var cleanup = Set<DateComponents>()
                    for row in matches {
                        try Task.checkCancellation()
                        guard let when = row.scheduledDate else { continue }
                        guard cleanup.insert(WorkoutPlanBuilder.scheduleDateComponents(for: when)).inserted else { continue }
                        guard let previous = prior ?? calendar.entries.first(where: { $0.id == id })?.slot.prescription(at: when) else { continue }
                        do {
                            try await scheduler.remove(previous.at(when))
                            removed.insert(id)
                        } catch { failures[id] = error.localizedDescription }
                    }
                }
                let current = removed.isEmpty ? rows : await scheduler.scheduledPlans()
                let remaining = Set(current.filter(original.manages).map(\.id))
                for key in calendar.submitted.keys where !remaining.contains(where: { $0.uuidString == key }) {
                    calendar.submitted[key] = nil
                }
                let gone = removed.subtracting(remaining)
                for id in removed where !gone.contains(id) {
                    failures[id] = "Apple still reports the previous occurrence."
                }
                if calendar != original || !removed.isEmpty {
                    calendar.lastReconciledAt = now
                    try router.persist(calendar, replacingData: snapshot)
                }
                return InboxSyncReport(scheduledIDs: [], cancelledIDs: Array(gone), failedIDs: failures)
            }
            if !original.submitted.isEmpty {
                calendar.submitted = [:]
            }
            if calendar != original { try router.persist(calendar, replacingData: snapshot) }
            return InboxSyncReport()
        }

        var calendar = original
        calendar.authorization = access.rawValue
        calendar.capacity = max(0, scheduler.capacity)
        calendar.externalCount = rows.filter { !original.manages($0) }.count
        // This projection only owns WorkoutKit. Disabling it retracts our occurrences, not the programme.
        let desired = runningEnabled ? calendar.watchTargets(now: now) : [:]
        for i in calendar.entries.indices {
            let entry = calendar.entries[i]
            guard runningEnabled, entry.status == .planned, let plan = entry.slot.watchPlan else {
                calendar.entries[i].delivery = .notApplicable
                continue
            }
            if !entry.slot.inWindow(now: now, date: plan.scheduledFor) || (plan.hasPassed(now) && !rows.contains(where: { $0.matches(plan) })) {
                calendar.entries[i].delivery = .outsideWindow
            } else {
                calendar.entries[i].delivery = access == .authorized ? .capacity : .unavailable
            }
        }
        guard access == .authorized else {
            if calendar != original { try router.persist(calendar, replacingData: snapshot) }
            return InboxSyncReport()
        }
        let targets = desired.values.sorted { ($0.scheduledFor, $0.id.uuidString) < ($1.scheduledFor, $1.id.uuidString) }
        let candidates = Dictionary(grouping: rows.filter(original.manages), by: \.id)
        var removed = Set<UUID>()

        var failures: [UUID: String] = [:]
        for (id, matches) in candidates {
            let prior = calendar.submitted[id.uuidString]
            var cleanup = Set<DateComponents>()
            for row in matches {
                try Task.checkCancellation()
                guard let when = row.scheduledDate else { continue }
                if let target = desired[id], row.matches(target),
                   matches.filter({ $0.matches(target) }).count == 1,
                   prior == nil || prior?.samePrescription(as: target) == true || prior?.scheduledFor != target.scheduledFor { continue }
                guard cleanup.insert(WorkoutPlanBuilder.scheduleDateComponents(for: when)).inserted else { continue }
                guard let previous = prior ?? calendar.entries.first(where: { $0.id == id })?.slot.prescription(at: when) else { continue }
                do {
                    try await scheduler.remove(previous.at(when))
                    removed.insert(id)
                } catch { failures[id] = error.localizedDescription }
            }
        }
        var current = removed.isEmpty ? rows : await scheduler.scheduledPlans()
        let remaining = Set(current.filter(original.manages).map(\.id))
        for key in calendar.submitted.keys where !remaining.contains(where: { $0.uuidString == key }) {
            calendar.submitted[key] = nil
        }
        let toAdd = targets.filter { !remaining.contains($0.id) && !$0.hasPassed(now) }.prefix(max(0, scheduler.capacity - current.count))
        for plan in toAdd { calendar.submitted[plan.id.uuidString] = plan }
        // Retain the exact parameters across process death, including same-minute prescription edits.
        if calendar.submitted != original.submitted {
            snapshot = try router.persist(calendar, replacingData: snapshot)
        }
        var attempted = Set<UUID>()
        for plan in toAdd {
            try Task.checkCancellation()
            do {
                _ = try await scheduler.schedule(plan)
                attempted.insert(plan.id)
            } catch { failures[plan.id] = error.localizedDescription }
        }
        if !toAdd.isEmpty { current = await scheduler.scheduledPlans() }
        var confirmed: [UUID] = []
        for i in calendar.entries.indices {
            let id = calendar.entries[i].id
            guard let plan = desired[id] else { continue }
            let actual = current.filter { $0.id == id && original.manages($0) }
            if actual.count == 1, let only = actual.first, only.matches(plan),
               calendar.submitted[id.uuidString].map({ $0.samePrescription(as: plan) }) ?? true {
                calendar.entries[i].delivery = .scheduled
                calendar.submitted[id.uuidString] = plan
                if attempted.contains(id) { confirmed.append(id) }
            } else if attempted.contains(id) || !actual.isEmpty || failures[id] != nil {
                calendar.entries[i].delivery = .unconfirmed
                failures[id] = failures[id] ?? "Waiting for Apple’s schedule."
            }
        }
        let gone = removed.subtracting(current.filter(original.manages).map(\.id))
        for id in removed where desired[id] == nil && !gone.contains(id) {
            failures[id] = "Apple still reports the previous occurrence."
        }
        if calendar != original || !attempted.isEmpty || !removed.isEmpty ||
            now.timeIntervalSince(calendar.lastReconciledAt ?? .distantPast) >= 900 {
            calendar.lastReconciledAt = now
            try router.persist(calendar, replacingData: snapshot)
        }
        return InboxSyncReport(scheduledIDs: confirmed, cancelledIDs: Array(gone), failedIDs: failures)
    }
}

public extension ScheduledWatchPlanSummary {
    func matches(_ target: PlannedWatchWorkout) -> Bool {
        guard !isComplete, id == target.id, let scheduledDate,
              Calendar.current.isDate(scheduledDate, equalTo: target.scheduledFor, toGranularity: .minute) else { return false }
        guard let composition else { return true }
        return composition == (try? WorkoutPlanBuilder.buildWorkoutPlan(from: target))
    }
}

extension PlannedWatchWorkout {
    func hasPassed(_ date: Date) -> Bool {
        Calendar.current.compare(scheduledFor, to: date, toGranularity: .minute) == .orderedAscending
    }

    // Local notes and labels that Apple cannot represent should not churn the device schedule.
    func samePrescription(as other: PlannedWatchWorkout) -> Bool {
        guard id == other.id, Calendar.current.isDate(scheduledFor, equalTo: other.scheduledFor, toGranularity: .minute) else { return false }
        if self == other { return true }
        guard let a = try? WorkoutPlanBuilder.buildWorkoutPlan(from: self),
              let b = try? WorkoutPlanBuilder.buildWorkoutPlan(from: other) else { return false }
        return a == b
    }

    fileprivate func at(_ date: Date) -> PlannedWatchWorkout {
        PlannedWatchWorkout(id: id, kind: kind, activityType: activityType, isIndoor: isIndoor,
            displayName: displayName, scheduledFor: date, warmup: warmup, blocks: blocks, cooldown: cooldown,
            singleGoal: singleGoal, pacerDistanceMeters: pacerDistanceMeters, pacerDurationSeconds: pacerDurationSeconds,
            notes: notes, status: status, createdAt: createdAt, updatedAt: updatedAt)
    }
}
