// TrainingAccess — Keep WorkoutKit scheduling separate from recorded Apple Health sports.
// INVARIANT: Check the original and proposed occurrence, including every expanded repeat.
// WHY: A replacement can change sport, and a queued edit can outlive either switch.

import Foundation

extension BallastFeatures {
    public func allows(_ slot: TrainingSlot) -> Bool {
        if self == .bridge {
            switch HealthActivityTypeMapper.activityType(from: slot.activity) {
            case .running, .walking, .cycling, .swimming: return true
            default: return false
            }
        }
        return slot.isStrength ? strength : running
    }
}

extension TrainingError {
    static let sportDisabled = Self(code: "disabled", field: "activity", message: "This sport is disabled in Ballast.")
}

extension TrainingCalendar {
    public func visiblePrograms(for features: BallastFeatures) -> [TrainingProgram] {
        guard features.training else { return [] }
        guard !features.strength || !features.running else { return programs }
        let occupied = Set(entries.compactMap(\.slot.programID))
        let visible = Set(entries.compactMap { features.allows($0.slot) ? $0.slot.programID : nil })
        return programs.filter { !occupied.contains($0.id) || visible.contains($0.id) }
    }

    public func canUndo(for features: BallastFeatures) -> Bool {
        guard canUndo, let undo, features.training,
              features.strength || undo.previousLibrary == nil,
              undo.before.allSatisfy({ features.allows($0.slot) }) else { return false }
        let affected = Set(undo.created + undo.before.map(\.id))
        let changed = Set(programs.filter { !undo.programs.contains($0) }.map(\.id))
        return !entries.contains {
            !features.allows($0.slot) && (affected.contains($0.id) || $0.slot.programID.map(changed.contains) == true)
        }
    }

    public func effectiveAgentGrant(_ agentID: String, config: BallastConfig, now: Date = Date()) -> AgentGrant? {
        guard config.permitsAgent(agentID), let grant = activeAgentGrant(agentID, now: now),
              config.features != .bridge || grant.bridgePrepared == true else { return nil }
        return grant.limited(to: config)
    }

    func checkTrainingAccess(_ batch: TrainingBatch, config: BallastConfig?, agentID: String,
                             grantID: UUID?, now: Date = Date()) throws {
        // Reject unbound and retired in-app proposals even when an older calendar
        // contains an automatic programme grant or a user reviews a stale proposal.
        guard let grantID, agentID != AgentGrant.builtInID else {
            throw TrainingError.invalid("grant", "Request a new preview with the current agent permissions.")
        }
        let current: AgentGrant?
        if let config {
            current = effectiveAgentGrant(agentID, config: config, now: now)
        } else {
            // A local review draft works on a snapshot. Commit always rechecks the synced config.
            current = activeAgentGrant(agentID, now: now)
        }
        guard let current, current.id == grantID, current.allows(.trainingRead, now: now),
              current.allows(.trainingWrite, now: now) else {
            throw TrainingError(code: "forbidden", field: "grant", message: "Training access changed or expired.")
        }
        try checkSports(batch, for: .bridge)
    }

    func checkSports(_ batch: TrainingBatch, for features: BallastFeatures) throws {
        guard features.training, features.strength || batch.customExercises == nil else {
            throw TrainingError.sportDisabled
        }
        guard !features.strength || !features.running else { return }
        let restricted = Set(entries.compactMap { features.allows($0.slot) ? nil : $0.slot.programID })
        let visible = Set(entries.compactMap { features.allows($0.slot) ? $0.slot.programID : nil })
        for action in try batch.expanded() {
            // Match the ID selected by applying(_:…). A stray slot must never mask a move or cancellation.
            let id = action.kind == .put ? action.slot?.id : action.id
            let prior = entries.first { $0.id == id }?.slot
            if let prior, !features.allows(prior) { throw TrainingError.sportDisabled }
            if let slot = action.slot {
                guard features.allows(slot) else { throw TrainingError.sportDisabled }
                if let program = slot.programID, restricted.contains(program), !visible.contains(program) {
                    throw TrainingError.sportDisabled
                }
            }
            // Changing programme dates can invalidate hidden sessions and disclose their names.
            if let program = action.program, restricted.contains(program.id) { throw TrainingError.sportDisabled }
        }
    }
}
