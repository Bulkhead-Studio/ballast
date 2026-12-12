// BallastJournalEngine — Lifestyle Journal tags & paired next-day Recovery/Sleep/HRV Impact Matrix.
// INVARIANT: Pure Sendable models & deterministic paired-delta math; requires minimum sample counts
// (>= 3 with-tag and >= 3 without-tag days) before reporting directional habit impact.
// WHY: Replaces opaque journal correlations with auditable on-device statistics shared with ballast-mcp.

import Foundation

public struct JournalTagEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String { tag }
    public let tag: String
    public let value: Double?
    public let unit: String?
    public let source: String

    public init(tag: String, value: Double? = nil, unit: String? = nil, source: String = "manual") {
        self.tag = Self.canonicalTag(tag)
        self.value = value
        self.unit = unit
        self.source = source
    }

    public static func canonicalTag(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")
    }
}

public struct JournalEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String { day }
    public let day: String
    public let tags: [JournalTagEntry]
    public let note: String?
    public let updatedAt: Date

    public init(
        day: String,
        tags: [JournalTagEntry],
        note: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.day = day
        self.tags = tags
        self.note = note
        self.updatedAt = updatedAt
    }
}

public struct JournalTagImpact: Codable, Equatable, Identifiable, Sendable {
    public var id: String { tag }
    public let tag: String
    public let withTagDays: Int
    public let withoutTagDays: Int
    public let nextDayRecoveryDelta: Double?
    public let nextDaySleepHoursDelta: Double?
    public let nextDayHRVPercentDelta: Double?
    public let confidence: BaselineConfidence
    public let summary: String

    public init(
        tag: String,
        withTagDays: Int,
        withoutTagDays: Int,
        nextDayRecoveryDelta: Double?,
        nextDaySleepHoursDelta: Double?,
        nextDayHRVPercentDelta: Double?,
        confidence: BaselineConfidence,
        summary: String
    ) {
        self.tag = tag
        self.withTagDays = withTagDays
        self.withoutTagDays = withoutTagDays
        self.nextDayRecoveryDelta = nextDayRecoveryDelta
        self.nextDaySleepHoursDelta = nextDaySleepHoursDelta
        self.nextDayHRVPercentDelta = nextDayHRVPercentDelta
        self.confidence = confidence
        self.summary = summary
    }
}

public struct WeightTagImpact: Codable, Equatable, Identifiable, Sendable {
    public var id: String { tag }
    public let tag: String
    public let withTagPairs: Int
    public let comparisonPairs: Int
    public let residualDeltaKg: Double
    public let transientRateWithTag: Double
    public let transientRateWithoutTag: Double
}

public enum JournalImpactCalculator: Sendable {
    public static let minimumPairs = 3

    private static func tagsByDay(_ entries: [JournalEntry]) -> [String: Set<String>] {
        Dictionary(grouping: entries, by: \.day).mapValues { Set($0.flatMap { $0.tags.map(\.tag) }) }
    }

    // Journal keys already represent local civil days. Move between keys independently of DST.
    private static func previousDay(_ day: String) -> String? {
        guard let date = BulkheadHealthCodec.date(fromDayString: day, timeZone: .gmt) else { return nil }
        return BulkheadHealthCodec.dayString(from: date.addingTimeInterval(-86400), timeZone: .gmt)
    }

    /// Only a logged day can be a comparison for weight. An absent journal says nothing about habits.
    /// Classification has finished before journal tags enter this calculation.
    public static func weightImpacts(
        entries: [JournalEntry], points: [BodyTrendPoint], minSamplesPerGroup: Int = minimumPairs
    ) -> [WeightTagImpact] {
        struct Pair {
            let tags: Set<String>
            let residual: Double
            let spike: Bool
        }
        let minimum = max(minimumPairs, minSamplesPerGroup)
        let tags = tagsByDay(entries)
        let pairs = points.compactMap { point -> Pair? in
            guard let previous = previousDay(point.day), let recorded = tags[previous],
                  let residual = point.residual, residual.isFinite,
                  let status = point.classification,
                  ["none", "confirmedTransient", "confirmedSustained"].contains(status) else { return nil }
            return Pair(tags: recorded, residual: residual,
                        spike: status == "confirmedTransient" && point.kind == "spike" && residual > 0)
        }
        guard pairs.contains(where: \.spike) else { return [] }
        return ["late_meal", "alcohol", "travel", "illness", "creatine"].compactMap { tag in
            let logged = pairs.filter { $0.tags.contains(tag) }
            let comparison = pairs.filter { !$0.tags.contains(tag) }
            guard logged.count >= minimum, comparison.count >= minimum,
                  let withMean = mean(logged.map(\.residual)), let otherMean = mean(comparison.map(\.residual)) else { return nil }
            return WeightTagImpact(
                tag: tag, withTagPairs: logged.count, comparisonPairs: comparison.count,
                residualDeltaKg: round2(withMean - otherMean),
                transientRateWithTag: Double(logged.count(where: \.spike)) / Double(logged.count),
                transientRateWithoutTag: Double(comparison.count(where: \.spike)) / Double(comparison.count)
            )
        }
    }

    public static func computeImpacts(
        entries: [JournalEntry],
        dailySummaries: [DailyHealthSummary],
        workouts: [WorkoutDeltaRecord],
        engine: BallastPhysiologyEngine = BallastPhysiologyEngine(),
        minSamplesPerGroup: Int = minimumPairs,
        days: Int? = nil
    ) -> [JournalTagImpact] {
        struct Outcome {
            let tags: Set<String>
            let recovery: Double?
            let sleep: Double?
            let hrv: Double?
            let source: NightlyVital?
        }
        let minimum = max(minimumPairs, minSamplesPerGroup)
        let tags = tagsByDay(entries)
        let allTags = Set(tags.values.joined()).sorted()
        guard !allTags.isEmpty else { return [] }
        let sortedDays = dailySummaries.sorted { $0.day < $1.day }
        let available = Set(sortedDays.map(\.day))
        let workoutsByDay = Dictionary(grouping: workouts) { BulkheadHealthCodec.dayString(from: $0.start, timeZone: engine.timeZone) }
        let outcomes = sortedDays.suffix(max(0, days ?? sortedDays.count)).compactMap { summary -> Outcome? in
            guard let previous = previousDay(summary.day), available.contains(previous) else { return nil }
            let sleep = summary.sleep?.totalHours
            let hrv = summary.recovery?.hrvRMSSDMs ?? summary.recovery?.hrvSDNNMs
            guard sleep != nil || summary.recovery != nil else { return nil }
            let cockpit = engine.dailyScores(targetDay: summary.day,
                through: Array(sortedDays.prefix { $0.day <= summary.day }), workoutsByDay: workoutsByDay)
            return Outcome(tags: tags[previous] ?? [], recovery: cockpit.recovery.map { Double($0.score) },
                           sleep: sleep, hrv: hrv, source: NightlyVital.hrvSource(summary.recovery))
        }

        var impacts: [JournalTagImpact] = []
        for tag in allTags {
            let logged = outcomes.filter { $0.tags.contains(tag) }
            let comparison = outcomes.filter { !$0.tags.contains(tag) }
            guard min(logged.count, comparison.count) >= minimum else { continue }
            func difference(_ key: KeyPath<Outcome, Double?>, source: NightlyVital? = nil) -> Double? {
                let a = logged.filter { source == nil || $0.source == source }.compactMap { $0[keyPath: key] }
                let b = comparison.filter { source == nil || $0.source == source }.compactMap { $0[keyPath: key] }
                guard min(a.count, b.count) >= minimum, let first = mean(a), let second = mean(b) else { return nil }
                if source != nil { return second > 0 ? round1((first - second) * 100 / second) : nil }
                return first - second
            }
            let rec = difference(\.recovery).map(round1)
            let sleep = difference(\.sleep).map(round2)
            let hrv: Double? = [NightlyVital.nativeRMSSD, .heartbeatRMSSD, .sdnn].compactMap { difference(\.hrv, source: $0) }.first
            guard rec != nil || sleep != nil || hrv != nil else { continue }
            let description = rec.map { String(format: "%+.1f recovery points", $0) } ?? "insufficient recovery pairs"
            impacts.append(JournalTagImpact(
                tag: tag, withTagDays: logged.count, withoutTagDays: comparison.count,
                nextDayRecoveryDelta: rec, nextDaySleepHoursDelta: sleep, nextDayHRVPercentDelta: hrv,
                confidence: min(logged.count, comparison.count) >= 10 ? .calibrated : .calibrating,
                summary: "\(tag) · \(description) across \(logged.count) logged days"
            ))
        }
        return impacts.sorted { abs($0.nextDayRecoveryDelta ?? 0) > abs($1.nextDayRecoveryDelta ?? 0) }
    }

    private static func mean(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    private static func round1(_ v: Double) -> Double { (v * 10.0).rounded() / 10.0 }
    private static func round2(_ v: Double) -> Double { (v * 100.0).rounded() / 100.0 }
}
