// TrainingChanges — Pure validation, expansion and revision checks shared by iPhone and Mac.
// INVARIANT: All changes evaluate on a copy. A failed item invalidates the entire batch.
// WHY: Agent retries and edits to one sport must preserve manual choices and performed workouts.

import Foundation
import CryptoKit

extension TrainingError {
    static func invalid(_ field: String, _ message: String) -> Self {
        Self(code: "invalid", field: field, message: message)
    }
    static func conflict(_ field: String, _ message: String) -> Self {
        Self(code: "conflict", field: field, message: message)
    }
}

extension TrainingBatch {
    // External MCP edits apply automatically by default; opt-in approval gates every batch.
    func needsReview(grantID: UUID?, coveredByProgramme: Bool = false, requireApproval: Bool = false) -> Bool {
        if requireApproval { return true }
        return grantID == nil && !coveredByProgramme
    }

    func digest(agentID: String, grantID: UUID? = nil) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard data.count <= 1_048_576 else { throw TrainingError.invalid("actions", "Changes exceed 1 MB.") }
        // Include the exact delegation in the preview. Preserve the original digest for unbound proposals.
        var binding = Data(agentID.utf8) + [0]
        if let grantID { binding += Data(grantID.uuidString.utf8) + [0] }
        return SHA256.hash(data: binding + data).map { String(format: "%02x", $0) }.joined()
    }

    func expanded() throws -> [TrainingAction] {
        guard (1...512).contains(actions.count) else {
            throw TrainingError.invalid("actions", "Choose between 1 and 512 changes.")
        }
        var result = [TrainingAction]()
        for (i, action) in actions.enumerated() {
            let repeats = action.repeatWeeks ?? 1
            guard (1...52).contains(repeats), result.count + repeats <= 512,
                  repeats == 1 || action.kind == .put else {
                throw TrainingError.invalid("actions[\(i)].repeatWeeks", "Choose up to 52 weeks and 512 total changes.")
            }
            guard repeats > 1, var slot = action.slot else { result.append(action); continue }
            guard let start = TrainingDay.date(slot.day) else {
                throw TrainingError.invalid("actions[\(i)].day", "Invalid start date.")
            }
            let seed = slot.id
            slot.seriesID = slot.seriesID ?? seed
            for week in 0..<repeats {
                if week > 0 {
                    let bytes = SHA256.hash(data: Data("ballast.week.\(seed.uuidString).\(week)".utf8))
                    slot.id = bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
                    slot.day = TrainingDay.shift(start, by: week * 7)
                }
                result.append(.put(slot))
            }
        }
        return result
    }
}

enum TrainingDay {
    static let utc = TimeZone.gmt
    static func date(_ day: String) -> Date? {
        guard day.utf8.count == 10, let date = BulkheadHealthCodec.date(fromDayString: day, timeZone: utc),
              BulkheadHealthCodec.dayString(from: date, timeZone: utc) == day else { return nil }
        return date
    }
    static func shift(_ date: Date, by days: Int) -> String {
        BulkheadHealthCodec.dayString(from: date.addingTimeInterval(Double(days) * 86400), timeZone: utc)
    }
}

extension TrainingSlot {
    func validate(field: String, library: StrengthLibrary, newTargets: Bool) throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 120,
              (notes?.count ?? 0) <= 2000, (0...999).contains(order) else {
            throw TrainingError.invalid(field, "Provide a name up to 120 characters, a short note and a valid order.")
        }
        guard TrainingDay.date(day) != nil, let date else {
            throw TrainingError.invalid(field + ".day", "Check the date, time and time zone. Repeated or missing local times need another time.")
        }
        let intervalFields = !blocks.isEmpty || warmup != nil || cooldown != nil
        let pacerFields = distanceMeters != nil || durationSeconds != nil
        guard activity == activity.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            throw TrainingError.invalid(field + ".activity", "Use a lowercase activity name without surrounding spaces.")
        }
        if isStrength {
            guard activity == "strength_training", kind == .singleGoal, !intervalFields, !pacerFields, goal == nil,
                  (1...64).contains(exercises.count) else {
                throw TrainingError.invalid(field + ".exercises", "A strength session needs 1–64 exercises and no cardio targets.")
            }
            for exercise in exercises { try library.validate(exercise, checkInventory: newTargets) }
            return
        }
        guard exercises.isEmpty, (!intervalFields || kind == .custom), (goal == nil || kind == .singleGoal),
              !pacerFields || kind == .pacer, (distanceMeters ?? 1) <= 1_000_000, (durationSeconds ?? 1) <= 604_800,
              blocks.count <= 64, blocks.allSatisfy({ (1...100).contains($0.iterations) }) else {
            throw TrainingError.invalid(field, "Use one workout type with at most 64 blocks and 100 repeats per block.")
        }
        let steps = [warmup, goal, cooldown] + blocks.flatMap { [Optional($0.work), $0.recovery] }
        for step in steps.compactMap({ $0 }) {
            guard (step.displayName?.count ?? 0) <= 120, (step.goalValue ?? 1) <= 1_000_000,
                  (step.goalKind != .open || step.goalValue == nil),
                  step.alertKind != nil || (step.alertMin == nil && step.alertMax == nil),
                  (step.alertMin ?? 1) <= 100_000, (step.alertMax ?? 1) <= 100_000 else {
                throw TrainingError.invalid(field, "Check the workout step and alert values.")
            }
        }
        do { try WorkoutPlanBuilder.validate(prescription(at: date)) }
        catch { throw TrainingError.invalid(field, error.localizedDescription) }
    }
}

extension TrainingCalendar {
    static let agentActions = ["program", "put", "move", "skip", "cancel"]
    static let delegableActions = ["put", "move"]

    func validateTrainingGrant(_ grantID: UUID?, agentID: String?, now: Date, config: BallastConfig? = nil) throws {
        guard let grantID else { return }
        let resolved: AgentGrant?
        if let agentID, let config {
            resolved = effectiveAgentGrant(agentID, config: config, now: now)
        } else if let agentID {
            resolved = activeAgentGrant(agentID, now: now)
        } else {
            resolved = nil
        }
        guard let current = resolved, current.id == grantID,
              current.allows(.trainingRead, now: now), current.allows(.trainingWrite, now: now) else {
            throw TrainingError(code: "forbidden", field: "grant", message: "Training access changed or expired.")
        }
    }

    func applying(_ batch: TrainingBatch, agentID: String?, now: Date, workouts: [WorkoutDeltaRecord] = [],
                  grantID: UUID? = nil, config: BallastConfig? = nil) throws
        -> (calendar: Self, preview: TrainingPreview) {
        try validateTrainingGrant(grantID, agentID: agentID, now: now, config: config)
        guard revision == batch.baseRevision else {
            throw TrainingError.conflict("baseRevision", "Calendar changed. Refresh and review the new revision.")
        }
        var next = self
        var preview = TrainingPreview(digest: try batch.digest(agentID: agentID ?? "", grantID: grantID), baseRevision: revision)
        let actions = try batch.expanded()
        var changedPrograms = Set<UUID>()
        var authorized = agentID != nil && grant?.agentID == agentID
        if let definitions = batch.customExercises {
            // A programme grant never delegates permanent library additions.
            authorized = false
            let used = Set(actions.filter { $0.kind == .put }.flatMap { $0.slot?.exercises.compactMap(\.variantID) ?? [] })
            guard (1...64).contains(definitions.count), definitions.allSatisfy({ used.contains($0.id) }) else {
                throw TrainingError.invalid("customExercises", "Include each new exercise in a proposed strength session.")
            }
            // An undone creation can leave a cancelled occurrence pointing to its old UUID.
            let occupied = Set(entries.flatMap { $0.slot.exercises.compactMap { $0.variantID?.lowercased() } })
            guard !definitions.contains(where: { occupied.contains($0.id.lowercased()) }) else {
                throw TrainingError.conflict("customExercises", "A session already references that exercise ID. Use a fresh UUID.")
            }
            var library = strengthLibrary
            library.custom.append(contentsOf: definitions)
            try library.validate(previous: strengthLibrary)
            next.library = library
        }
        for action in actions where action.kind == .program {
            guard let program = action.program, changedPrograms.insert(program.id).inserted,
                  !program.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, program.name.count <= 120,
                  (1...52).contains(program.weeks), TrainingDay.date(program.startDay) != nil,
                  TimeZone(identifier: program.timeZone) != nil else {
                throw TrainingError.invalid("program", "Check the programme name, date, time zone and length (1–52 weeks).")
            }
            authorized = false
            if let i = next.programs.firstIndex(where: { $0.id == program.id }) {
                next.programs[i] = program
            } else { next.programs.append(program) }
        }
        var seen = Set<UUID>()
        var original: [TrainingEntry] = []
        var created: [UUID] = []
        for (n, action) in actions.enumerated() where action.kind != .program {
            let field = "actions[\(n)]"
            guard let id = action.kind == .put ? action.slot?.id : action.id, seen.insert(id).inserted else {
                throw TrainingError.invalid(field, "Each occurrence needs one distinct session ID.")
            }
            let index = next.entries.firstIndex { $0.id == id }
            let prior = index.map { next.entries[$0] }
            guard prior != nil || action.kind == .put else {
                throw TrainingError.invalid(field, "Unknown session. Refresh the programme.")
            }
            if let prior {
                guard prior.lift == nil || (prior.lift?.finishedAt != nil && (action.kind == .link || action.kind == .unlink)),
                      prior.status != .cancelled,
                      prior.status != .completed || action.kind == .link || action.kind == .unlink,
                      agentID == nil || (!prior.pinned && prior.status == .planned) else {
                    throw TrainingError.conflict(field, "\(prior.slot.title) is pinned, skipped, cancelled or completed.")
                }
                original.append(prior)
            }
            if agentID != nil && !Self.agentActions.contains(action.kind.rawValue) {
                throw TrainingError.invalid(field, "Only the user can change pins and workout links.")
            }
            var entry: TrainingEntry
            if let prior { entry = prior }
            else if let slot = action.slot { entry = TrainingEntry(slot: slot) }
            else { throw TrainingError.invalid(field, "A session is required.") }

            switch action.kind {
            case .program: continue
            case .put, .move:
                if action.kind == .put, let slot = action.slot {
                    entry.slot = slot
                } else if action.kind == .move, let day = action.day {
                    entry.slot.day = day
                    if let time = action.time { entry.slot.time = time }
                } else { throw TrainingError.invalid(field, "Missing workout or date.") }
                try entry.slot.validate(field: field, library: next.strengthLibrary, newTargets: action.kind == .put && prior?.slot.exercises != entry.slot.exercises)
                entry.status = .planned
                if prior != nil && agentID == nil { entry.pinned = true }
                if prior == nil { preview.created += 1; created.append(id) }
                else { preview.updated += 1 }
            case .cancel:
                entry.status = .cancelled
                preview.cancelled += 1
            case .skip:
                entry.status = .skipped
                preview.skipped += 1
            case .unlock:
                entry.pinned = false
            case .link:
                guard let workoutID = action.workoutID, entry.status != .skipped,
                      let record = workouts.first(where: { $0.id == workoutID }),
                      (record.activityType == entry.slot.activity || (entry.slot.isStrength && ["strength_training","functional_strength"].contains(record.activityType))),
                      !next.entries.contains(where: { $0.id != id && $0.workoutID == workoutID }) else {
                    throw TrainingError.invalid(field, "Choose a matching workout that has not already been linked.")
                }
                entry.workoutID = workoutID
                entry.status = .completed
                entry.suppressAutoLink = false
            case .unlink:
                entry.workoutID = nil
                entry.suppressAutoLink = true
                entry.status = entry.watchCompleted || entry.lift?.finishedAt != nil ? .completed : .planned
            }
            if let grant {
                let covered = [prior?.slot, entry.slot].compactMap { $0 }.allSatisfy { slot in
                    guard slot.programID == grant.programID, slot.day <= grant.throughDay,
                          let zone = TimeZone(identifier: slot.timeZone) else { return false }
                    if slot.time == nil { return slot.day >= BulkheadHealthCodec.dayString(from: now, timeZone: zone) }
                    return slot.date.map { $0 > now } ?? false
                }
                authorized = authorized && covered && Self.delegableActions.contains(action.kind.rawValue)
                    && grant.actions.contains(action.kind.rawValue)
            } else { authorized = false }
            entry.delivery = entry.status == .planned && entry.slot.watchPlan != nil ? .pending : .notApplicable
            preview.affectedIDs.append(id)
            if let index { next.entries[index] = entry } else { next.entries.append(entry) }
        }
        for entry in next.entries where entry.status != .cancelled {
            guard let id = entry.slot.programID else { continue }
            guard let program = next.programs.first(where: { $0.id == id }), let start = TrainingDay.date(program.startDay),
                  program.timeZone == entry.slot.timeZone, entry.slot.day >= program.startDay,
                  entry.slot.day < TrainingDay.shift(start, by: program.weeks * 7) else {
                throw TrainingError.invalid("programID", "\(entry.slot.title) must fall within its programme dates and time zone.")
            }
        }
        let previous = watchTargets(now: now)
        let upcoming = next.watchTargets(now: now)
        preview.watchChanges = Set(previous.keys).union(upcoming.keys).filter { id in
            guard let old = previous[id], let new = upcoming[id] else { return true }
            return !old.samePrescription(as: new)
        }.count
        next.revision += 1
        next.undo = TrainingUndo(revision: next.revision, programs: programs, before: original, created: created)
        if batch.customExercises != nil { next.undo?.previousLibrary = strengthLibrary }
        preview.requiresApproval = batch.needsReview(
            grantID: grantID,
            coveredByProgramme: authorized,
            requireApproval: agentID != nil && (config?.scopes.requireAgentApproval ?? false)
        )
        return (next, preview)
    }

    mutating func revert(baseRevision: Int) throws {
        guard let undo, undo.revision == revision, baseRevision == revision else {
            throw TrainingError.conflict("revision", "This change can no longer be undone.")
        }
        let affected = Set(undo.created + undo.before.map(\.id))
        for i in entries.indices where affected.contains(entries[i].id) {
            guard entries[i].status != .completed else {
                throw TrainingError.conflict("revision", "Completed sessions are protected. Unlink a manual match first.")
            }
            if let original = undo.before.first(where: { $0.id == entries[i].id }) {
                entries[i] = original
            } else { entries[i].status = .cancelled }
        }
        programs = undo.programs
        if let grant, !programs.contains(where: { $0.id == grant.programID }) { self.grant = nil }
        if let previous = undo.previousLibrary { library = previous }
        self.undo = nil
        revision += 1
    }
}

extension TrainingCalendar {
    // Shift civil days, retaining local clocks across DST. Only the chosen occurrence can override a pin.
    public func reschedule(_ id: UUID, to day: String, shiftRemaining: Bool) throws -> [TrainingAction] {
        guard let first = entries.first(where: { $0.id == id }), first.lift == nil,
              first.status == .planned || first.status == .skipped,
              let old = TrainingDay.date(first.slot.day), let new = TrainingDay.date(day), old != new else {
            throw TrainingError.invalid("day", "Choose a different date for an unfinished session.")
        }
        let offset = Int(new.timeIntervalSince(old) / 86400)
        var actions: [TrainingAction] = [.move(id, day: day, time: nil)]
        if shiftRemaining, let program = first.slot.programID {
            for item in entries.sorted(by: { $0.slot.day < $1.slot.day }) where
                item.slot.programID == program && item.slot.day > first.slot.day && item.slot.isStrength &&
                !item.pinned && item.lift == nil && item.status == .planned {
                guard let date = TrainingDay.date(item.slot.day) else { throw TrainingError.invalid("day", "Invalid date.") }
                actions.append(.move(item.id, day: TrainingDay.shift(date, by: offset), time: nil))
            }
        }
        _ = try applying(.init(id: UUID(), baseRevision: revision, actions: actions), agentID: nil, now: Date())
        return actions
    }
}
