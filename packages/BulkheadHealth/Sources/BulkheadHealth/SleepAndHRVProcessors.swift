// SleepAndHRVProcessors — Deterministic multi-source sleep deduplication and nocturnal RMSSD HRV extraction.
// INVARIANT: Pure Sendable value transforms with zero HealthKit singleton state; overlapping sleep sources
// never double-count duration and ectopic/gapped beat intervals are rejected before RMSSD computation.
// WHY: Hardware-agnostic Recovery and Sleep scores fail on Apple Watch + Oura/Eight Sleep without exact
// interval flattening and sleep-window HRV isolation.

import Foundation

public enum SleepStageKind: String, Codable, Equatable, Sendable {
    case inBed
    case awake
    case asleepCore
    case asleepDeep
    case asleepREM
    case asleepUnspecified

    public var isAsleep: Bool {
        switch self {
        case .asleepCore, .asleepDeep, .asleepREM, .asleepUnspecified: true
        case .inBed, .awake: false
        }
    }

    public var specificityRank: Int {
        switch self {
        case .asleepDeep, .asleepREM, .asleepCore, .awake: 2
        case .asleepUnspecified: 1
        case .inBed: 0
        }
    }
}

public struct RawSleepInterval: Equatable, Sendable {
    public let start: Date
    public let end: Date
    public let stage: SleepStageKind
    public let sourceName: String
    public let sourceBundleID: String

    public init(
        start: Date,
        end: Date,
        stage: SleepStageKind,
        sourceName: String = "",
        sourceBundleID: String = ""
    ) {
        self.start = start
        self.end = end
        self.stage = stage
        self.sourceName = sourceName
        self.sourceBundleID = sourceBundleID
    }
}

public enum SleepIntervalDeduplicator: Sendable {
    /// Maximum awake/unrecorded gap within a single sleep episode (45 minutes).
    public static let maxEpisodeGapSeconds: TimeInterval = 45 * 60
    /// Minimum asleep duration for a daytime bout to be counted as a nap (15 minutes).
    public static let minNapDurationSeconds: TimeInterval = 15 * 60
    /// Minimum asleep duration for a shift-work fallback primary episode outside 02:00–16:00 (3 hours).
    public static let minShiftPrimaryDurationSeconds: TimeInterval = 3 * 3600

    private struct FlattenedSegment {
        let start: Date
        let end: Date
        let stage: SleepStageKind
        let sourceKey: String
    }

    private struct SleepEpisode {
        let segments: [FlattenedSegment]
        let inBedRanges: [(Date, Date)]
        let sources: Set<String>

        var start: Date {
            let segMin = segments.map(\.start).min()
            let bedMin = inBedRanges.map(\.0).min()
            switch (segMin, bedMin) {
            case let (a?, b?): return min(a, b)
            case let (a?, nil): return a
            case let (nil, b?): return b
            case (nil, nil): return .distantPast
            }
        }

        var end: Date {
            let segMax = segments.map(\.end).max()
            let bedMax = inBedRanges.map(\.1).max()
            switch (segMax, bedMax) {
            case let (a?, b?): return max(a, b)
            case let (a?, nil): return a
            case let (nil, b?): return b
            case (nil, nil): return .distantPast
            }
        }

        var asleepSeconds: Double {
            segments.reduce(0.0) { $0 + ($1.stage.isAsleep ? $1.end.timeIntervalSince($1.start) : 0.0) }
        }

        var lastAsleepEnd: Date? {
            segments.filter { $0.stage.isAsleep }.map(\.end).max()
        }
    }

    /// Aggregates raw multi-source sleep samples into deduplicated `SleepSummary` records keyed by
    /// wake-up calendar day (`YYYY-MM-DD`). Uses `< 45 min`-gap episode clustering instead of a fixed
    /// `+6h` start shift so shift work and daytime naps (`>= 15 min`) never corrupt primary night sleep.
    public static func aggregateByWakeDay(
        _ intervals: [RawSleepInterval],
        preferredSource: String? = nil,
        timeZone: TimeZone = .current
    ) -> [String: SleepSummary] {
        let valid = intervals.filter { $0.end > $0.start }
        guard !valid.isEmpty else { return [:] }

        let flattened = flattenStageIntervals(valid.filter { $0.stage != .inBed }, preferredSource: preferredSource)
        let inBedIntervals = valid.filter { $0.stage == .inBed }

        // Build contiguous raw episodes separated by gaps >= 45 minutes.
        struct ClusterUnit {
            let start: Date
            let end: Date
            let segment: FlattenedSegment?
            let inBedSource: String?
        }

        var units: [ClusterUnit] = flattened.map {
            ClusterUnit(start: $0.start, end: $0.end, segment: $0, inBedSource: nil)
        }
        units.append(contentsOf: inBedIntervals.map {
            let src = !$0.sourceBundleID.isEmpty ? $0.sourceBundleID : $0.sourceName
            return ClusterUnit(start: $0.start, end: $0.end, segment: nil, inBedSource: src)
        })
        units.sort { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.end < rhs.end
        }

        var episodes: [SleepEpisode] = []
        var curSegments: [FlattenedSegment] = []
        var curInBed: [(Date, Date)] = []
        var curSources: Set<String> = []
        var curEnd: Date?

        func flushEpisode() {
            guard !curSegments.isEmpty || !curInBed.isEmpty else { return }
            var ep = SleepEpisode(segments: curSegments, inBedRanges: curInBed, sources: curSources)
            // Include every raw source that overlapped this episode (even lower-specificity sources overridden during flattening).
            let epStart = ep.start
            let epEnd = ep.end
            var allSources = curSources
            for raw in valid where raw.start < epEnd && raw.end > epStart {
                let src = !raw.sourceBundleID.isEmpty ? raw.sourceBundleID : raw.sourceName
                if !src.isEmpty { allSources.insert(src) }
            }
            ep = SleepEpisode(segments: curSegments, inBedRanges: curInBed, sources: allSources)
            episodes.append(ep)
            curSegments = []
            curInBed = []
            curSources = []
            curEnd = nil
        }

        for unit in units {
            if let existingEnd = curEnd, unit.start.timeIntervalSince(existingEnd) >= maxEpisodeGapSeconds {
                flushEpisode()
            }
            if let seg = unit.segment {
                curSegments.append(seg)
                if !seg.sourceKey.isEmpty { curSources.insert(seg.sourceKey) }
            } else {
                curInBed.append((unit.start, unit.end))
                if let src = unit.inBedSource, !src.isEmpty { curSources.insert(src) }
            }
            curEnd = curEnd.map { max($0, unit.end) } ?? unit.end
        }
        flushEpisode()

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        var byWakeDay: [String: [SleepEpisode]] = [:]
        for ep in episodes {
            let anchorEnd = ep.lastAsleepEnd ?? ep.end
            let dayKey = BulkheadHealthCodec.dayString(from: anchorEnd, timeZone: timeZone)
            byWakeDay[dayKey, default: []].append(ep)
        }

        var results: [String: SleepSummary] = [:]
        for (dayKey, dayEpisodes) in byWakeDay {
            let primaryCandidates = dayEpisodes.filter { ep in
                let wake = ep.lastAsleepEnd ?? ep.end
                let hour = calendar.component(.hour, from: wake)
                return hour >= 2 && hour < 16 && ep.asleepSeconds > 0
            }

            let primary: SleepEpisode?
            if let bestNight = primaryCandidates.max(by: { $0.asleepSeconds < $1.asleepSeconds }) {
                primary = bestNight
            } else if let shiftPrimary = dayEpisodes
                .filter({ $0.asleepSeconds >= minShiftPrimaryDurationSeconds })
                .max(by: { $0.asleepSeconds < $1.asleepSeconds }) {
                primary = shiftPrimary
            } else {
                primary = dayEpisodes.max(by: { $0.asleepSeconds < $1.asleepSeconds })
            }

            guard let chosenPrimary = primary else { continue }
            let naps = dayEpisodes.filter { ep in
                // Exclude the chosen primary episode by start/end identity
                !(ep.start == chosenPrimary.start && ep.end == chosenPrimary.end) &&
                    ep.asleepSeconds >= minNapDurationSeconds
            }

            let napSeconds = naps.reduce(0.0) { $0 + $1.asleepSeconds }
            let napHours: Double? = napSeconds > 0 ? round2(napSeconds / 3600.0) : nil
            let napCount: Int? = naps.isEmpty ? nil : naps.count

            // Collect ALL deduplicated asleep intervals for Phillips SRI (primary night + naps).
            var allAsleepIntervals: [SleepEpochInterval] = []
            for ep in [chosenPrimary] + naps {
                for seg in ep.segments where seg.stage.isAsleep {
                    allAsleepIntervals.append(SleepEpochInterval(start: seg.start, end: seg.end))
                }
            }
            allAsleepIntervals = coalesceEpochIntervals(allAsleepIntervals)

            results[dayKey] = buildSummary(
                from: chosenPrimary,
                napHours: napHours,
                napCount: napCount,
                asleepEpochIntervals: allAsleepIntervals.isEmpty ? nil : allAsleepIntervals
            )
        }
        return results
    }

    public static func summarizeNight(
        _ intervals: [RawSleepInterval],
        preferredSource: String? = nil
    ) -> SleepSummary {
        let valid = intervals.filter { $0.end > $0.start }
        let distinctSources = Set(valid.map { !$0.sourceBundleID.isEmpty ? $0.sourceBundleID : $0.sourceName }.filter { !$0.isEmpty })
        let inBedRanges = valid.filter { $0.stage == .inBed }.map { ($0.start, $0.end) }
        let flattened = flattenStageIntervals(valid.filter { $0.stage != .inBed }, preferredSource: preferredSource)
        let episode = SleepEpisode(segments: flattened, inBedRanges: inBedRanges, sources: distinctSources)
        let epochs = coalesceEpochIntervals(
            flattened.filter { $0.stage.isAsleep }.map { SleepEpochInterval(start: $0.start, end: $0.end) }
        )
        return buildSummary(
            from: episode,
            napHours: nil,
            napCount: nil,
            asleepEpochIntervals: epochs.isEmpty ? nil : epochs
        )
    }

    private static func flattenStageIntervals(
        _ stageIntervals: [RawSleepInterval],
        preferredSource: String?
    ) -> [FlattenedSegment] {
        guard !stageIntervals.isEmpty else { return [] }
        var boundaries: Set<Date> = []
        boundaries.reserveCapacity(stageIntervals.count * 2)
        for item in stageIntervals {
            boundaries.insert(item.start)
            boundaries.insert(item.end)
        }
        let sortedPoints = boundaries.sorted()
        guard sortedPoints.count >= 2 else { return [] }

        var output: [FlattenedSegment] = []
        output.reserveCapacity(sortedPoints.count)

        for idx in 0..<(sortedPoints.count - 1) {
            let segStart = sortedPoints[idx]
            let segEnd = sortedPoints[idx + 1]
            guard segEnd > segStart else { continue }

            var winner: RawSleepInterval?
            for candidate in stageIntervals where candidate.start <= segStart && candidate.end >= segEnd {
                if let current = winner {
                    if beats(candidate, current, preferredSource: preferredSource) {
                        winner = candidate
                    }
                } else {
                    winner = candidate
                }
            }
            guard let chosen = winner else { continue }
            let src = !chosen.sourceBundleID.isEmpty ? chosen.sourceBundleID : chosen.sourceName
            if let last = output.last, last.stage == chosen.stage && last.end == segStart {
                output[output.count - 1] = FlattenedSegment(
                    start: last.start,
                    end: segEnd,
                    stage: last.stage,
                    sourceKey: last.sourceKey.isEmpty ? src : last.sourceKey
                )
            } else {
                output.append(FlattenedSegment(start: segStart, end: segEnd, stage: chosen.stage, sourceKey: src))
            }
        }
        return output
    }

    private static func buildSummary(
        from episode: SleepEpisode,
        napHours: Double?,
        napCount: Int?,
        asleepEpochIntervals: [SleepEpochInterval]?
    ) -> SleepSummary {
        let inBedHours = unionDurationSeconds(episode.inBedRanges) / 3600.0
        var deepSec: Double = 0
        var remSec: Double = 0
        var coreSec: Double = 0
        var awakeSec: Double = 0
        var unspecifiedSec: Double = 0
        var firstAsleep: Date?
        var lastAsleep: Date?

        for seg in episode.segments {
            let dt = seg.end.timeIntervalSince(seg.start)
            guard dt > 0 else { continue }
            switch seg.stage {
            case .asleepDeep: deepSec += dt
            case .asleepREM: remSec += dt
            case .asleepCore: coreSec += dt
            case .asleepUnspecified: unspecifiedSec += dt
            case .awake: awakeSec += dt
            case .inBed: break
            }
            if seg.stage.isAsleep {
                if firstAsleep == nil || seg.start < firstAsleep! { firstAsleep = seg.start }
                if lastAsleep == nil || seg.end > lastAsleep! { lastAsleep = seg.end }
            }
        }

        let deepH = round2(deepSec / 3600.0)
        let remH = round2(remSec / 3600.0)
        let coreH = round2(coreSec / 3600.0)
        let awakeH = round2(awakeSec / 3600.0)
        let asleepTotalSec = deepSec + remSec + coreSec + unspecifiedSec
        let asleepTotalH = round2(asleepTotalSec / 3600.0)
        let resolvedInBedH = round2(max(inBedHours, (asleepTotalSec + awakeSec) / 3600.0))

        let denominatorSec = max(asleepTotalSec + awakeSec, inBedHours * 3600.0)
        let efficiency: Double? = denominatorSec > 0
            ? round1(min(100.0, max(0.0, (asleepTotalSec / denominatorSec) * 100.0)))
            : nil

        let bedtime = firstAsleep ?? episode.inBedRanges.map(\.0).min()
        let wakeTime = lastAsleep ?? episode.inBedRanges.map(\.1).max()

        return SleepSummary(
            totalHours: asleepTotalH,
            deepHours: deepH,
            remHours: remH,
            coreHours: coreH,
            awakeHours: awakeH,
            inBedHours: resolvedInBedH,
            bedtime: bedtime,
            wakeTime: wakeTime,
            efficiencyPercent: efficiency,
            sourceCount: episode.sources.isEmpty ? nil : episode.sources.count,
            napHours: napHours,
            napCount: napCount,
            asleepEpochIntervals: asleepEpochIntervals
        )
    }

    private static func coalesceEpochIntervals(_ intervals: [SleepEpochInterval]) -> [SleepEpochInterval] {
        let sorted = intervals.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        guard var current = sorted.first else { return [] }
        var merged: [SleepEpochInterval] = []
        for next in sorted.dropFirst() {
            if next.start <= current.end {
                current = SleepEpochInterval(start: current.start, end: max(current.end, next.end))
            } else {
                merged.append(current)
                current = next
            }
        }
        merged.append(current)
        return merged
    }

    private static func beats(_ lhs: RawSleepInterval, _ rhs: RawSleepInterval, preferredSource: String?) -> Bool {
        if lhs.stage.specificityRank != rhs.stage.specificityRank {
            return lhs.stage.specificityRank > rhs.stage.specificityRank
        }
        let lhsPriority = sourcePriority(lhs, preferredSource: preferredSource)
        let rhsPriority = sourcePriority(rhs, preferredSource: preferredSource)
        if lhsPriority != rhsPriority {
            return lhsPriority > rhsPriority
        }
        if lhs.sourceBundleID != rhs.sourceBundleID {
            return lhs.sourceBundleID < rhs.sourceBundleID
        }
        return lhs.stage.rawValue < rhs.stage.rawValue
    }

    private static func sourcePriority(_ interval: RawSleepInterval, preferredSource: String?) -> Int {
        if let preferredSource, !preferredSource.isEmpty {
            let needle = preferredSource.lowercased()
            if interval.sourceBundleID.lowercased().contains(needle) || interval.sourceName.lowercased().contains(needle) {
                return 100
            }
        }
        if interval.sourceBundleID.hasPrefix("com.apple.health") {
            return 50
        }
        return 10
    }

    private static func unionDurationSeconds(_ ranges: [(Date, Date)]) -> Double {
        let sorted = ranges.filter { $0.1 > $0.0 }.sorted { $0.0 < $1.0 }
        guard var currentStart = sorted.first?.0, var currentEnd = sorted.first?.1 else { return 0 }
        var total: Double = 0
        for (start, end) in sorted.dropFirst() {
            if start <= currentEnd {
                if end > currentEnd { currentEnd = end }
            } else {
                total += currentEnd.timeIntervalSince(currentStart)
                currentStart = start
                currentEnd = end
            }
        }
        total += currentEnd.timeIntervalSince(currentStart)
        return total
    }

    private static func round2(_ v: Double) -> Double { (v * 100.0).rounded() / 100.0 }
    private static func round1(_ v: Double) -> Double { (v * 10.0).rounded() / 10.0 }
}

// MARK: - Phillips et al. (2017) Sleep Regularity Index (SRI)

public enum SleepRegularityCalculator: Sendable {
    /// Computes the Phillips et al. (2017) Sleep Regularity Index (`0...100`) across 1,440 daily
    /// 1-minute binary sleep/wake epochs over a rolling `windowDays` (default 14) span.
    /// Requires at least 4 consecutive calendar-day pairs to avoid noisy estimates.
    public static func computePhillipsSRI(
        summaries: [DailyHealthSummary],
        windowDays: Int = 14,
        timeZone: TimeZone = .current
    ) -> Double? {
        let ascending = summaries
            .filter { $0.sleep != nil }
            .sorted { $0.day < $1.day }
            .suffix(max(5, windowDays))
        guard ascending.count >= 5 else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        // Collect all asleep epoch intervals across the window (falling back to [bedtime, wakeTime]).
        var intervals: [SleepEpochInterval] = []
        var summaryDays: [String] = []
        for summary in ascending {
            guard let sleep = summary.sleep else { continue }
            summaryDays.append(summary.day)
            if let epochs = sleep.asleepEpochIntervals, !epochs.isEmpty {
                intervals.append(contentsOf: epochs)
            } else if let bed = sleep.bedtime, let wake = sleep.wakeTime, wake > bed {
                intervals.append(SleepEpochInterval(start: bed, end: wake))
            }
        }
        guard !intervals.isEmpty else { return nil }

        // Project every asleep interval onto exact local 1-minute calendar slots (0..<1440).
        var dayGrids: [String: [Bool]] = [:]
        for day in summaryDays {
            dayGrids[day] = Array(repeating: false, count: 1440)
        }

        for interval in intervals where interval.end > interval.start {
            var cursor = calendar.startOfDay(for: interval.start)
            while cursor < interval.end {
                guard let nextDay = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                let dayKey = BulkheadHealthCodec.dayString(from: cursor, timeZone: timeZone)
                if var grid = dayGrids[dayKey] {
                    let overlapStart = max(interval.start, cursor)
                    let overlapEnd = min(interval.end, nextDay)
                    if overlapEnd > overlapStart {
                        let startMin = max(0, min(1439, Int(overlapStart.timeIntervalSince(cursor) / 60.0)))
                        let endMin = max(startMin + 1, min(1440, Int(ceil(overlapEnd.timeIntervalSince(cursor) / 60.0))))
                        for m in startMin..<endMin {
                            grid[m] = true
                        }
                        dayGrids[dayKey] = grid
                    }
                }
                cursor = nextDay
            }
        }

        // Compare consecutive calendar days (D_k, D_{k+1}) that are exactly 1 calendar day apart.
        // Drop the very last day if its evening bedtime hasn't happened yet only when comparing against D+1;
        // comparing interior complete days (days[0 ..< n-1]) ensures both morning and evening sleep windows are symmetric.
        let orderedDays = Array(Set(summaryDays)).sorted()
        guard orderedDays.count >= 5 else { return nil }
        let interiorDays = Array(orderedDays.dropLast())

        var totalMatches = 0
        var pairCount = 0
        for idx in 0..<(interiorDays.count - 1) {
            let d1 = interiorDays[idx]
            let d2 = interiorDays[idx + 1]
            guard let date1 = BulkheadHealthCodec.date(fromDayString: d1, timeZone: timeZone),
                  let date2 = BulkheadHealthCodec.date(fromDayString: d2, timeZone: timeZone),
                  calendar.dateComponents([.day], from: date1, to: date2).day == 1,
                  let g1 = dayGrids[d1],
                  let g2 = dayGrids[d2] else {
                continue
            }
            var matches = 0
            for m in 0..<1440 where g1[m] == g2[m] {
                matches += 1
            }
            totalMatches += matches
            pairCount += 1
        }

        guard pairCount >= 4 else { return nil }
        let agreementFraction = Double(totalMatches) / Double(pairCount * 1440)
        let sri = -100.0 + 200.0 * agreementFraction
        return (min(100.0, max(0.0, sri)) * 10.0).rounded() / 10.0
    }
}

// MARK: - Nocturnal HRV (RMSSD from Heartbeat Series + Sleep-Window SDNN Isolation)

public struct HeartbeatMark: Equatable, Sendable {
    public let timeIntervalSinceStart: TimeInterval
    public let precededByGap: Bool

    public init(timeIntervalSinceStart: TimeInterval, precededByGap: Bool = false) {
        self.timeIntervalSinceStart = timeIntervalSinceStart
        self.precededByGap = precededByGap
    }
}

public struct TimedHRVReading: Equatable, Sendable {
    public let date: Date
    public let valueMs: Double

    public init(date: Date, valueMs: Double) {
        self.date = date
        self.valueMs = valueMs
    }
}

public struct NocturnalHRVSelection: Equatable, Sendable {
    public let rmssdMs: Double?
    public let sdnnMs: Double?
    public let context: String?

    public init(rmssdMs: Double? = nil, sdnnMs: Double? = nil, context: String? = nil) {
        self.rmssdMs = rmssdMs
        self.sdnnMs = sdnnMs
        self.context = context
    }
}

public enum NocturnalHRVCalculator: Sendable {
    /// Minimum physiologically plausible RR interval (300 ms = 200 bpm).
    public static let minValidRRSeconds: TimeInterval = 0.30
    /// Maximum physiologically plausible RR interval (2000 ms = 30 bpm).
    public static let maxValidRRSeconds: TimeInterval = 2.00
    /// Reject adjacent RR jumps > 20% as ectopic/motion artifacts (standard Malik/Task Force filter).
    public static let maxAdjacentRRDeltaFraction: Double = 0.20

    /// Computes true RMSSD (in milliseconds) from a beat-to-beat heartbeat series.
    public static func computeRMSSD(beats: [HeartbeatMark]) -> Double? {
        guard beats.count >= 7 else { return nil }

        // Extract continuous RR intervals (breaking chains whenever a gap is flagged).
        var segments: [[Double]] = []
        var current: [Double] = []
        for idx in 1..<beats.count {
            let prev = beats[idx - 1]
            let curr = beats[idx]
            if curr.precededByGap {
                if !current.isEmpty {
                    segments.append(current)
                    current = []
                }
                continue
            }
            let rr = curr.timeIntervalSinceStart - prev.timeIntervalSinceStart
            if rr >= minValidRRSeconds && rr <= maxValidRRSeconds {
                current.append(rr)
            } else {
                if !current.isEmpty {
                    segments.append(current)
                    current = []
                }
            }
        }
        if !current.isEmpty {
            segments.append(current)
        }

        var squaredDiffsMs: [Double] = []
        for seg in segments where seg.count >= 2 {
            for idx in 1..<seg.count {
                let prev = seg[idx - 1]
                let curr = seg[idx]
                let relDelta = abs(curr - prev) / prev
                guard relDelta <= maxAdjacentRRDeltaFraction else { continue }
                let diffMs = (curr - prev) * 1000.0
                squaredDiffsMs.append(diffMs * diffMs)
            }
        }

        guard squaredDiffsMs.count >= 5 else { return nil }
        let meanSq = squaredDiffsMs.reduce(0, +) / Double(squaredDiffsMs.count)
        let rmssd = sqrt(meanSq)
        guard rmssd.isFinite, rmssd > 0 else { return nil }
        return (rmssd * 10.0).rounded() / 10.0
    }

    /// Isolates sleep-window HRV using a strict non-mixing hierarchy:
    /// 1) iOS 27 native `RMSSD` in sleep window (`native_sleep_rmssd`),
    /// 2) `HKHeartbeatSeries` RMSSD in sleep window (`sleep_rmssd`),
    /// 3) Asleep `SDNN` (`sleep_sdnn`), overnight 00:00–08:00 `SDNN`, then daytime `SDNN`.
    public static func selectNocturnalHRV(
        dayStart: Date,
        sleepWindow: (bedtime: Date, wakeTime: Date)?,
        nativeRMSSDSamples: [TimedHRVReading] = [],
        sleepSeriesRMSSDs: [Double],
        sdnnSamples: [TimedHRVReading],
        timeZone: TimeZone = .current
    ) -> NocturnalHRVSelection {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let overnightEnd = calendar.date(byAdding: .hour, value: 8, to: dayStart) ?? dayStart.addingTimeInterval(8 * 3600)

        let nativeSleepRMSSDs: [Double] = {
            if let window = sleepWindow {
                return nativeRMSSDSamples
                    .filter { $0.date >= window.bedtime && $0.date <= window.wakeTime && $0.valueMs.isFinite && $0.valueMs > 0 }
                    .map(\.valueMs)
            }
            return nativeRMSSDSamples
                .filter { $0.date >= dayStart && $0.date <= overnightEnd && $0.valueMs.isFinite && $0.valueMs > 0 }
                .map(\.valueMs)
        }()
        let nativeRMSSDMedian = median(nativeSleepRMSSDs)
        let validSeriesRMSSDs = sleepSeriesRMSSDs.filter { $0.isFinite && $0 > 0 }
        let seriesRMSSDMedian = median(validSeriesRMSSDs)
        let chosenRMSSD = nativeRMSSDMedian ?? seriesRMSSDMedian

        let sleepSDNNs: [Double]
        if let window = sleepWindow {
            sleepSDNNs = sdnnSamples
                .filter { $0.date >= window.bedtime && $0.date <= window.wakeTime && $0.valueMs.isFinite && $0.valueMs > 0 }
                .map(\.valueMs)
        } else {
            sleepSDNNs = []
        }

        let overnightSDNNs = sdnnSamples
            .filter { $0.date >= dayStart && $0.date <= overnightEnd && $0.valueMs.isFinite && $0.valueMs > 0 }
            .map(\.valueMs)

        let allSDNNs = sdnnSamples.filter { $0.valueMs.isFinite && $0.valueMs > 0 }.map(\.valueMs)

        let chosenSDNN: Double?
        let sdnnContext: String?
        if let med = median(sleepSDNNs) {
            chosenSDNN = med
            sdnnContext = "sleep_sdnn"
        } else if let med = median(overnightSDNNs) {
            chosenSDNN = med
            sdnnContext = "overnight_sdnn"
        } else if let med = median(allSDNNs) {
            chosenSDNN = med
            sdnnContext = "day_sdnn"
        } else {
            chosenSDNN = nil
            sdnnContext = nil
        }

        let context: String?
        if nativeRMSSDMedian != nil {
            context = "native_sleep_rmssd"
        } else if seriesRMSSDMedian != nil {
            context = "sleep_rmssd"
        } else {
            context = sdnnContext
        }

        return NocturnalHRVSelection(
            rmssdMs: chosenRMSSD.map { ($0 * 10.0).rounded() / 10.0 },
            sdnnMs: chosenSDNN.map { ($0 * 10.0).rounded() / 10.0 },
            context: context
        )
    }

    public static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return (sorted[mid - 1] + sorted[mid]) / 2.0
    }
}
