// TrainingTrendsTests — Test the dashboard from recorded sessions through the visible series.
// INVARIANT: A repeated source UUID, stale reading or missing zone must not inflate a card.
// The comparison straddles a daylight saving change.
import Foundation
import Testing
@testable import BulkheadHealth

@Test func trainingWeekUsesLocalCivilDaysAndOnlyRecordedNumbers() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    func date(_ day: String) -> Date { BulkheadHealthCodec.date(fromDayString: day, timeZone: zone)! }
    let now = date("2026-03-10").addingTimeInterval(12 * 3600)
    func activity(_ name: String, _ day: String, _ minutes: Double, _ kcal: Double? = nil) -> WorkoutDeltaRecord {
        let start = date(day).addingTimeInterval(3600)
        return .init(externalUUID: UUID(), activityType: name, start: start, end: start.addingTimeInterval(minutes * 60),
                     durationSeconds: minutes * 60, distanceMeters: name == "running" ? 5000 : nil,
                     activeEnergyKcal: kcal, heartRateZones: name == "cycling" ? [.init(zoneIndex: 2, durationSeconds: 2220)] : [])
    }
    let run = activity("running", "2026-03-04", 30, 260)
    let data = TrainingTrends(workouts: [run, run, activity("cycling", "2026-03-10", 48),
                                       activity("walking", "2026-03-08", 64, 150),
                                       activity("walking", "2026-02-25", 119, 125),
                                       activity("strength_training", "2026-03-10", 60),
                                       activity("running", "2026-03-11", 20)],
                              strength: nil, vo2: [], recovery: [.init(date: now, value: 31),
                                  .init(date: now.addingTimeInterval(-60), value: 35),
                                  .init(date: date("2026-03-03"), value: 29)], now: now, timeZone: zone)
    #expect(data.start == date("2026-03-04"))
    #expect(data.series[.time]?.line == [0,30,30,30,30,94,94,142])
    #expect(data.series[.time]?.change == 23)
    #expect(data.series[.running]?.value == 5)
    #expect(data.series[.energy]?.value == 410)
    #expect(data.incompleteEnergy && data.series[.energy]?.change == nil)
    #expect(data.sports.first?.name == "Walking" && data.zones.first?.minutes == 37)
    #expect(data.series[.recovery]?.line == [35,31])
    #expect(data.series[.recovery]?.change == 2)
    #expect(!data.hasData(.sets) && !data.hasData(.vo2))
    let empty = TrainingTrends(workouts: [], strength: nil, vo2: [], recovery: [], now: now)
    #expect(TrainingMetric.allCases.allSatisfy { !empty.hasData($0) })
}
