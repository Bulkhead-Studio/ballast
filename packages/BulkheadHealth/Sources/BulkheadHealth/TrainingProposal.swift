// TrainingProposal — iPhone-only target edits on top of an immutable Ballast MCP request.
// INVARIANT: Only prescriptions on occurrences in the preview can change. A move keeps its destination.
// WHY: Expanding repeats first lets an athlete tune one Thursday without rewriting its siblings.

import Foundation

public struct TrainingProposal: Sendable {
    public let request: TrainingRequest
    public let actions: [TrainingAction]
    public let library: StrengthLibrary
    public let proposed: [UUID: TrainingSlot]
    public private(set) var edits: [UUID: TrainingSlot] = [:]

    public init(_ request: TrainingRequest, in calendar: TrainingCalendar) throws {
        let original = try calendar.applying(request.batch, agentID: request.agentID, now: Date(), grantID: request.grantID)
        guard original.preview.digest == request.digest else {
            throw TrainingError.conflict("digest", "The preview has changed.")
        }
        self.request = request
        library = original.calendar.strengthLibrary
        actions = try request.batch.expanded()
        let ids = Set(actions.compactMap { action in
            action.kind == .move ? action.id : action.kind == .put ? action.slot?.id : nil
        })
        proposed = Dictionary(uniqueKeysWithValues: original.calendar.entries.compactMap {
            ids.contains($0.id) ? ($0.id, $0.slot) : nil
        })
    }

    public mutating func replaceTarget(_ value: TrainingSlot, in calendar: TrainingCalendar) throws {
        guard let slot = proposed[value.id], request.batch.baseRevision == calendar.revision else {
            throw TrainingError.conflict("id", "The proposal or calendar changed. Refresh Train.")
        }
        var allowed = slot
        if slot.isStrength {
            allowed.exercises = value.exercises
        } else {
            allowed.kind = value.kind
            allowed.indoor = value.indoor
            allowed.goal = value.goal
            allowed.warmup = value.warmup
            allowed.cooldown = value.cooldown
            allowed.blocks = value.blocks
            allowed.distanceMeters = value.distanceMeters
            allowed.durationSeconds = value.durationSeconds
        }
        guard allowed == value else {
            throw TrainingError.invalid("target", "Change only the prescribed work for this session.")
        }
        if slot == value {
            edits.removeValue(forKey: value.id)
            return
        }
        try value.validate(field: "target", library: library, newTargets: true)
        edits[value.id] = value
    }

    // No public initializer accepts replacement actions. Pins, dates and decision identity are never user input here.
    var batch: TrainingBatch {
        guard !edits.isEmpty else { return request.batch }
        let revised = actions.map { action -> TrainingAction in
            guard let id = action.kind == .move ? action.id : action.kind == .put ? action.slot?.id : nil,
                  let edit = edits[id] else { return action }
            return .put(edit)
        }
        return TrainingBatch(id: request.id, baseRevision: request.batch.baseRevision, actions: revised,
                             customExercises: request.batch.customExercises)
    }
}
