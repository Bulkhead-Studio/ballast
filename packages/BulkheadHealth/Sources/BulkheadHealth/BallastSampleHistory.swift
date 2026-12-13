// BallastSampleHistory — Identifies records from the retired 35-day welcome demo.
// INVARIANT: Read-only exclusion before counts, limits, scoring and agent queries.
// WHY: The demo shared the live container and even used “Apple Watch” as its source.

import Foundation
import BulkheadCore

extension CoordinatedContainerFileStore {
    static let samplePrefix = "00000000-0000-4000-8000-00000000"
    static let sampleJournalOffsets = [2, 6, 12, 18, 25]
    static let sampleGramOffsets = [4, 10, 16, 22, 28]

    static func isSampleCandidateWorkoutID(_ id: UUID) -> Bool {
        let raw = id.uuidString
        guard raw.hasPrefix(samplePrefix), let number = Int(raw.suffix(4)) else { return false }
        switch number {
        case 1, 2: return true
        case 1003...1033 where (number - 1000).isMultiple(of: 3): return true
        default: return false
        }
    }

    static func isSample(_ record: WorkoutDeltaRecord) -> Bool {
        let id = record.externalUUID.uuidString
        guard id.hasPrefix(samplePrefix), let number = Int(id.suffix(4)),
              record.sourceName == "Apple Watch", record.trainingPlanID == nil else { return false }

        let expected: (String, String, Double, Double, Double)
        switch number {
        case 1: expected = ("running", "Tempo 4×1K", 2640, 8200, 164)
        case 2: expected = ("running", "Sunday 10K", 2790, 10040, 158)
        case 1003...1033 where (number - 1000).isMultiple(of: 3):
            expected = (number - 1000).isMultiple(of: 6)
                ? ("cycling", "Zone 2 Ride", 3300, 24500, 142)
                : ("running", "Aerobic 6K", 2100, 6200, 152)
        default: return false
        }
        return record.activityType == expected.0 && record.brandName == expected.1 &&
            record.durationSeconds == expected.2 && record.distanceMeters == expected.3 &&
            record.averageHeartRateBPM == expected.4
    }

    static func isSample(_ day: DailyHealthSummary) -> Bool {
        day.sleep?.efficiencyPercent == 96.4 && day.sleep?.wakeTime == day.updatedAt &&
            day.recovery?.oxygenSaturationPercent == 98.2 && day.recovery?.hrvSampleContext == "native_sleep_rmssd" &&
            day.bodyComposition?.sourceName == "Tare" && day.bodyComposition?.measuredAt == day.updatedAt.addingTimeInterval(900) &&
            day.nutrition == NutritionSummary(energyKcal: 2320, proteinGrams: 176, carbohydratesGrams: 235, fatGrams: 72)
    }

    func isSample(_ entry: JournalEntry) -> Bool {
        entry.note == "20m sauna + electrolytes" &&
            entry.tags == [JournalTagEntry(tag: "sauna"), JournalTagEntry(tag: "magnesium")] &&
            hasSampleRun(after: entry.day, offsets: Self.sampleJournalOffsets)
    }

    func isSample(_ context: GramSiblingDailyContext) -> Bool {
        context.alcoholPoints == 2 && context.cheatPoints == 0 && context.mealCount == 3 &&
            context.lastMealTimestamp == nil &&
            hasSampleRun(after: context.day, offsets: Self.sampleGramOffsets, generatedAt: context.updatedAt)
    }

    /// Scans workout filenames without coordinating individual files to locate any legacy demo marker day.
    func sampleMarkerWorkoutDays() -> [String] {
        let roots = hasSeparateHealthCache ? [healthCacheURL, rootURL] : [rootURL]
        let markerID = Self.samplePrefix + "0001"
        var days = Set<String>()
        for base in roots {
            let dir = base.appendingPathComponent(BulkheadContainerLayout.workoutsDirectory, isDirectory: true)
            guard let files = try? listJSONFiles(in: dir) else { continue }
            for file in files {
                guard let day = Self.workoutDayPrefix(for: file),
                      let id = Self.workoutUUID(for: file),
                      id.uuidString == markerID else { continue }
                days.insert(day)
            }
        }
        return Array(days)
    }

    // Journal and Gram lack unique IDs. Require the marker run on the exact demo calendar.
    // Day strings are civil dates, so travelling after the demo must not shift their offsets.
    private func hasSampleRun(after day: String, offsets: [Int], generatedAt: Date? = nil) -> Bool {
        guard let date = BulkheadHealthCodec.date(fromDayString: day, timeZone: .gmt) else { return false }
        let roots = hasSeparateHealthCache ? [healthCacheURL, rootURL] : [rootURL]
        for base in roots {
            let runs = base.appendingPathComponent(BulkheadContainerLayout.workoutsDirectory)
            for offset in offsets {
                let anchor = date.addingTimeInterval(Double(offset) * 86400)
                let key = BulkheadHealthCodec.dayString(from: anchor, timeZone: .gmt)
                let file = runs.appendingPathComponent("\(key)_\(Self.samplePrefix)0001.json")
                guard let data = try? readData(from: file),
                      let run = try? BulkheadHealthCodec.makeDecoder().decode(WorkoutDeltaRecord.self, from: data),
                      Self.isSample(run), run.externalUUID.uuidString == Self.samplePrefix + "0001" else { continue }
                if let generatedAt, abs(generatedAt.timeIntervalSince(run.start)) > 18 * 3600 { continue }
                return true
            }
        }
        return false
    }
}
