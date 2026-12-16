import Foundation

/// Biological sex used for BMR calculation.
enum BiologicalSex: String, CaseIterable, Codable, Sendable {
    case male
    case female

    var displayName: String {
        switch self {
        case .male: "Male"
        case .female: "Female"
        }
    }
}

/// Activity multiplier for TDEE calculation.
enum ActivityLevel: String, CaseIterable, Codable, Sendable {
    case sedentary
    case active
    case veryActive

    var displayName: String {
        switch self {
        case .sedentary: "Sedentary"
        case .active: "Active"
        case .veryActive: "Very Active"
        }
    }

    var subtitle: String {
        switch self {
        case .sedentary: "Desk job, little exercise"
        case .active: "Regular training, 3-5×/week"
        case .veryActive: "Daily training or physical job"
        }
    }

    /// Body-weight multiplier for TDEE (kcal per kg of bodyweight).
    var multiplier: Double {
        switch self {
        case .sedentary: 29
        case .active: 33
        case .veryActive: 37
        }
    }
}

/// Calorie adjustment relative to TDEE.
enum NutritionGoal: String, CaseIterable, Codable, Sendable {
    case lose
    case maintain
    case gain

    var displayName: String {
        switch self {
        case .lose: "Lose Weight"
        case .maintain: "Maintain Weight"
        case .gain: "Gain Weight"
        }
    }

    var subtitle: String {
        switch self {
        case .lose: "~0.4 kg/week deficit"
        case .maintain: "Maintain current weight"
        case .gain: "~0.2 kg/week surplus"
        }
    }

    /// Calorie delta applied to TDEE.
    var calorieDelta: Double {
        switch self {
        case .lose: -400
        case .maintain: 0
        case .gain: +250
        }
    }
}

/// Three training schedule archetypes used in weekly day distribution.
enum DayType: String, CaseIterable, Codable, Identifiable, Sendable {
    case training, rest, social
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .training: "Training Day"
        case .rest: "Rest Day"
        case .social: "Social Day"
        }
    }

    var emoji: String {
        switch self {
        case .training: "🏋️"
        case .rest: "🛏️"
        case .social: "👥"
        }
    }
}
