// BallastFeatures — Product choices shared by navigation, background work and agent grants.
// INVARIANT: A feature switch can narrow a grant. Only the managing user can issue rights.
// WHY: A points-only setup should behave as a self-contained nutrition app.
import Foundation

public struct BallastFeatures: Codable, Equatable, Sendable {
    public enum Nutrition: String, CaseIterable, Codable, Sendable {
        case off, health, points
    }

    public var recovery: Bool
    public var strength: Bool
    public var running: Bool
    public var scale: Bool
    public var nutrition: Nutrition

    public init(recovery: Bool = true, strength: Bool = true, running: Bool = true,
                scale: Bool = false, nutrition: Nutrition = .off) {
        self.recovery = recovery
        self.strength = strength
        self.running = running
        self.scale = scale
        self.nutrition = nutrition
    }

    public func allows(_ event: WorkoutFinish) -> Bool {
        switch event.sport {
        case .run: running
        case .strength: strength
        }
    }

    public static func isSupportedCardio(_ activityType: String) -> Bool {
        if WorkoutActivityCatalog.isRunning(activityType) { return true }
        switch activityType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "cycling", "indoor_cycling", "walking", "swimming", "pool_swimming", "open_water_swimming":
            return true
        default:
            return false
        }
    }

    public func includes(_ workout: WorkoutDeltaRecord) -> Bool {
        if WorkoutActivityCatalog.isStrength(workout.activityType) { return strength }
        if WorkoutActivityCatalog.isRunning(workout.activityType) { return running }
        if Self.isSupportedCardio(workout.activityType) { return running || recovery }
        return recovery
    }

    public var training: Bool { strength || running }
    public var active: Bool { training || recovery || scale || nutrition != .off }
    public var usesHealthSummary: Bool { recovery || training || nutrition == .health }
    public var nutritionOnly: Bool { nutrition == .points && !training && !scale && !recovery }
    public var scaleOnly: Bool { scale && !training && !recovery && nutrition == .off }
}

extension BallastConfig {
    public var aiEnabled: Bool { scopes.ballastMCP || aiMode != .off }
    public func permitsAgent(_ id: String) -> Bool {
        id == AgentGrant.builtInID ? aiMode != .off : scopes.ballastMCP
    }
}

extension AgentGrant {
    public static let builtInID = "ballast.assistant"
    public func limited(to config: BallastConfig) -> Self {
        var result = self
        if agentID == Self.builtInID {
            result.capabilities.remove(.privateAccess)
            if config.aiMode == .chatGPT {
                result.capabilities.formIntersection([.trainingRead, .trainingWrite, .strengthRead])
            }
        }
        if !config.scopes.journal { result.capabilities.subtract([.journalRead, .journalWrite]) }
        if !config.scopes.strength { result.capabilities.remove(.strengthRead) }
        guard let features = config.features else { return result }
        if !features.recovery { result.capabilities.subtract([.recoveryRead, .medicationsRead, .journalRead, .journalWrite, .settingsWrite]) }
        if !features.usesHealthSummary { result.capabilities.remove(.sync) }
        if !features.training { result.capabilities.subtract([.trainingRead, .trainingWrite]) }
        if !features.training && !features.recovery { result.capabilities.remove(.workoutsRead) }
        if !features.strength { result.capabilities.remove(.strengthRead) }
        if !features.scale && !features.recovery { result.capabilities.remove(.bodyRead) }
        if features.nutrition != .points { result.capabilities.remove(.nutritionWrite) }
        if features.nutrition == .off { result.capabilities.remove(.nutritionRead) }
        return result
    }
}
