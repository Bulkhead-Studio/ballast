import Foundation
import HealthKit
import Testing
@testable import Ballast

@Suite("HealthKitNutritionSync & Macro Math")
struct HealthKitNutritionSyncTests {

    private func makeEphemeralDefaults() -> (UserDefaults, String) {
        let suite = "studio.bulkhead.gram.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        NutritionConfig.setEnabled(true, in: defaults)
        return (defaults, suite)
    }

    @Test("Macro point calorie & gram formula matches spec")
    func macroFormulaMatchesSpec() {
        let log = DailyLog(dateString: "2026-12-09")
        log.proteinPoints = 6.5   // 1300 kcal, 146.25g
        log.carbPoints = 3.0      // 600 kcal, 150g
        log.fatPoints = 2.5       // 300 kcal, 32.5g
        log.alcoholPoints = 1.0   // 200 kcal
        log.cheatPoints = 0.5     // 100 kcal

        #expect(log.estimatedCalories == 2500)
        #expect(log.estimatedProteinGrams == 146.25)
        #expect(log.estimatedCarbGrams == 150.0)
        #expect(log.estimatedFatGrams == 32.5)
    }

    @Test("Recalculate totals replays chronologically and clamps at zero")
    func recalculateTotalsChronological() {
        let log = DailyLog(dateString: "2026-12-09")
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = t1.addingTimeInterval(60)
        let t3 = t2.addingTimeInterval(60)

        // Insert out of chronological order intentionally
        log.entries = [
            PointEntry(category: .protein, delta: -1.0, timestamp: t2),
            PointEntry(category: .protein, delta: 2.0, timestamp: t3),
            PointEntry(category: .protein, delta: 0.5, timestamp: t1),
        ]
        log.recalculateTotals()

        // t1: 0.5 -> t2: max(0, -0.5) = 0 -> t3: 2.0
        #expect(log.proteinPoints == 2.0)
    }

    @Test("Payload builder maps core Dietary* samples with deterministic syncIdentifier and monotonic syncVersion")
    func payloadBuilderCoreSamplesAndMonotonicVersions() throws {
        let (defaults, suite) = makeEphemeralDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: -5 * 3600)) // EST negative offset test

        let versionStore = NutritionSyncVersionStore(defaults: defaults)
        let firstSnapshot = DailyNutritionSnapshot(
            dateString: "2026-12-09",
            proteinPoints: 4.0,
            carbPoints: 2.0,
            fatPoints: 1.5,
            alcoholPoints: 0.5,
            cheatPoints: 0.5
        )

        let firstSamples = NutritionSyncPayloadBuilder.buildSamples(
            for: firstSnapshot,
            versionStore: versionStore,
            calendar: calendar
        )
        #expect(firstSamples.count == 4)

        let byType = Dictionary(uniqueKeysWithValues: firstSamples.map { ($0.quantityType.identifier, $0) })

        let energy = try #require(byType[HKQuantityTypeIdentifier.dietaryEnergyConsumed.rawValue])
        let protein = try #require(byType[HKQuantityTypeIdentifier.dietaryProtein.rawValue])
        let carbs = try #require(byType[HKQuantityTypeIdentifier.dietaryCarbohydrates.rawValue])
        let fat = try #require(byType[HKQuantityTypeIdentifier.dietaryFatTotal.rawValue])

        // 4*200 + 2*200 + 1.5*120 + 0.5*200 + 0.5*200 = 800 + 400 + 180 + 100 + 100 = 1580
        #expect(energy.quantity.doubleValue(for: .kilocalorie()) == 1580)
        #expect(protein.quantity.doubleValue(for: .gram()) == 90.0)
        #expect(carbs.quantity.doubleValue(for: .gram()) == 100.0)
        #expect(fat.quantity.doubleValue(for: .gram()) == 19.5)

        // Verify local calendar day boundary (no UTC shift backwards!)
        let expectedStart = try #require(Date.fromISODateString("2026-12-09", calendar: calendar))
        #expect(energy.startDate == expectedStart)
        #expect(energy.endDate == expectedStart)
        #expect(energy.startDate.isoDateString(calendar: calendar) == "2026-12-09")

        // Verify sync metadata v1
        #expect(energy.metadata?[HKMetadataKeySyncIdentifier] as? String == "studio.bulkhead.gram.daily.2026-12-09.energy")
        #expect((energy.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue == 1)
        #expect(energy.metadata?[HKMetadataKeyWasUserEntered] as? Bool == false)

        versionStore.markSynced(firstSnapshot)

        // Duplicate snapshot skips redundant HealthKit write without querying HKHealthStore
        let dedupSamples = NutritionSyncPayloadBuilder.buildSamples(
            for: firstSnapshot,
            versionStore: versionStore,
            calendar: calendar
        )
        #expect(dedupSamples.isEmpty)

        // Decrement / edit produces identical syncIdentifier with strictly greater syncVersion (v2)
        let editedSnapshot = DailyNutritionSnapshot(
            dateString: "2026-12-09",
            proteinPoints: 0,
            carbPoints: 0,
            fatPoints: 0
        )
        let secondSamples = NutritionSyncPayloadBuilder.buildSamples(
            for: editedSnapshot,
            versionStore: versionStore,
            calendar: calendar
        )
        #expect(secondSamples.count == 4)
        let secondEnergy = try #require(secondSamples.first { $0.quantityType.identifier == HKQuantityTypeIdentifier.dietaryEnergyConsumed.rawValue })
        #expect(secondEnergy.quantity.doubleValue(for: .kilocalorie()) == 0)
        #expect(secondEnergy.metadata?[HKMetadataKeySyncIdentifier] as? String == "studio.bulkhead.gram.daily.2026-12-09.energy")
        #expect((secondEnergy.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue == 2)
    }

    @Test("Optional fiber and water emit when present and overwrite to zero cleanly when cleared")
    func optionalFiberAndWaterOverwriteCleanly() throws {
        let (defaults, suite) = makeEphemeralDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let versionStore = NutritionSyncVersionStore(defaults: defaults)
        let withExtras = DailyNutritionSnapshot(
            dateString: "2026-12-09",
            proteinPoints: 2,
            fiberGrams: 30,
            waterMilliliters: 2500
        )

        let first = NutritionSyncPayloadBuilder.buildSamples(for: withExtras, versionStore: versionStore)
        #expect(first.count == 6)

        let fiber1 = try #require(first.first { $0.quantityType.identifier == HKQuantityTypeIdentifier.dietaryFiber.rawValue })
        let water1 = try #require(first.first { $0.quantityType.identifier == HKQuantityTypeIdentifier.dietaryWater.rawValue })
        #expect(fiber1.quantity.doubleValue(for: .gram()) == 30)
        #expect(water1.quantity.doubleValue(for: .literUnit(with: .milli)) == 2500)
        #expect((fiber1.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue == 1)
        #expect((water1.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue == 1)

        versionStore.markSynced(withExtras)

        // Clearing fiber & water back to nil must still emit 0-value samples at version 2 to replace prior samples
        let cleared = DailyNutritionSnapshot(
            dateString: "2026-12-09",
            proteinPoints: 2,
            fiberGrams: nil,
            waterMilliliters: nil
        )
        let second = NutritionSyncPayloadBuilder.buildSamples(for: cleared, versionStore: versionStore)
        #expect(second.count == 6)

        let fiber2 = try #require(second.first { $0.quantityType.identifier == HKQuantityTypeIdentifier.dietaryFiber.rawValue })
        let water2 = try #require(second.first { $0.quantityType.identifier == HKQuantityTypeIdentifier.dietaryWater.rawValue })
        #expect(fiber2.quantity.doubleValue(for: .gram()) == 0)
        #expect(water2.quantity.doubleValue(for: .literUnit(with: .milli)) == 0)
        #expect((fiber2.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue == 2)
        #expect((water2.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue == 2)
    }

    @Test("NutritionSharedStore handles midnight rollover and drains pending widget taps losslessly")
    func sharedStoreRolloverAndPendingQueue() throws {
        let (defaults, suite) = makeEphemeralDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day1 = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 18)))
        let day2 = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 8)))

        let snap1 = NutritionSharedStore.recordWidgetTap(categoryRaw: "protein", delta: 1.0, now: day1, calendar: calendar, defaults: defaults)
        #expect(snap1?.proteinCurrent == 1.0)
        #expect(snap1?.totalCalories == 200)

        let snap2 = NutritionSharedStore.recordWidgetTap(categoryRaw: "fat", delta: 1.0, now: day1, calendar: calendar, defaults: defaults)
        #expect(snap2?.proteinCurrent == 1.0)
        #expect(snap2?.fatCurrent == 1.0)
        #expect(snap2?.totalCalories == 320)

        // Loading on next calendar day resets current totals while keeping targets intact
        let rolledOver = NutritionSharedStore.loadSnapshot(from: defaults, today: day2, calendar: calendar)
        #expect(rolledOver.dateString == "2026-12-09")
        #expect(rolledOver.proteinCurrent == 0)
        #expect(rolledOver.totalCalories == 0)
        #expect(rolledOver.proteinTarget == 7.0)

        // Pending queue retains both day1 widget taps until drained once
        let drained = NutritionSharedStore.loadPendingDeltas(from: defaults)
        NutritionSharedStore.acknowledgeTaps(Set(drained.map(\.id)), in: defaults)
        #expect(drained.count == 2)
        #expect(drained.map(\.categoryRaw) == ["protein", "fat"])
        #expect(NutritionSharedStore.loadPendingDeltas(from: defaults).isEmpty)
    }
}
