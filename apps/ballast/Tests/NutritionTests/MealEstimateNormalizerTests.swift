import Foundation
import Testing
@testable import Ballast

@Suite("MealEstimateNormalizer")
struct MealEstimateNormalizerTests {
    @Test("Clamps out-of-range values and snaps macros to 0.5 increments")
    func clampsAndSnapsDefaultIncrement() {
        let raw = MealEstimateResult(
            title: "  Grilled Salmon\n& Rice  ",
            emoji: "🍣 extra",
            proteinPoints: 1.74,
            carbPoints: 1.26,
            fatPoints: -0.8,
            alcoholPoints: .nan,
            cheatPoints: 14.2,
            rationale: "  200g salmon\nwith rice  "
        )

        let normalized = MealEstimateNormalizer.normalize(raw, increment: 0.5)
        #expect(normalized.title == "Grilled Salmon & Rice")
        #expect(normalized.emoji == "🍣")
        #expect(normalized.proteinPoints == 1.5)
        #expect(normalized.carbPoints == 1.5)
        #expect(normalized.fatPoints == 0)
        #expect(normalized.alcoholPoints == 0)
        #expect(normalized.cheatPoints == 10.0)
        #expect(normalized.rationale == "200g salmon with rice")
        #expect(normalized.estimatedCalories == 2600)
    }

    @Test("Respects custom increment and falls back cleanly on blank title and non-emoji")
    func customIncrementAndFallbacks() {
        let raw = MealEstimateResult(
            title: "   \n  ",
            emoji: "abc",
            proteinPoints: 1.38,
            carbPoints: 0.62,
            fatPoints: 0.13,
            alcoholPoints: .infinity,
            cheatPoints: 0,
            rationale: ""
        )

        let normalized = MealEstimateNormalizer.normalize(raw, increment: 0.25)
        #expect(normalized.title == "Meal")
        #expect(normalized.emoji == "🍽️")
        #expect(normalized.proteinPoints == 1.5)
        #expect(normalized.carbPoints == 0.5)
        #expect(normalized.fatPoints == 0.25)
        #expect(normalized.alcoholPoints == 0)
        #expect(normalized.hasAnyPoints == true)
    }
}
