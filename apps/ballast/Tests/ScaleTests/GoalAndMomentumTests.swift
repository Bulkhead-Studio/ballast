// GoalAndMomentumTests.swift — Unit tests for Period-Aware Trends, Weight Goals, Weekly Averages, Momentum, Smart Body Fat, and 4 kg Guard.
// INVARIANT: Uses strictly synthetic datasets and fixed UTC calendar dates (zero personal health data or HealthKit queries).
// WHY: Proves every v0.6.0 domain calculation deterministically before UI & hardware deployment.

import BulkheadSignals
import Foundation
import Testing
@testable import Ballast

@Suite("Goals, Momentum, Smart Body Fat & 4kg Guard")
struct GoalAndMomentumTests {
    private let utcCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        cal.firstWeekday = 1 // Sunday-start week
        return cal
    }()

    private func utcDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 8) -> Date {
        utcCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func makeEntry(date: Date, weight: Double, fat: Double? = nil, waist: Double? = nil) -> HealthWeighIn {
        HealthWeighIn(
            id: UUID(),
            date: date,
            weightKg: weight,
            bodyFatPercent: fat,
            bmi: weight / (1.78 * 1.78),
            leanMassKg: fat.map { weight * (1.0 - $0 / 100.0) },
            waistCm: waist,
            sourceName: "Ballast",
            isOwnedByBallast: true,
            capturedInBackground: false,
            ownedSampleUUIDs: [],
            externalUUID: nil
        )
    }

    @Test func periodAwareTrendsAdaptSmoothingAndDirectionPerWindow() {
        // 180-day trajectory: steady cut from 86.0 -> 78.0 over first 150 days, then slight rebound +1.4 kg in last 25 days.
        let end = utcDate(2026, 12, 10)
        var entries: [HealthWeighIn] = []
        for offset in 0...175 {
            let day = utcCalendar.date(byAdding: .day, value: -offset, to: end)!
            let weight: Double
            if offset <= 25 {
                // Recent rebound upward toward 79.4 kg today (offset 0 = 79.4, offset 25 = 78.0)
                weight = 78.0 + Double(25 - offset) * (1.4 / 25.0)
            } else {
                // Prior 150 days dropped linearly from 86.0 down to 78.0
                weight = 78.0 + Double(offset - 25) * (8.0 / 150.0)
            }
            entries.append(makeEntry(date: day, weight: weight))
        }

        let analysis = BodyMeasurementTrendEngine.analyze(entries.map(\.measurement), metric: .weight, calendar: utcCalendar)
        let w30 = analysis.window(for: .thirtyDays, calendar: utcCalendar)
        let w180 = analysis.window(for: .sixMonths, calendar: utcCalendar)

        #expect(w30.smoothingDays == 7)
        #expect(w180.smoothingDays == 21)
        // 30D window reflects the recent upward rebound; 6M window reflects the overall -6+ kg drop!
        #expect(w30.windowDirection == .increasing)
        #expect((w30.windowDelta ?? 0) > 0.5)
        #expect(w180.windowDirection == .decreasing)
        #expect((w180.windowDelta ?? 0) < -5.0)
    }

    @Test func weeklyAveragesAndMomentumComputeExactWoWAndRate() {
        // 4 full weeks dropping exactly -0.07 kg/day (-0.49 kg/week, ~ -540 kcal/day).
        // End on Saturday 2026-12-12 so 4 complete Sun-Sat weeks exist cleanly.
        let end = utcDate(2026, 12, 12)
        var entries: [HealthWeighIn] = []
        for offset in 0..<28 {
            let day = utcCalendar.date(byAdding: .day, value: -offset, to: end)!
            let w = 78.0 + Double(offset) * 0.07
            entries.append(makeEntry(date: day, weight: w))
        }

        let analysis = BodyMeasurementTrendEngine.analyze(entries.map(\.measurement), metric: .weight, calendar: utcCalendar)
        #expect(analysis.weeklyAverages.count == 4)

        let thisWeek = analysis.weeklyAverages[0]
        let lastWeek = analysis.weeklyAverages[1]
        #expect(thisWeek.isCurrentWeek == true)
        #expect(thisWeek.dayCount == 7)
        #expect(lastWeek.dayCount == 7)
        // Each week mean shifts by exactly -0.49 kg.
        #expect(abs((thisWeek.deltaFromPreviousWeek ?? 0) - (-0.49)) < 0.02)
        #expect(thisWeek.isLowConfidence == false)

        let mom = analysis.momentum
        #expect(mom != nil)
        #expect(abs((mom?.ratePerWeek ?? 0) - (-0.49)) < 0.04)
        #expect(abs((mom?.percentPerWeek ?? 0) - ((-0.49 / 78.21) * 100.0)) < 0.08)
        #expect(mom?.state == .steadyPace)
    }

    @Test func momentumAbsorbsShortWaterWhooshWithoutSpiking() {
        // 30 days dropping steadily at -0.42 kg/week (-0.06 kg/day), followed by a sudden 3-day -1.4 kg water whoosh.
        // Because momentum runs OLS over 21-28d smoothed Trend Weight, it stays realistic (~-0.5 to -0.65)
        // instead of spiking to -1.0+ kg/wk.
        let end = utcDate(2026, 12, 10)
        var entries: [HealthWeighIn] = []
        for offset in 0..<35 {
            let day = utcCalendar.date(byAdding: .day, value: -offset, to: end)!
            let base = 78.0 + Double(offset) * 0.06
            let whoosh = offset < 3 ? -1.4 : 0.0
            entries.append(makeEntry(date: day, weight: base + whoosh))
        }

        let analysis = BodyMeasurementTrendEngine.analyze(entries.map(\.measurement), metric: .weight, calendar: utcCalendar)
        let rate = analysis.momentum?.ratePerWeek ?? -99
        #expect(rate < -0.35 && rate > -0.75)
    }

    @Test func momentumDetectsPlateauCorrectly() {
        let end = utcDate(2026, 12, 10)
        var entries: [HealthWeighIn] = []
        for offset in 0..<28 {
            let day = utcCalendar.date(byAdding: .day, value: -offset, to: end)!
            // Tiny ±0.05 kg oscillation around 78.0 kg -> flat plateau
            let wave = (offset % 2 == 0) ? 0.05 : -0.05
            entries.append(makeEntry(date: day, weight: 78.0 + wave))
        }

        let analysis = BodyMeasurementTrendEngine.analyze(entries.map(\.measurement), metric: .weight, calendar: utcCalendar)
        #expect(analysis.momentum?.state == .plateau)
        #expect(abs(analysis.momentum?.ratePerWeek ?? 99) < 0.1)
    }

    @Test func weightGoalInfersPhasesFiltersWindowAndComputesETA() {
        let end = utcDate(2026, 12, 10)
        let goalStart = utcCalendar.date(byAdding: .day, value: -30, to: end)!
        // Dropped from 80.1 -> 78.0 over 30 days (-0.49 kg/wk). Target = 75.0 kg (~3.0 kg remaining -> ~6.1 weeks).
        var entries: [HealthWeighIn] = []
        for offset in 0...45 {
            let day = utcCalendar.date(byAdding: .day, value: -offset, to: end)!
            let w = 78.0 + Double(offset) * 0.07
            entries.append(makeEntry(date: day, weight: w))
        }

        let analysis = BodyMeasurementTrendEngine.analyze(entries.map(\.measurement), metric: .weight, calendar: utcCalendar)

        // Auto -> Cutting
        let cutGoal = WeightGoal(isEnabled: true, targetWeightKg: 75.0, startDate: goalStart, phasePreference: .auto)
        let cutProgress = WeightGoalEngine.evaluate(goal: cutGoal, analysis: analysis, calendar: utcCalendar)
        #expect(cutProgress?.resolvedPhase == .cutting)
        #expect((cutProgress?.progressFraction ?? 0) > 0.35 && (cutProgress?.progressFraction ?? 1) < 0.60)
        #expect(cutProgress?.isGoalReached == false)
        #expect(cutProgress?.estimatedWeeksRemaining != nil)
        #expect(abs((cutProgress?.estimatedWeeksRemaining ?? 0) - 6.5) < 1.0)

        // Goal range window slices cleanly from goalStart -> end.
        let goalWindow = analysis.window(for: .goal, goalStartDate: goalStart, calendar: utcCalendar)
        #expect(goalWindow.range == .goal)
        #expect(goalWindow.points.first?.date == utcCalendar.startOfDay(for: goalStart))
        #expect(goalWindow.points.last?.date == utcCalendar.startOfDay(for: end))

        // Auto -> Bulking
        let bulkGoal = WeightGoal(isEnabled: true, targetWeightKg: 84.0, startDate: goalStart, phasePreference: .auto)
        #expect(bulkGoal.resolvedPhase(startWeightKg: 78.0) == .bulking)
        // Moving downward during a bulk -> no ETA fabricated
        let bulkProgress = WeightGoalEngine.evaluate(goal: bulkGoal, analysis: analysis, calendar: utcCalendar)
        #expect(bulkProgress?.estimatedWeeksRemaining == nil)

        // Auto -> Maintenance (when target is within ±0.5 kg of start-date trend weight)
        let maintGoal = WeightGoal(isEnabled: true, targetWeightKg: 78.2, startDate: end, phasePreference: .auto, maintenanceBandKg: 1.0)
        #expect(maintGoal.resolvedPhase(startWeightKg: 78.0) == .maintenance)
        let maintProgress = WeightGoalEngine.evaluate(goal: maintGoal, analysis: analysis, calendar: utcCalendar)
        #expect(maintProgress?.resolvedPhase == .maintenance)
        #expect(maintProgress?.progressFraction == nil)
        #expect(maintProgress?.isWithinMaintenanceBand == true)

        // Explicit maintenance override works even when startDate weight was higher.
        let explicitMaint = WeightGoal(isEnabled: true, targetWeightKg: 78.2, startDate: goalStart, phasePreference: .maintenance, maintenanceBandKg: 1.0)
        let explicitMaintProgress = WeightGoalEngine.evaluate(goal: explicitMaint, analysis: analysis, calendar: utcCalendar)
        #expect(explicitMaintProgress?.resolvedPhase == .maintenance)
        #expect(explicitMaintProgress?.progressFraction == nil)
        #expect(explicitMaintProgress?.isWithinMaintenanceBand == true)
    }

    @Test func smartBodyFatComputesUSNavyAndRFMFallbackAndBlendsOffset() {
        // Male 178 cm, 81 cm waist, 38.5 cm neck -> U.S. Navy ~12.8%
        let navyMale = SmartBodyFat.estimate(waistCm: 81.0, heightCm: 178.0, sex: .male, neckCm: 38.5)
        #expect(navyMale?.method == .usNavy)
        #expect(abs((navyMale?.bodyFatPercent ?? 0) - 12.8) <= 0.3)

        // Female 165 cm, 72 cm waist, 33 cm neck, 96 cm hip -> U.S. Navy ~22.0%
        let navyFemale = SmartBodyFat.estimate(waistCm: 72.0, heightCm: 165.0, sex: .female, neckCm: 33.0, hipCm: 96.0)
        #expect(navyFemale?.method == .usNavy)
        #expect((navyFemale?.bodyFatPercent ?? 0) > 18.0 && (navyFemale?.bodyFatPercent ?? 0) < 28.0)

        // Without neck -> falls back cleanly to Woolcott RFM (64 - 20 * 178 / 81 = 20.0%)
        let rfmMale = SmartBodyFat.estimate(waistCm: 81.0, heightCm: 178.0, sex: .male, neckCm: nil)
        #expect(rfmMale?.method == .rfm)
        #expect(abs((rfmMale?.bodyFatPercent ?? 0) - 20.0) <= 0.2)

        // First tape anchor locks directly; subsequent anchor blends 65% new / 35% previous.
        var profile = UserProfile(heightCm: 178, ageYears: 34, sex: .male, isAthlete: false, formula: .yolanda)
        let firstOffset = SmartBodyFat.anchoredOffset(targetFatPercent: 14.0, weightKg: 78.0, impedanceOhm: 480, profile: profile)
        #expect(firstOffset != nil)

        profile.bodyFatOffsetPercent = firstOffset ?? 0
        profile.lastTapeAnchor = TapeFatAnchor(
            date: utcDate(2026, 12, 1),
            estimatedFatPercent: 14.0,
            method: .usNavy,
            waistCm: 81.0,
            appliedOffsetPercent: firstOffset ?? 0
        )
        let secondIdeal = BodyComposition.calibrationOffset(targetFatPercent: 12.0, weightKg: 78.0, impedanceOhm: 480, profile: profile)!
        let blended = SmartBodyFat.anchoredOffset(targetFatPercent: 12.0, weightKg: 78.0, impedanceOhm: 480, profile: profile)!
        let expectedBlended = ((0.65 * secondIdeal + 0.35 * (firstOffset ?? 0)) * 10.0).rounded() / 10.0
        #expect(abs(blended - expectedBlended) <= 0.1)
    }

    @Test func lightweight4KgReadingHoldsInForegroundAndSilentlyIgnoresInBackground() {
        let now = utcDate(2026, 12, 10)
        let history = [
            BaselineWeightPoint(date: utcDate(2026, 12, 9), weightKg: 77.8),
            BaselineWeightPoint(date: utcDate(2026, 12, 8), weightKg: 78.0),
            BaselineWeightPoint(date: utcDate(2026, 12, 7), weightKg: 77.9)
        ]

        // Foreground: holds visibly so testing with a 4 kg weight never vanishes silently.
        let fgWithBaseline = WeighInGuard.evaluate(
            weightKg: 4.2,
            sampleDate: now,
            capturedInBackground: false,
            baselineHistory: history,
            settings: .default
        )
        if case let .hold(reason, base, delta, _, _, _) = fgWithBaseline {
            #expect(reason == .lightweightObject)
            #expect(abs(base - 77.9) < 0.1)
            #expect(abs(delta - (4.2 - 77.9)) < 0.1)
        } else {
            Issue.record("Expected 4.2 kg foreground reading to be held against 77.9 kg baseline, got \(fgWithBaseline)")
        }

        // Background: Zone 3 silently ignores sub-15 kg objects (pets/bags) with zero notification clutter.
        let bgWithBaseline = WeighInGuard.evaluate(
            weightKg: 4.2,
            sampleDate: now,
            capturedInBackground: true,
            baselineHistory: history,
            settings: .default
        )
        if case let .ignore(reason, _, _, _) = bgWithBaseline {
            #expect(reason == .lightweightObject)
        } else {
            Issue.record("Expected 4.2 kg background reading to be silently ignored, got \(bgWithBaseline)")
        }

        // Cold start in foreground also holds sub-15 kg objects so a 4 kg test object never pollutes Apple Health.
        let coldStartFg = WeighInGuard.evaluate(
            weightKg: 4.2,
            sampleDate: now,
            capturedInBackground: false,
            baselineHistory: [],
            settings: .default
        )
        if case let .hold(reason, _, _, _, _, _) = coldStartFg {
            #expect(reason == .lightweightObject)
        } else {
            Issue.record("Expected 4.2 kg foreground reading to be held on cold start, got \(coldStartFg)")
        }
    }
}
