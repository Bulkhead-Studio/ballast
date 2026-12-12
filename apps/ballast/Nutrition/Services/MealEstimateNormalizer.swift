// MealEstimateNormalizer — Validate suggested values before displaying them for review.
// INVARIANT: Sanitize labels and normalize finite point values before they enter the sliders.
// WHY: Estimates are proposals until the athlete confirms them.

import Foundation

struct MealEstimateResult: Equatable, Sendable {
    let title: String
    let emoji: String
    let proteinPoints: Double
    let carbPoints: Double
    let fatPoints: Double
    let alcoholPoints: Double
    let cheatPoints: Double
    let rationale: String

    var estimatedCalories: Double {
        (proteinPoints * PointCategory.protein.caloriesPerPoint) +
        (carbPoints * PointCategory.carb.caloriesPerPoint) +
        (fatPoints * PointCategory.fat.caloriesPerPoint) +
        (alcoholPoints * PointCategory.alcohol.caloriesPerPoint) +
        (cheatPoints * PointCategory.cheat.caloriesPerPoint)
    }

    var hasAnyPoints: Bool {
        proteinPoints > 0 || carbPoints > 0 || fatPoints > 0 || alcoholPoints > 0 || cheatPoints > 0
    }
}

enum MealEstimateNormalizer: Sendable {
    static let maxMacroPoints: Double = 10.0
    static let defaultFallbackTitle = "Meal"
    static let defaultFallbackEmoji = "🍽️"

    static func normalize(
        _ raw: MealEstimateResult,
        increment: Double = 0.5,
        maxPoints: Double = maxMacroPoints
    ) -> MealEstimateResult {
        let safeIncrement = (increment.isFinite && increment > 0) ? increment : 0.5
        let safeMax = (maxPoints.isFinite && maxPoints > 0) ? maxPoints : maxMacroPoints

        return MealEstimateResult(
            title: sanitizeTitle(raw.title),
            emoji: sanitizeEmoji(raw.emoji),
            proteinPoints: snapAndClamp(raw.proteinPoints, increment: safeIncrement, maxPoints: safeMax),
            carbPoints: snapAndClamp(raw.carbPoints, increment: safeIncrement, maxPoints: safeMax),
            fatPoints: snapAndClamp(raw.fatPoints, increment: safeIncrement, maxPoints: safeMax),
            alcoholPoints: snapAndClamp(raw.alcoholPoints, increment: safeIncrement, maxPoints: safeMax),
            cheatPoints: snapAndClamp(raw.cheatPoints, increment: safeIncrement, maxPoints: safeMax),
            rationale: sanitizeRationale(raw.rationale)
        )
    }

    static func snapAndClamp(_ value: Double, increment: Double = 0.5, maxPoints: Double = maxMacroPoints) -> Double {
        guard value.isFinite, value > 0 else { return 0 }
        let safeIncrement = (increment.isFinite && increment > 0) ? increment : 0.5
        let safeMax = (maxPoints.isFinite && maxPoints > 0) ? maxPoints : maxMacroPoints
        let clamped = min(max(value, 0), safeMax)
        let steps = (clamped / safeIncrement).rounded()
        let snapped = min(max(steps * safeIncrement, 0), safeMax)
        // Avoid floating-point artifacts such as 1.5000000000000002 or -0.0.
        let rounded = (snapped * 1000).rounded() / 1000
        return rounded == 0 ? 0 : rounded
    }

    static func sanitizeTitle(_ raw: String) -> String {
        let singleLine = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !singleLine.isEmpty else { return defaultFallbackTitle }
        if singleLine.count > 48 {
            return String(singleLine.prefix(48)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return singleLine
    }

    static func sanitizeEmoji(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for char in trimmed {
            if char.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x238C) }) {
                return String(char)
            }
        }
        return defaultFallbackEmoji
    }

    static func sanitizeRationale(_ raw: String) -> String {
        let singleLine = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if singleLine.count > 140 {
            return String(singleLine.prefix(137)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        return singleLine
    }
}
