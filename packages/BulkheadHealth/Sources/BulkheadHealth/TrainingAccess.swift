// TrainingAccess — Apply the user's sport switches to calendar reads and edits.
// INVARIANT: Check the original and proposed occurrence, including every expanded repeat.
// WHY: A replacement can change sport, and a queued edit can outlive either switch.

import Foundation

extension BallastFeatures {
    public func allows(_ slot: TrainingSlot) -> Bool {
        slot.isStrength ? strength : running
    }
}

extension TrainingError {
    static let sportDisabled = Self(code: "disabled", field: "activity", message: "This sport is disabled in Ballast.")
    static let strengthPrivate = Self(code: "disabled", field: "strength_scope", message: "Strength sharing is off.")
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

    func effectiveAgentGrant(_ agentID: String, config: BallastConfig, now: Date = Date()) -> AgentGrant? {
        guard config.permitsAgent(agentID) else { return nil }
        // Under single-switch Open MCP, external clients use unified feature-scoped access
        // so legacy narrow explicit grants cannot permanently lock out upgraded users.
        if agentID != AgentGrant.builtInID,
           Self.validAgentID(agentID),
           config.scopes.ballastMCP,
           config.scopes.openMCPAccess {
            return AgentGrant.openMCP(agentID: agentID).limited(to: config)
        }
        if let explicit = activeAgentGrant(agentID, now: now) {
            guard agentID != AgentGrant.builtInID || explicit.provider == config.aiMode else { return nil }
            return explicit.limited(to: config)
        }
        return nil
    }

    func checkTrainingAccess(_ batch: TrainingBatch, config: BallastConfig, agentID: String,
                             grantID: UUID?, now: Date = Date()) throws {
        let grant = effectiveAgentGrant(agentID, config: config, now: now)
        if agentID == AgentGrant.builtInID {
            guard let grant, grant.id == grantID, grant.provider == config.aiMode, config.aiMode != .off else {
                throw TrainingError.invalid("grant", "Review assistant permissions for this provider.")
            }
        }
        let delegated = grantID == nil || (grant?.id == grantID && grant?.allows(.strengthRead, now: now) == true)
        let features = config.features ?? BallastFeatures()
        try checkSports(batch, for: features, sharingStrength: features.strength && config.scopes.strength && delegated)
    }

    func checkSports(_ batch: TrainingBatch, for features: BallastFeatures, sharingStrength: Bool = true) throws {
        guard features.training, features.strength || batch.customExercises == nil else {
            throw TrainingError.sportDisabled
        }
        guard sharingStrength || batch.customExercises == nil else { throw TrainingError.strengthPrivate }
        guard !features.strength || !features.running || !sharingStrength else { return }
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
            if !sharingStrength && (action.kind == .put || action.kind == .move) {
                let exercises = (action.slot?.exercises ?? []) + (prior?.exercises ?? [])
                if exercises.contains(where: { $0.stationID != nil || $0.variantID.flatMap(UUID.init(uuidString:)) != nil }) {
                    throw TrainingError.strengthPrivate
                }
            }
        }
    }
}
