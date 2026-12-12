// TelegraphActivity — bounded history of accepted agent commands and coalesced refresh requests.
// INVARIANT: Only the tool name, an opaque ID and the time are recorded. No payloads or read history.
// WHY: A client can request the next Health refresh, while the phone keeps its existing wake schedule.

import Foundation

public struct TelegraphActivity: Identifiable, Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case programme = "apply_training_change", schedule = "schedule_watch_workout", cancel = "cancel_planned_workout"
        case preferences = "set_ballast_config", refresh = "request_ballast_sync"
        case tags = "log_journal_entry", removeTags = "remove_journal_tags"
        case meal = "log_gram_meal", cancelMeal = "cancel_gram_meal", targets = "set_gram_targets"
        case macros = "log_dietary_macros", cancelMacros = "cancel_dietary_macros"

        public var title: String {
            switch self {
            case .programme: "Training change submitted"
            case .schedule: "Watch plan submitted"
            case .cancel: "Workout cancellation requested"
            case .preferences: "Preferences updated"
            case .refresh: "Health refresh requested"
            case .tags: "Journal updated"
            case .removeTags: "Journal removal requested"
            case .meal, .macros: "Meal submitted"
            case .cancelMeal, .cancelMacros: "Meal cancellation requested"
            case .targets: "Gram targets submitted"
            }
        }
    }

    public var id: String { action.rawValue + "." + requestID.uuidString }
    let requestID: UUID
    public let action: Action
    public let date: Date
}

extension BallastCommandRouter {
    private func activityURL(_ grant: TelegraphGrant) -> URL {
        store.rootURL.appendingPathComponent("config/agent-activity/\(grant.id.uuidString).json")
    }

    public func recentActivity(for grant: TelegraphGrant) throws -> [TelegraphActivity] {
        guard let data = try trainingFiles.readData(from: activityURL(grant)) else { return [] }
        return try BulkheadHealthCodec.makeDecoder().decode([TelegraphActivity].self, from: data)
    }

    @discardableResult
    public func recordAction(_ action: TelegraphActivity.Action, grant: TelegraphGrant,
                             id: UUID = UUID(), now: Date = Date()) throws -> TelegraphActivity {
        guard let current = telegraphGrant(agentID: grant.agentID, now: now), current.id == grant.id,
              action != .refresh || current.allows(.sync, now: now) else {
            throw TrainingError.invalid("grant", "Agent permission changed.")
        }
        let previous = try recentActivity(for: current)
        if let prior = previous.first(where: { $0.requestID == id && $0.action == action }) { return prior }
        let item = TelegraphActivity(requestID: id, action: action, date: now)
        var next = [item] + previous.prefix(23)
        // A burst of other writes must not evict the phone's outstanding refresh.
        if !next.contains(where: { $0.action == .refresh }),
           let refresh = previous.first(where: { $0.action == .refresh }) {
            next[next.count - 1] = refresh
        }
        try trainingFiles.replaceJSON(next, at: activityURL(grant), replacing: previous.isEmpty ? nil : previous)
        return item
    }

    public func requestSync(id: UUID, grant: TelegraphGrant) async throws -> Date {
        let now = Date()
        let item = try recordAction(.refresh, grant: grant, id: id, now: now)
        if item.date == now, let cloudKitNudge { try? await cloudKitNudge.publishPlanNudge(planID: id, scheduledFor: now) }
        return item.date
    }

    /// A normal foreground or background sync also satisfies a pending request. No polling.
    public func needsAgentSync(deviceID: UUID, now: Date = Date()) throws -> Bool {
        guard try store.loadConfig()?.scopes.telegraphMCP == true else { return false }
        let calendar = try trainingCalendar()
        guard calendar.ownerID == deviceID, let grants = calendar.agentGrants else { return false }
        let started = try store.loadSyncStatus()?.lastSyncStartedAt ?? .distantPast
        for (agent, grant) in grants where calendar.activeAgentGrant(agent, now: now)?.allows(.sync, now: now) == true {
            guard let items = try? recentActivity(for: grant) else { continue }
            if items.contains(where: { $0.action == .refresh && $0.date > started && $0.date <= now }) { return true }
        }
        return false
    }
}
