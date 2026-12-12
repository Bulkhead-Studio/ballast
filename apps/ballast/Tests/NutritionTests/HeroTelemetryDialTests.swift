import BulkheadUI
import SwiftUI
import Testing
@testable import Ballast

@Suite("HeroTelemetryDial")
struct HeroTelemetryDialTests {

    @Test("nutrition macro categories map to distinct BulkheadUI ring palettes in Dark and Light modes")
    func distinctCategoryPalettes() {
        for scheme in [ColorScheme.dark, ColorScheme.light] {
            let p = PointCategory.protein.ringPalette(for: scheme)
            let c = PointCategory.carb.ringPalette(for: scheme)
            let f = PointCategory.fat.ringPalette(for: scheme)

            #expect(p != c)
            #expect(c != f)
            #expect(p != f)
        }
    }

    @Test("MacroRingMetric computes progress, grams, and targetGrams accurately")
    func metricMath() {
        let protein = HeroTelemetryDial.MacroRingMetric(category: .protein, current: 3, target: 7)
        #expect(abs(protein.progress - (3.0 / 7.0)) < 0.0001)
        #expect(protein.grams == 67.5)
        #expect(protein.targetGrams == 157.5)

        let zeroTarget = HeroTelemetryDial.MacroRingMetric(category: .fat, current: 1, target: 0)
        #expect(zeroTarget.progress == 0)
    }
}
