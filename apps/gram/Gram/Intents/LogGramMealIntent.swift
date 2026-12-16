// LogGramMealIntent — Silent Siri, Shortcuts & Action Button AppIntent for zero-friction meal logging.
// INVARIANT: Runs completely in background (openAppWhenRun = false), clamps negative values to 0, updates
// live GramWidgetSnapshot + pendingMeals queue atomically, and never touches network or HealthKit reads.
// WHY: Lets Shortcuts, Siri, and Action Button workflows log full multi-macro meals in <1s without launching UI.

import AppIntents
import Foundation
import WidgetKit

struct LogGramMealIntent: AppIntent {
    static let title: LocalizedStringResource = "Log Meal in Gram"
    static let description = IntentDescription("Log macro points and optional fiber or water directly into Gram.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Protein Points", default: 0)
    var protein: Double

    @Parameter(title: "Carb Points", default: 0)
    var carbs: Double

    @Parameter(title: "Fat Points", default: 0)
    var fat: Double

    @Parameter(title: "Alcohol Points", default: 0)
    var alcohol: Double

    @Parameter(title: "Cheat Points", default: 0)
    var cheat: Double

    @Parameter(title: "Meal Label")
    var label: String?

    @Parameter(title: "Emoji")
    var emoji: String?

    @Parameter(title: "Fiber (g)")
    var fiberGrams: Double?

    @Parameter(title: "Water (mL)")
    var waterMilliliters: Double?

    init() {}

    init(
        protein: Double = 0,
        carbs: Double = 0,
        fat: Double = 0,
        alcohol: Double = 0,
        cheat: Double = 0,
        label: String? = nil,
        emoji: String? = nil,
        fiberGrams: Double? = nil,
        waterMilliliters: Double? = nil
    ) {
        self.protein = protein
        self.carbs = carbs
        self.fat = fat
        self.alcohol = alcohol
        self.cheat = cheat
        self.label = label
        self.emoji = emoji
        self.fiberGrams = fiberGrams
        self.waterMilliliters = waterMilliliters
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = execute()
        return .result(dialog: IntentDialog(stringLiteral: outcome.summary))
    }

    @discardableResult
    func execute(
        now: Date = .now,
        calendar: Calendar = .current,
        defaults: UserDefaults = GramConfig.sharedDefaults,
        reloadWidgets: Bool = true
    ) -> (meal: PendingExternalMeal?, summary: String) {
        guard GramConfig.storeReady(in: defaults) else {
            return (nil, "Open Gram to finish setting up your food log.")
        }
        let p = Self.sanitizedNonNegative(protein)
        let c = Self.sanitizedNonNegative(carbs)
        let f = Self.sanitizedNonNegative(fat)
        let a = Self.sanitizedNonNegative(alcohol)
        let x = Self.sanitizedNonNegative(cheat)
        let fiber = fiberGrams.map(Self.sanitizedNonNegative).flatMap { $0 > 0 ? $0 : nil }
        let water = waterMilliliters.map(Self.sanitizedNonNegative).flatMap { $0 > 0 ? $0 : nil }

        guard [p, c, f, a, x].allSatisfy({ $0 <= 100 }), (fiber ?? 0) <= 500, (water ?? 0) <= 50_000 else {
            return (nil, "Check the meal amounts and try again.")
        }
        guard p > 0 || c > 0 || f > 0 || a > 0 || x > 0 || fiber != nil || water != nil else {
            return (nil, "Nothing to log — specify at least one point, fiber, or water value.")
        }

        let trimmedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let displayLabel = trimmedLabel.isEmpty ? "Meal" : trimmedLabel
        let trimmedEmoji = emoji?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEmoji = (trimmedEmoji?.isEmpty == false) ? trimmedEmoji : nil

        let meal = PendingExternalMeal(
            dateString: now.isoDateString(calendar: calendar),
            proteinPoints: p,
            carbPoints: c,
            fatPoints: f,
            alcoholPoints: a,
            cheatPoints: x,
            fiberGrams: fiber,
            waterMilliliters: water,
            label: displayLabel,
            emoji: cleanEmoji,
            timestamp: now
        )

        guard GramSharedStore.recordExternalMeal(meal, now: now, calendar: calendar, defaults: defaults) != nil else {
            return (nil, "Open Gram to finish setting up your food log.")
        }
        if reloadWidgets {
            WidgetCenter.shared.reloadAllTimelines()
        }

        return (meal, Self.formatSummary(for: meal))
    }

    static func formatSummary(for meal: PendingExternalMeal) -> String {
        var parts: [String] = []
        if meal.proteinPoints > 0 { parts.append("\(meal.proteinPoints.pointString)P") }
        if meal.carbPoints > 0 { parts.append("\(meal.carbPoints.pointString)C") }
        if meal.fatPoints > 0 { parts.append("\(meal.fatPoints.pointString)F") }
        if meal.alcoholPoints > 0 { parts.append("\(meal.alcoholPoints.pointString)A") }
        if meal.cheatPoints > 0 { parts.append("\(meal.cheatPoints.pointString)X") }

        let kcal = Int(meal.estimatedCalories.rounded())
        if kcal > 0 {
            parts.append("\(kcal) kcal")
        }
        if let fiber = meal.fiberGrams, fiber > 0 {
            parts.append("\(Int(fiber.rounded()))g fiber")
        }
        if let water = meal.waterMilliliters, water > 0 {
            parts.append("\(Int(water.rounded())) mL")
        }

        return "Logged \(meal.label) (\(parts.joined(separator: " · "))) in Gram."
    }

    private static func sanitizedNonNegative(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return max(0, value)
    }
}

struct GramAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: LogGramMealIntent(),
            phrases: [
                "Log a meal in \(.applicationName)",
                "Log points in \(.applicationName)"
            ],
            shortTitle: "Log Meal",
            systemImageName: "fork.knife"
        )
    }
}
