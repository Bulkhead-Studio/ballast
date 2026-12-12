// WeighInGuardTests.swift — Unit tests for 3-zone Wrong-Person Guard (Weight + Impedance + Adaptive RSSI), expiry, rollback, and 2D dedup.
// INVARIANT: Uses strictly synthetic weight/impedance/RSSI histories and timestamps (zero personal health data or HealthKit queries).
// WHY: Proves 3-zone separation, same-weight household defense, travel-gap safety, self-calibrating RSSI, expiry pruning, and Codable compatibility.

import Foundation
import Testing
@testable import Ballast

@Suite("WeighInGuard & Deduplicator")
struct WeighInGuardTests {
    private let anchorDate = Date(timeIntervalSince1970: 1_760_000_000)

    private func history(
        weights: [Double],
        impedances: [Int?]? = nil,
        rssis: [Int?]? = nil,
        spacingDays: Double = 1.0,
        endingDaysAgo: Double = 1.0
    ) -> [BaselineWeightPoint] {
        weights.enumerated().map { idx, kg in
            let daysAgo = endingDaysAgo + Double(weights.count - 1 - idx) * spacingDays
            let z = impedances?[idx]
            let rssi = rssis?[idx]
            return BaselineWeightPoint(
                date: anchorDate.addingTimeInterval(-daysAgo * 86_400.0),
                weightKg: kg,
                impedanceOhm: z,
                rssiDbm: rssi
            )
        }
    }

    @Test func coldStartHandlesNormalLightweightAndConfirmAllModes() {
        // Normal first weigh-in auto-accepts.
        let verdict = WeighInGuard.evaluate(
            weightKg: 78.4,
            sampleDate: anchorDate,
            capturedInBackground: true,
            baselineHistory: [],
            settings: .default
        )
        #expect(verdict == .accept(baselineKg: nil, thresholdKg: nil))
        #expect(WeighInGuard.acceptedBand(baselineHistory: [], referenceDate: anchorDate, settings: .default) == nil)

        // Sub-15 kg object on cold start: silently ignored in background, held in foreground so testing stays visible.
        let bgPet = WeighInGuard.evaluate(
            weightKg: 4.2,
            sampleDate: anchorDate,
            capturedInBackground: true,
            baselineHistory: [],
            settings: .default
        )
        if case let .ignore(reason, _, _, _) = bgPet {
            #expect(reason == .lightweightObject)
        } else {
            Issue.record("Expected cold-start 4.2 kg in background to silently ignore, got \(bgPet)")
        }

        let fgWeight = WeighInGuard.evaluate(
            weightKg: 4.2,
            sampleDate: anchorDate,
            capturedInBackground: false,
            baselineHistory: [],
            settings: .default
        )
        if case let .hold(reason, _, _, _, _, _) = fgWeight {
            #expect(reason == .lightweightObject)
        } else {
            Issue.record("Expected cold-start 4.2 kg in foreground to hold visibly, got \(fgWeight)")
        }

        // Confirm-all-in-background holds even cold-start background weigh-ins, while foreground accepts.
        var strictConfirm = WeighInGuardSettings.default
        strictConfirm.confirmAllInBackground = true
        let bgConfirm = WeighInGuard.evaluate(
            weightKg: 78.4,
            sampleDate: anchorDate,
            capturedInBackground: true,
            baselineHistory: [],
            settings: strictConfirm
        )
        if case let .hold(reason, _, _, _, _, _) = bgConfirm {
            #expect(reason == .backgroundConfirmRequired)
        } else {
            Issue.record("Expected confirmAllInBackground cold start to hold, got \(bgConfirm)")
        }
    }

    @Test func threeZonesScaleAcrossBodySizesAndSilentlyDropImpossibleOutliers() {
        let balanced = WeighInGuardSettings(isEnabled: true, sensitivity: .balanced)

        // 50 kg user: Zone 1 = max(2.5, 50*0.035=1.75) = ±2.5 kg; Zone 3 = max(8.0, 5.0) = ±8.0 kg.
        let history50 = history(weights: [49.8, 50.0, 50.2, 50.0])
        if case let .accept(base, limit) = WeighInGuard.evaluate(weightKg: 52.2, sampleDate: anchorDate, capturedInBackground: true, baselineHistory: history50, settings: balanced) {
            #expect(abs((base ?? 0) - 50.0) < 1e-6)
            #expect(abs((limit ?? 0) - 2.5) < 1e-6)
        } else {
            Issue.record("Expected 50 kg user +2.2 kg to auto-accept")
        }
        // Close call (+5.0 kg) -> Zone 2 Hold.
        if case let .hold(reason, base, delta, limit, _, _) = WeighInGuard.evaluate(weightKg: 55.0, sampleDate: anchorDate, capturedInBackground: true, baselineHistory: history50, settings: balanced) {
            #expect(reason == .weightOutOfBand)
            #expect(abs(base - 50.0) < 1e-6)
            #expect(abs(delta - 5.0) < 1e-6)
            #expect(abs(limit - 2.5) < 1e-6)
        } else {
            Issue.record("Expected 55 kg (+5 kg) on 50 kg user to hold in Zone 2")
        }
        // Extreme outlier (+18 kg guest) in background -> Zone 3 Silent Ignore.
        if case let .ignore(reason, base, delta, hard) = WeighInGuard.evaluate(weightKg: 68.0, sampleDate: anchorDate, capturedInBackground: true, baselineHistory: history50, settings: balanced) {
            #expect(reason == .weightOutOfBand)
            #expect(abs(base - 50.0) < 1e-6)
            #expect(abs(delta - 18.0) < 1e-6)
            #expect(abs(hard - 8.0) < 1e-6)
        } else {
            Issue.record("Expected 68 kg (+18 kg) guest on 50 kg user to be silently ignored in background")
        }
        // Same extreme outlier in FOREGROUND -> Zone 2 Hold (never mysteriously vanishes while user watches app).
        if case let .hold(reason, _, _, _, _, _) = WeighInGuard.evaluate(weightKg: 68.0, sampleDate: anchorDate, capturedInBackground: false, baselineHistory: history50, settings: balanced) {
            #expect(reason == .weightOutOfBand)
        } else {
            Issue.record("Expected extreme outlier in foreground to hold visibly instead of silently disappearing")
        }

        // 78 kg user: Zone 1 = max(2.5, 78*0.035=2.73) = ±2.73 kg; Zone 3 = max(8.0, 7.8) = ±8.0 kg.
        let history78 = history(weights: [77.8, 78.0, 78.1, 78.0, 77.9])
        // +2.5 kg overnight cheat meal / glycogen passes Zone 1 cleanly.
        if case let .accept(base, limit) = WeighInGuard.evaluate(weightKg: 80.5, sampleDate: anchorDate, capturedInBackground: true, baselineHistory: history78, settings: balanced) {
            #expect(abs((base ?? 0) - 78.0) < 1e-6)
            #expect(abs((limit ?? 0) - 2.73) < 1e-6)
        } else {
            Issue.record("Expected 78 kg +2.5 kg cheat meal to pass Zone 1")
        }
        // +5.0 kg roommate -> Zone 2 Hold.
        if case let .hold(reason, _, delta, _, _, _) = WeighInGuard.evaluate(weightKg: 83.0, sampleDate: anchorDate, capturedInBackground: true, baselineHistory: history78, settings: balanced) {
            #expect(reason == .weightOutOfBand)
            #expect(abs(delta - 5.0) < 1e-6)
        } else {
            Issue.record("Expected 83 kg (+5 kg) on 78 kg user to hold")
        }
        // -15.0 kg spouse/partner -> Zone 3 Silent Ignore.
        if case .ignore = WeighInGuard.evaluate(weightKg: 63.0, sampleDate: anchorDate, capturedInBackground: true, baselineHistory: history78, settings: balanced) {
            // Expected
        } else {
            Issue.record("Expected 63 kg (-15 kg) partner on 78 kg user to be silently ignored")
        }

        // 120 kg user: Zone 1 = max(2.5, 120*0.035=4.2) = ±4.2 kg; Zone 3 = max(8.0, 12.0) = ±12.0 kg.
        let history120 = history(weights: [119.6, 120.0, 120.4, 120.0])
        if case let .accept(_, limit) = WeighInGuard.evaluate(weightKg: 124.0, sampleDate: anchorDate, capturedInBackground: true, baselineHistory: history120, settings: balanced) {
            #expect(abs((limit ?? 0) - 4.2) < 1e-6)
        } else {
            Issue.record("Expected 120 kg +4.0 kg fluctuation to auto-accept")
        }
        // -8.0 kg on 120 kg user -> Zone 2 Hold (within 10% = 12 kg).
        if case .hold = WeighInGuard.evaluate(weightKg: 112.0, sampleDate: anchorDate, capturedInBackground: true, baselineHistory: history120, settings: balanced) {
            // Expected
        } else {
            Issue.record("Expected 112 kg (-8 kg) on 120 kg user to hold in Zone 2")
        }
        // -15.0 kg on 120 kg user -> Zone 3 Silent Ignore (> 12 kg).
        if case .ignore = WeighInGuard.evaluate(weightKg: 105.0, sampleDate: anchorDate, capturedInBackground: true, baselineHistory: history120, settings: balanced) {
            // Expected
        } else {
            Issue.record("Expected 105 kg (-15 kg) on 120 kg user to silently ignore in Zone 3")
        }
    }

    @Test func sameWeightHouseholdImpedanceGuardCatchesDifferentBodyComp() {
        let balanced = WeighInGuardSettings.default
        // Owner ~78 kg, barefoot impedance ~460 Ω (threshold = max(65, 460 * 0.14 = 64) = 65 Ω).
        let points = history(
            weights: [77.9, 78.0, 78.1, 78.0],
            impedances: [455, 460, 468, 458]
        )

        let band = WeighInGuard.acceptedBand(baselineHistory: points, referenceDate: anchorDate, settings: balanced)
        #expect(band?.medianImpedanceOhm == 459)
        #expect(band?.impedanceThresholdOhm == 65)

        // Owner weighing at 78.2 kg with normal 480 Ω -> Zone 1 Accept.
        if case .accept = WeighInGuard.evaluate(
            weightKg: 78.2,
            impedanceOhm: 480,
            sampleDate: anchorDate,
            capturedInBackground: true,
            baselineHistory: points,
            settings: balanced
        ) {} else {
            Issue.record("Expected same-weight owner with normal impedance to auto-accept")
        }

        // Same-weight partner (78.1 kg!) with 590 Ω (+131 Ω) -> Zone 2 Hold (.impedanceMismatch).
        let partnerVerdict = WeighInGuard.evaluate(
            weightKg: 78.1,
            impedanceOhm: 590,
            sampleDate: anchorDate,
            capturedInBackground: true,
            baselineHistory: points,
            settings: balanced
        )
        if case let .hold(reason, _, _, _, baseZ, _) = partnerVerdict {
            #expect(reason == .impedanceMismatch)
            #expect(baseZ == 459)
        } else {
            Issue.record("Expected same-weight partner with 590 Ω to hold for impedance mismatch, got \(partnerVerdict)")
        }

        // Socked weigh-in (nil impedance) does not falsely trigger impedance mismatch.
        if case .accept = WeighInGuard.evaluate(
            weightKg: 78.1,
            impedanceOhm: nil,
            sampleDate: anchorDate,
            capturedInBackground: true,
            baselineHistory: points,
            settings: balanced
        ) {} else {
            Issue.record("Expected socked weigh-in with matching weight to auto-accept")
        }

        // Disabling impedance guard lets it pass.
        var noZ = balanced
        noZ.impedanceGuardEnabled = false
        if case .accept = WeighInGuard.evaluate(
            weightKg: 78.1,
            impedanceOhm: 590,
            sampleDate: anchorDate,
            capturedInBackground: true,
            baselineHistory: points,
            settings: noZ
        ) {} else {
            Issue.record("Expected disabled impedance guard to accept")
        }
    }

    @Test func adaptiveProximityGuardSelfCalibratesToUserHabit() {
        let balanced = WeighInGuardSettings.default

        // Representative RSSI aggregation filters CoreBluetooth 127 sentinel.
        #expect(WeighInGuard.representativeRSSI([127, 0]) == nil)
        #expect(WeighInGuard.representativeRSSI([-62, -54]) == -54)
        #expect(WeighInGuard.representativeRSSI([-52, -55, -70]) == -55)

        // User A brings phone to bathroom (median -54 dBm >= -66 dBm -> far cutoff = min(-69, -72) = -72 dBm).
        let nearHabit = history(
            weights: [77.9, 78.0, 78.1, 78.0],
            impedances: [458, 460, 462, 460],
            rssis: [-52, -54, -56, -54]
        )
        let nearBand = WeighInGuard.acceptedBand(baselineHistory: nearHabit, referenceDate: anchorDate, settings: balanced)
        #expect(nearBand?.medianNearRSSIDbm == -54)
        #expect(nearBand?.farRSSIThresholdDbm == -72)

        // Owner standing near scale (-58 dBm) -> Zone 1 Accept.
        if case .accept = WeighInGuard.evaluate(
            weightKg: 78.1,
            impedanceOhm: 462,
            rssiDbm: -58,
            sampleDate: anchorDate,
            capturedInBackground: true,
            baselineHistory: nearHabit,
            settings: balanced
        ) {} else {
            Issue.record("Expected nearby weigh-in to auto-accept")
        }

        // Identical-weight & identical-impedance housemate while owner's phone is in bedroom (-81 dBm) -> Zone 2 Hold (.phoneFarAway).
        let farVerdict = WeighInGuard.evaluate(
            weightKg: 78.1,
            impedanceOhm: 462,
            rssiDbm: -81,
            sampleDate: anchorDate,
            capturedInBackground: true,
            baselineHistory: nearHabit,
            settings: balanced
        )
        if case let .hold(reason, _, _, _, _, baseRSSI) = farVerdict {
            #expect(reason == .phoneFarAway)
            #expect(baseRSSI == -54)
        } else {
            Issue.record("Expected far-away background reading to hold for proximity, got \(farVerdict)")
        }

        // Same -81 dBm while Ballast is explicitly open in foreground -> Zone 1 Accept.
        if case .accept = WeighInGuard.evaluate(
            weightKg: 78.1,
            impedanceOhm: 462,
            rssiDbm: -81,
            sampleDate: anchorDate,
            capturedInBackground: false,
            baselineHistory: nearHabit,
            settings: balanced
        ) {} else {
            Issue.record("Expected foreground reading not to hold on RSSI")
        }

        // User B normally leaves phone on bedroom nightstand (median -79 dBm < -66 dBm): proximity guard stays passive!
        let nightstandHabit = history(
            weights: [77.9, 78.0, 78.1, 78.0],
            rssis: [-78, -80, -79, -79]
        )
        let nightstandBand = WeighInGuard.acceptedBand(baselineHistory: nightstandHabit, referenceDate: anchorDate, settings: balanced)
        #expect(nightstandBand?.medianNearRSSIDbm == nil)
        #expect(nightstandBand?.farRSSIThresholdDbm == nil)
        if case .accept = WeighInGuard.evaluate(
            weightKg: 78.1,
            rssiDbm: -82,
            sampleDate: anchorDate,
            capturedInBackground: true,
            baselineHistory: nightstandHabit,
            settings: balanced
        ) {} else {
            Issue.record("Expected nightstand user's normal far weigh-in not to falsely hold")
        }
    }

    @Test func confirmAllInBackgroundHoldsCloseCallsWhileStillDroppingExtremeOutliers() {
        var settings = WeighInGuardSettings.default
        settings.confirmAllInBackground = true
        let points = history(weights: [79.8, 80.0, 80.2])

        // Exact match in background -> Hold with .backgroundConfirmRequired.
        let bgClose = WeighInGuard.evaluate(
            weightKg: 80.1,
            sampleDate: anchorDate,
            capturedInBackground: true,
            baselineHistory: points,
            settings: settings
        )
        if case let .hold(reason, _, _, _, _, _) = bgClose {
            #expect(reason == .backgroundConfirmRequired)
        } else {
            Issue.record("Expected background confirm hold, got \(bgClose)")
        }

        // Exact match in foreground -> Auto-Accept.
        if case .accept = WeighInGuard.evaluate(
            weightKg: 80.1,
            sampleDate: anchorDate,
            capturedInBackground: false,
            baselineHistory: points,
            settings: settings
        ) {} else {
            Issue.record("Expected foreground reading to auto-accept even in confirmAllInBackground mode")
        }

        // Extreme -22 kg outlier in background -> still silently ignored so Watch isn't spammed.
        if case .ignore = WeighInGuard.evaluate(
            weightKg: 58.0,
            sampleDate: anchorDate,
            capturedInBackground: true,
            baselineHistory: points,
            settings: settings
        ) {} else {
            Issue.record("Expected extreme outlier to stay silently ignored even in confirmAllInBackground mode")
        }
    }

    @Test func timeGapWideningExpandsToleranceAndPausesSilentIgnoreAfter30Days() {
        let balanced = WeighInGuardSettings(isEnabled: true, sensitivity: .balanced)
        // Baseline 80.0 kg -> base balanced threshold = max(2.5, 80 * 0.035) = 2.8 kg.

        // Exactly 7 days -> 0.0 kg widening, silent ignore still active.
        let sevenDays = history(weights: [79.9, 80.0, 80.1], spacingDays: 1.0, endingDaysAgo: 7.0)
        let band7 = WeighInGuard.acceptedBand(baselineHistory: sevenDays, referenceDate: anchorDate, settings: balanced)
        #expect(abs((band7?.thresholdKg ?? 0) - 2.8) < 1e-6)
        #expect(band7?.allowsSilentIgnore == true)

        // 17 days away -> +1.0 kg auto widening (3.8 kg), +2.0 kg hard widening (10.0 kg), silent ignore still active.
        let seventeenDays = history(weights: [79.9, 80.0, 80.1], spacingDays: 1.0, endingDaysAgo: 17.0)
        let band17 = WeighInGuard.acceptedBand(baselineHistory: seventeenDays, referenceDate: anchorDate, settings: balanced)
        #expect(abs((band17?.thresholdKg ?? 0) - 3.8) < 1e-6)
        #expect(abs((band17?.hardIgnoreThresholdKg ?? 0) - 10.0) < 1e-6)
        #expect(band17?.allowsSilentIgnore == true)

        // 60 days away -> auto capped at +2.5 kg (5.3 kg), and silent ignore PAUSES so returning -12 kg holds instead of dropping!
        let sixtyDays = history(weights: [79.9, 80.0, 80.1], spacingDays: 1.0, endingDaysAgo: 60.0)
        let band60 = WeighInGuard.acceptedBand(baselineHistory: sixtyDays, referenceDate: anchorDate, settings: balanced)
        #expect(abs((band60?.thresholdKg ?? 0) - 5.3) < 1e-6)
        #expect(band60?.allowsSilentIgnore == false)

        if case let .hold(reason, _, _, _, _, _) = WeighInGuard.evaluate(
            weightKg: 68.0,
            sampleDate: anchorDate,
            capturedInBackground: true,
            baselineHistory: sixtyDays,
            settings: balanced
        ) {
            #expect(reason == .weightOutOfBand)
        } else {
            Issue.record("Expected >30d gap return weigh-in at -12 kg to hold instead of silently ignoring")
        }
    }

    @Test func windowPrefersLast14DaysWhenAtLeast3PointsOtherwiseFallsBackToMostRecent5() {
        let balanced = WeighInGuardSettings(isEnabled: true, sensitivity: .balanced)

        let mixedHistory: [BaselineWeightPoint] = [
            BaselineWeightPoint(date: anchorDate.addingTimeInterval(-1 * 86_400), weightKg: 74.9),
            BaselineWeightPoint(date: anchorDate.addingTimeInterval(-4 * 86_400), weightKg: 75.0),
            BaselineWeightPoint(date: anchorDate.addingTimeInterval(-10 * 86_400), weightKg: 75.1),
            BaselineWeightPoint(date: anchorDate.addingTimeInterval(-20 * 86_400), weightKg: 90.0),
            BaselineWeightPoint(date: anchorDate.addingTimeInterval(-25 * 86_400), weightKg: 90.0),
            BaselineWeightPoint(date: anchorDate.addingTimeInterval(-30 * 86_400), weightKg: 90.0)
        ]
        let bandRecent = WeighInGuard.acceptedBand(baselineHistory: mixedHistory, referenceDate: anchorDate, settings: balanced)
        #expect(abs((bandRecent?.baselineKg ?? 0) - 75.0) < 1e-6)

        let sparseHistory: [BaselineWeightPoint] = [
            BaselineWeightPoint(date: anchorDate.addingTimeInterval(-2 * 86_400), weightKg: 75.0),
            BaselineWeightPoint(date: anchorDate.addingTimeInterval(-6 * 86_400), weightKg: 75.2),
            BaselineWeightPoint(date: anchorDate.addingTimeInterval(-18 * 86_400), weightKg: 82.0),
            BaselineWeightPoint(date: anchorDate.addingTimeInterval(-22 * 86_400), weightKg: 82.0),
            BaselineWeightPoint(date: anchorDate.addingTimeInterval(-26 * 86_400), weightKg: 82.0),
            BaselineWeightPoint(date: anchorDate.addingTimeInterval(-30 * 86_400), weightKg: 99.0)
        ]
        let bandFallback = WeighInGuard.acceptedBand(baselineHistory: sparseHistory, referenceDate: anchorDate, settings: balanced)
        #expect(abs((bandFallback?.baselineKg ?? 0) - 82.0) < 1e-6)
    }

    @Test func allFourPresetsAndDisabledToggleBehaveAsSpecified() {
        let baseHistory = history(weights: [79.8, 80.0, 80.2])

        // Strict: max(2.0, 80 * 0.025 = 2.0) = 2.0 kg.
        let strict = WeighInGuardSettings(isEnabled: true, sensitivity: .strict)
        #expect(abs((WeighInGuard.acceptedBand(baselineHistory: baseHistory, referenceDate: anchorDate, settings: strict)?.thresholdKg ?? 0) - 2.0) < 1e-6)
        if case .accept = WeighInGuard.evaluate(weightKg: 82.0, sampleDate: anchorDate, baselineHistory: baseHistory, settings: strict) {} else {
            Issue.record("Expected exact strict boundary to accept")
        }
        if case .hold = WeighInGuard.evaluate(weightKg: 82.1, sampleDate: anchorDate, baselineHistory: baseHistory, settings: strict) {} else {
            Issue.record("Expected above strict boundary to hold")
        }

        // Balanced: max(2.5, 80 * 0.035 = 2.8) = 2.8 kg.
        let balanced = WeighInGuardSettings(isEnabled: true, sensitivity: .balanced)
        #expect(abs((WeighInGuard.acceptedBand(baselineHistory: baseHistory, referenceDate: anchorDate, settings: balanced)?.thresholdKg ?? 0) - 2.8) < 1e-6)

        // Relaxed: max(4.0, 80 * 0.06 = 4.8) = 4.8 kg.
        let relaxed = WeighInGuardSettings(isEnabled: true, sensitivity: .relaxed)
        #expect(abs((WeighInGuard.acceptedBand(baselineHistory: baseHistory, referenceDate: anchorDate, settings: relaxed)?.thresholdKg ?? 0) - 4.8) < 1e-6)

        // Custom: clamped to 1.5...15.0, and hard ignore stays at least auto + 1.0 kg.
        let customLow = WeighInGuardSettings(isEnabled: true, sensitivity: .custom, customThresholdKg: 0.5)
        #expect(customLow.customThresholdKg == 1.5)
        let customHigh = WeighInGuardSettings(isEnabled: true, sensitivity: .custom, customThresholdKg: 25.0)
        #expect(customHigh.customThresholdKg == 15.0)
        let bandCustomHigh = WeighInGuard.acceptedBand(baselineHistory: baseHistory, referenceDate: anchorDate, settings: customHigh)
        #expect((bandCustomHigh?.hardIgnoreThresholdKg ?? 0) >= 16.0)

        // Disabled toggle accepts even extreme deltas.
        let disabled = WeighInGuardSettings(isEnabled: false, sensitivity: .strict)
        #expect(WeighInGuard.evaluate(weightKg: 40.0, sampleDate: anchorDate, baselineHistory: baseHistory, settings: disabled) == .accept(baselineKg: nil, thresholdKg: nil))
    }

    @Test func pruningExpiredHeldWeighInsRemovesStaleEntriesAndReturnsIDs() {
        let freshID = UUID()
        let boundaryExpiredID = UUID()
        let oldID = UUID()

        let items = [
            HeldWeighIn(id: freshID, date: anchorDate.addingTimeInterval(-47 * 3600), weightKg: 74.0, impedanceOhm: nil, baselineKg: 78.0, deltaKg: -4.0, thresholdKg: 2.8, capturedInBackground: true),
            HeldWeighIn(id: boundaryExpiredID, date: anchorDate.addingTimeInterval(-48 * 3600), weightKg: 74.5, impedanceOhm: nil, baselineKg: 78.0, deltaKg: -3.5, thresholdKg: 2.8, capturedInBackground: true),
            HeldWeighIn(id: oldID, date: anchorDate.addingTimeInterval(-90 * 3600), weightKg: 73.0, impedanceOhm: nil, baselineKg: 78.0, deltaKg: -5.0, thresholdKg: 2.8, capturedInBackground: true)
        ]

        let result = WeighInGuard.pruningExpired(items, now: anchorDate, expiryHours: 48)
        #expect(result.active.map(\.id) == [freshID])
        #expect(Set(result.expiredIDs) == Set([boundaryExpiredID, oldID]))
    }

    @Test func baselineRefreshPreservesBLEMetadataAndRollbackRemovesPoint() {
        let d1 = anchorDate.addingTimeInterval(-86_400)
        let d2 = anchorDate.addingTimeInterval(-2 * 86_400)

        let existing = [
            BaselineWeightPoint(date: d1, weightKg: 78.2, impedanceOhm: 462, rssiDbm: -54),
            BaselineWeightPoint(date: d2, weightKg: 78.0, impedanceOhm: 458, rssiDbm: -56)
        ]

        let entries = [
            HealthWeighIn(id: UUID(), date: d1.addingTimeInterval(5), weightKg: 78.2, bodyFatPercent: 15.0, bmi: 24.5, leanMassKg: 66.5, waistCm: nil, sourceName: "Ballast", isOwnedByBallast: true, capturedInBackground: true, ownedSampleUUIDs: [], externalUUID: nil),
            HealthWeighIn(id: UUID(), date: d2, weightKg: 78.0, bodyFatPercent: 15.0, bmi: 24.4, leanMassKg: 66.3, waistCm: nil, sourceName: "Ballast", isOwnedByBallast: true, capturedInBackground: true, ownedSampleUUIDs: [], externalUUID: nil)
        ]

        let refreshed = WeighInGuard.baselinePoints(from: entries, preservingMetadataFrom: existing)
        #expect(refreshed.count == 2)
        #expect(refreshed[0].impedanceOhm == 462)
        #expect(refreshed[0].rssiDbm == -54)
        #expect(refreshed[1].impedanceOhm == 458)
        #expect(refreshed[1].rssiDbm == -56)

        // Removing rolled-back entry drops only the matching point.
        let rolledBack = WeighInGuard.removingBaselinePoint(date: d1, weightKg: 78.2, from: refreshed)
        #expect(rolledBack.count == 1)
        #expect(abs(rolledBack[0].weightKg - 78.0) < 1e-6)
    }

    @Test func codableForwardCompatibilityForSettingsPointsHeldAndReceipts() throws {
        // Legacy partial settings JSON fills new fields with defaults.
        let legacySettingsJSON = Data(#"{"isEnabled": true, "sensitivity": "strict", "customThresholdKg": 3.5}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(WeighInGuardSettings.self, from: legacySettingsJSON)
        #expect(decodedLegacy.isEnabled == true)
        #expect(decodedLegacy.sensitivity == .strict)
        #expect(decodedLegacy.ignoreExtremeOutliers == true)
        #expect(decodedLegacy.confirmAllInBackground == false)
        #expect(decodedLegacy.impedanceGuardEnabled == true)
        #expect(decodedLegacy.proximityGuardEnabled == true)
        #expect(decodedLegacy.holdExpiryHours == 48)

        // Legacy BaselineWeightPoint without impedance/rssi decodes cleanly.
        let legacyPointJSON = Data(#"{"date": 1000, "weightKg": 78.5}"#.utf8)
        let decodedPoint = try JSONDecoder().decode(BaselineWeightPoint.self, from: legacyPointJSON)
        #expect(decodedPoint.weightKg == 78.5)
        #expect(decodedPoint.impedanceOhm == nil)
        #expect(decodedPoint.rssiDbm == nil)

        // Legacy HeldWeighIn without reason/rssi decodes cleanly.
        let partialHeldJSON = Data(#"{"weightKg": 61.4, "unknownFutureField": "ok"}"#.utf8)
        let decodedPartialHeld = try JSONDecoder().decode(HeldWeighIn.self, from: partialHeldJSON)
        #expect(decodedPartialHeld.weightKg == 61.4)
        #expect(decodedPartialHeld.reason == .weightOutOfBand)
        #expect(decodedPartialHeld.rssiDbm == nil)

        // AutoSyncedReceipt round-trip.
        let receipt = AutoSyncedReceipt(
            id: UUID(),
            externalUUID: "scale-test",
            date: anchorDate,
            weightKg: 78.2,
            sampleUUIDs: [UUID(), UUID()],
            previousImpedanceWeightKg: 78.0,
            previousImpedanceOhm: 460,
            previousRSSIDbm: -54
        )
        let receiptData = try JSONEncoder().encode(receipt)
        #expect(try JSONDecoder().decode(AutoSyncedReceipt.self, from: receiptData) == receipt)
    }

    @Test func deduplicatorIs2DWeightAndImpedanceAware() {
        let t0: TimeInterval = 1_760_000_000

        // Same weight + same impedance 3s later -> suppressed.
        #expect(
            WeighInDeduplicator.shouldSuppress(
                weightKg: 78.1,
                impedanceOhm: 462,
                now: t0 + 3.0,
                lastCommitEpoch: t0,
                lastCommitWeightKg: 78.0,
                lastCommitImpedanceOhm: 460,
                windowSeconds: 25.0
            ) == true
        )

        // Same weight (+0.2 kg) but DIFFERENT person's impedance (+120 Ω >= 40 Ω) 10s later -> NOT suppressed!
        #expect(
            WeighInDeduplicator.shouldSuppress(
                weightKg: 78.2,
                impedanceOhm: 580,
                now: t0 + 10.0,
                lastCommitEpoch: t0,
                lastCommitWeightKg: 78.0,
                lastCommitImpedanceOhm: 460,
                windowSeconds: 25.0
            ) == false
        )

        // Different weight (+0.6 kg) -> NOT suppressed.
        #expect(
            WeighInDeduplicator.shouldSuppress(
                weightKg: 78.6,
                impedanceOhm: 460,
                now: t0 + 5.0,
                lastCommitEpoch: t0,
                lastCommitWeightKg: 78.0,
                lastCommitImpedanceOhm: 460,
                windowSeconds: 25.0
            ) == false
        )

        // Same weight after 25s window -> NOT suppressed.
        #expect(
            WeighInDeduplicator.shouldSuppress(
                weightKg: 78.0,
                impedanceOhm: 460,
                now: t0 + 25.0,
                lastCommitEpoch: t0,
                lastCommitWeightKg: 78.0,
                lastCommitImpedanceOhm: 460,
                windowSeconds: 25.0
            ) == false
        )
    }
}
