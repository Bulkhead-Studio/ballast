// BallastFeatures — HealthKit source selection and compatibility with earlier saved configurations.
// INVARIANT: The bridge reads recorded workouts from every sport but schedules only cardio.
// WHY: An Apple Health sample and a planned strength session have different owners.
import Foundation

public struct BallastFeatures: Codable, Equatable, Sendable {
    // Older installations may have shared running only. Preserve that choice until phone migration.
    private var allRecordedSports: Bool?
    public static let bridge: Self = {
        var selection = Self(recovery: true, strength: false, running: true, nutrition: .health)
        selection.allRecordedSports = true
        return selection
    }()

    public var readsAllSports: Bool { allRecordedSports == true || (recovery && strength && running) }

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
        if readsAllSports { return true }
        if WorkoutActivityCatalog.isStrength(workout.activityType) { return strength }
        if WorkoutActivityCatalog.isRunning(workout.activityType) { return running }
        if Self.isSupportedCardio(workout.activityType) { return running || recovery }
        return recovery
    }

    public var training: Bool { strength || running }
    public var active: Bool { training || recovery || scale || nutrition != .off }
    public var usesHealthSummary: Bool { recovery || training || nutrition == .health }
}

extension BallastConfig {
    public var aiEnabled: Bool { scopes.ballastMCP }

    public func permitsAgent(_ id: String) -> Bool {
        scopes.ballastMCP && id != AgentGrant.builtInID && TrainingCalendar.validAgentID(id)
    }
}

extension AgentGrant {
    // Reserved to prevent old in-app grants from ever becoming external credentials.
    public static let builtInID = "ballast.assistant"

    public func limited(to config: BallastConfig) -> Self {
        var result = self
        result.capabilities.formIntersection(config.permitsAgent(agentID) ? AgentCapability.bridge : [])
        guard let source = config.features else { return result }
        // Until the managing iPhone upgrades, retain any narrower source restrictions.
        if !source.recovery { result.capabilities.subtract([.recoveryRead, .medicationsRead]) }
        if !source.running { result.capabilities.subtract([.trainingRead, .trainingWrite]) }
        if !source.usesHealthSummary { result.capabilities.remove(.sync) }
        if !source.training && !source.recovery { result.capabilities.remove(.workoutsRead) }
        if !source.scale && !source.recovery { result.capabilities.remove(.bodyRead) }
        if source.nutrition == .off { result.capabilities.remove(.nutritionRead) }
        return result
    }
}
