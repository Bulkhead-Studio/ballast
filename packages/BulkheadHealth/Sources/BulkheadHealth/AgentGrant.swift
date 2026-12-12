// AgentGrant — capabilities issued by Ballast's managing iPhone.
// INVARIANT: Each edit issues a new grant. A queued command carries the original ID, never the rights.
// WHY: The Mac authenticates a connection, while the writing app decides whether it can still act.

import Foundation

public enum AgentCapability: String, CaseIterable, Codable, Hashable, Sendable {
    case privateAccess, trainingRead, trainingWrite, strengthRead, recoveryRead, workoutsRead, bodyRead
    case nutritionRead, nutritionWrite, journalRead, journalWrite, settingsRead, settingsWrite, sync, medicationsRead

    public var title: String {
        switch self {
        case .privateAccess: "Private HTTP"
        case .trainingRead: "Training calendar"
        case .trainingWrite: "Manage training"
        case .strengthRead: "Strength log and gyms"
        case .recoveryRead: "Recovery and sleep"
        case .workoutsRead: "Recorded workouts"
        case .bodyRead: "Body measurements"
        case .nutritionRead: "Nutrition and targets"
        case .nutritionWrite: "Manage nutrition"
        case .journalRead: "Read journal"
        case .journalWrite: "Write journal"
        case .settingsRead: "Preferences and sync"
        case .settingsWrite: "Change preferences"
        case .sync: "Request Health sync"
        case .medicationsRead: "Medications"
        }
    }

    public var detail: String {
        switch self {
        case .privateAccess: "Share selected tools with this client on your own Apple devices. Keep hosted AI and public endpoints off."
        case .trainingRead: "Read programmes, prescriptions, training outcomes and Watch delivery."
        case .strengthRead: "Read variants, gym inventory and actual sets, including effort. Requires training calendar and strength sharing."
        case .trainingWrite: "Create, reschedule, skip or cancel sessions and programmes without further review. Manual pins stay protected."
        case .recoveryRead: "Read readiness, activity, strain, sleep, vitals, health alerts, cycle context and trends."
        case .workoutsRead: "Read workout history, effort, heart rate, intervals and records."
        case .bodyRead: "Read Apple Health measurements and trends. The scale handles the original samples."
        case .nutritionRead: "Read daily totals, this agent’s meal entries and nutrition targets."
        case .nutritionWrite: "Log meals. With read access, correct this agent’s meals and update nutrition targets."
        case .journalRead: "Read check-ins, notes and tags. Associations also require the corresponding health permission."
        case .journalWrite: "Add tags. With read access, edit or remove tags and notes."
        case .settingsRead: "Read Ballast preferences and when the last sync finished."
        case .settingsWrite: "Set sleep goals, maximum heart rate and trend options."
        case .sync: "Request a refresh with the existing Apple Health permissions and private webhook settings."
        case .medicationsRead: "Read the medication list and dose history shared with Ballast."
        }
    }
}

public struct AgentGrant: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let agentID: String
    public internal(set) var capabilities: Set<AgentCapability>
    public let expiresAt: Date?
    /// Only the managing phone binds an in-app grant to a provider.
    public internal(set) var provider: BallastAIMode?

    public init(agentID: String, capabilities: Set<AgentCapability>, expiresAt: Date? = nil) {
        self.id = UUID()
        self.agentID = agentID
        self.capabilities = capabilities
        self.expiresAt = expiresAt
    }

    public func allows(_ capability: AgentCapability, now: Date = Date()) -> Bool {
        (expiresAt.map { now < $0 } ?? true) && capabilities.contains(capability)
    }
}

public struct AgentDelegation: Codable, Equatable, Sendable {
    public let agentID: String
    public let grantID: UUID

    public init(_ grant: AgentGrant) {
        agentID = grant.agentID
        grantID = grant.id
    }

    public func isCurrent(in store: any HealthContainerStore, for capability: AgentCapability) -> Bool {
        guard let grant = BallastCommandRouter(store: store).agentGrant(agentID: agentID) else { return false }
        return grant.id == grantID && grant.allows(capability)
    }
}
