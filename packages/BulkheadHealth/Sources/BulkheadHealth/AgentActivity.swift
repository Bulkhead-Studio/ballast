// AgentActivity — bounded history of accepted agent commands and coalesced refresh requests.
// INVARIANT: Only the tool name, an opaque ID and the time are recorded. No payloads or read history.
// WHY: A client can request the next Health refresh, while the phone keeps its existing wake schedule.

import Foundation

public struct AgentActivity: Identifiable, Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case programme = "apply_training_change", schedule = "schedule_watch_workout", cancel = "cancel_planned_workout"
        case preferences = "set_ballast_config", refresh = "request_ballast_sync"
        case tags = "log_journal_entry", removeTags = "remove_journal_tags"
        case meal = "log_meal", cancelMeal = "cancel_meal", targets = "set_nutrition_targets"
        case annotateWorkout = "annotate_workout", conditionEpisode = "log_condition_episode"

        // An older meal action must not hide the rest of the history or a pending refresh.
        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let name = try container.decode(String.self)
            switch name {
            case "log_gram_meal", "log_dietary_macros": self = .meal
            case "cancel_gram_meal", "cancel_dietary_macros": self = .cancelMeal
            case "set_gram_targets": self = .targets
            default:
                guard let action = Self(rawValue: name) else {
                    throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown agent action")
                }
                self = action
            }
        }

        public var title: String {
            switch self {
            case .programme: "Training change submitted"
            case .schedule: "Watch plan submitted"
            case .cancel: "Workout cancellation requested"
            case .preferences: "Preferences updated"
            case .refresh: "Health refresh requested"
            case .tags: "Journal updated"
            case .removeTags: "Journal removal requested"
            case .meal: "Meal submitted"
            case .cancelMeal: "Meal cancellation requested"
            case .targets: "Nutrition targets submitted"
            case .annotateWorkout: "Workout notes updated"
            case .conditionEpisode: "Medical condition updated"
            }
        }
    }

    public var id: String { action.rawValue + "." + requestID.uuidString }
    let requestID: UUID
    public let action: Action
    public let date: Date
}

extension BallastCommandRouter {
    private func activityURL(_ grant: AgentGrant) -> URL {
        store.rootURL.appendingPathComponent("config/agent-activity/\(grant.id.uuidString).json")
    }

    public func recentActivity(for grant: AgentGrant) throws -> [AgentActivity] {
        guard let data = try trainingFiles.readData(from: activityURL(grant)) else { return [] }
        return try BulkheadHealthCodec.makeDecoder().decode([AgentActivity].self, from: data)
    }

    @discardableResult
    public func recordAction(_ action: AgentActivity.Action, grant: AgentGrant,
                             id: UUID = UUID(), now: Date = Date()) throws -> AgentActivity {
        guard let current = agentGrant(agentID: grant.agentID, now: now), current.id == grant.id,
              action != .refresh || current.allows(.sync, now: now) else {
            throw TrainingError.invalid("grant", "Agent permission changed.")
        }
        let previous = try recentActivity(for: current)
        if let prior = previous.first(where: { $0.requestID == id && $0.action == action }) { return prior }
        let item = AgentActivity(requestID: id, action: action, date: now)
        var next = [item] + previous.prefix(23)
        // A burst of other writes must not evict the phone's outstanding refresh.
        if !next.contains(where: { $0.action == .refresh }),
           let refresh = previous.first(where: { $0.action == .refresh }) {
            next[next.count - 1] = refresh
        }
        try trainingFiles.replaceJSON(next, at: activityURL(grant), replacing: previous.isEmpty ? nil : previous)
        return item
    }

    public func requestSync(id: UUID, grant: AgentGrant) async throws -> Date {
        let now = Date()
        let item = try recordAction(.refresh, grant: grant, id: id, now: now)
        if item.date == now, let cloudKitNudge { try? await cloudKitNudge.publishPlanNudge(planID: id, scheduledFor: now) }
        return item.date
    }

    /// A normal foreground or background sync also satisfies a pending request. No polling.
    public func needsAgentSync(deviceID: UUID, now: Date = Date()) throws -> Bool {
        guard let config = try store.loadConfig(), config.aiEnabled else { return false }
        let calendar = try trainingCalendar()
        guard calendar.ownerID == deviceID else { return false }
        let started = try store.loadSyncStatus()?.lastSyncStartedAt ?? .distantPast
        let explicitGrants = calendar.agentGrants ?? [:]
        var explicitGrantIDs = Set<UUID>()
        for (agent, grant) in explicitGrants {
            explicitGrantIDs.insert(grant.id)
            guard calendar.activeAgentGrant(agent, now: now)?.allows(.sync, now: now) == true,
                  config.permitsAgent(agent), agent != AgentGrant.builtInID || grant.provider == config.aiMode,
                  grant.limited(to: config).allows(.sync, now: now),
                  let items = try? recentActivity(for: grant) else { continue }
            if items.contains(where: { $0.action == .refresh && $0.date > started && $0.date <= now }) { return true }
        }
        // Under single-switch Open MCP, clients use deterministic synthetic grant IDs outside calendar.agentGrants.
        if config.scopes.ballastMCP && config.scopes.openMCPAccess &&
            AgentGrant.openMCP(agentID: "open").limited(to: config).allows(.sync, now: now) {
            let activityDir = store.rootURL.appendingPathComponent("config/agent-activity", isDirectory: true)
            if FileManager.default.fileExists(atPath: activityDir.path),
               let files = try? FileManager.default.contentsOfDirectory(at: activityDir, includingPropertiesForKeys: nil) {
                let decoder = BulkheadHealthCodec.makeDecoder()
                for file in files {
                    let name = file.lastPathComponent
                    let targetURL: URL
                    let stem: String
                    if name.hasPrefix(".") && name.hasSuffix(".json.icloud") {
                        let jsonName = String(name.dropFirst().dropLast(".icloud".count))
                        targetURL = activityDir.appendingPathComponent(jsonName)
                        stem = String(jsonName.dropLast(".json".count))
                    } else if file.pathExtension.lowercased() == "json" {
                        targetURL = file
                        stem = file.deletingPathExtension().lastPathComponent
                    } else {
                        continue
                    }
                    if let fileGrantID = UUID(uuidString: stem), explicitGrantIDs.contains(fileGrantID) { continue }
                    guard let data = try? trainingFiles.readData(from: targetURL),
                          let items = try? decoder.decode([AgentActivity].self, from: data) else { continue }
                    if items.contains(where: { $0.action == .refresh && $0.date > started && $0.date <= now }) { return true }
                }
            }
        }
        return false
    }
}
