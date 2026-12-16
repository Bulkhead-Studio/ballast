// BallastVitalsTrendEngine — Classifies each nightly signal with its own scale and sampling history.
// INVARIANT: Recovery calibration only sees preceding nights. A later reading can confirm a shift
// for future scores, but cannot revise what an earlier score knew.
// WHY: Health Monitor, observed values and weekday descriptions must retain unusual nights.

import Foundation
import BulkheadSignals

public struct VitalsBaseline: Codable, Equatable, Sendable, Identifiable {
    public var id: String { metric }
    public let metric: String
    public let sampleCount: Int
    public let withheldCount: Int
    public let median: Double?
}

extension BallastCommandRouter {
    /// A reference for the selected day, never including that day or any later reading.
    /// Use the same disjoint HRV sources and optional outlier exclusions as recovery.
    public func vitalsBaselines(before day: String) throws -> [VitalsBaseline] {
        guard BulkheadHealthCodec.isValidDayString(day) else { throw BallastCommandError.invalidDay(day) }
        let history = try store.loadDailySummaries(days: 82, throughDay: day).filter { $0.day < day }
        let prior = history.prefix(60)
        func baseline(_ name: String, _ values: [Double]) -> VitalsBaseline? {
            guard let reference = RobustBaseline.compute(metric: name, values: values, minSigmaFloor: 0) else { return nil }
            return VitalsBaseline(metric: name, sampleCount: reference.sampleCount, withheldCount: 0, median: reference.median)
        }
        var details: [VitalsBaseline]
        if try getConfig().vitalsOutlierDiscovery {
            details = BallastVitalsTrendEngine(ending: day, includingEndDay: false, ascending: history.reversed())?
                .calibration().details ?? []
        } else {
            details = NightlyVital.allCases.compactMap { metric in
                baseline(metric.rawValue, prior.compactMap { metric.value($0.recovery) })
            }
        }
        if let sleep = baseline("sleep_hours", prior.compactMap({ $0.sleep?.totalHours })) {
            details.append(sleep)
        }
        return details
    }
}

public struct VitalsTrendReport: Codable, Equatable, Sendable {
    public let throughDay: String
    public let series: [VitalsTrendSeries]
}

public struct VitalsTrendSeries: Codable, Equatable, Sendable, Identifiable {
    public var id: String { metric }
    public let metric: String
    public let title: String
    public let unit: String
    public let markers: [VitalsTrendMarker]
    public let summaries: [VitalsTrendSummary]
    public let rhythm: VitalsWeeklyRhythm?
}

public struct VitalsTrendMarker: Codable, Equatable, Sendable, Identifiable {
    public var id: String { day }
    public let day: String
    public let value: Double
    public let kind: String
    public let confirmation: String
}

public struct VitalsTrendSummary: Codable, Equatable, Sendable, Identifiable {
    public var id: Int { days }
    public let days: Int
    public let rawMean: Double
    public let typicalMean: Double?
    public let sampleCount: Int
    public let typicalCount: Int
}

public struct VitalsWeeklyRhythm: Codable, Equatable, Sendable {
    public let peakDay: String
    public let troughDay: String
    public let peakOffset: Double
    public let troughOffset: Double
    public let weeksAnalyzed: Int
}

enum NightlyVital: String, CaseIterable {
    case nativeRMSSD = "hrv_native_rmssd"
    case heartbeatRMSSD = "hrv_rmssd"
    case sdnn = "hrv_sdnn"
    case restingHeartRate = "resting_heart_rate"
    case respiratoryRate = "respiratory_rate"
    case temperature = "wrist_temperature"
    case oxygen = "spo2"

    static func hrvSource(_ recovery: RecoverySummary?) -> Self? {
        guard let recovery else { return nil }
        if recovery.hrvRMSSDMs != nil {
            return recovery.hrvSampleContext == "native_sleep_rmssd" ? .nativeRMSSD : .heartbeatRMSSD
        }
        return recovery.hrvSDNNMs == nil ? nil : .sdnn
    }

    func value(_ rec: RecoverySummary?) -> Double? {
        guard let rec else { return nil }
        switch self {
        case .nativeRMSSD, .heartbeatRMSSD: return Self.hrvSource(rec) == self ? rec.hrvRMSSDMs : nil
        case .sdnn: return rec.hrvSDNNMs
        case .restingHeartRate: return rec.restingHeartRateBPM
        case .respiratoryRate: return rec.respiratoryRateBPM
        case .temperature: return rec.wristTemperatureCelsius
        case .oxygen: return rec.oxygenSaturationPercent
        }
    }

    // Express the filter in each metric's existing baseline sigma units. These are
    // descriptive thresholds, independent of the Health Monitor alert rules.
    var scale: (title: String, unit: String, floor: Double) {
        switch self {
        case .nativeRMSSD: ("HRV (native RMSSD)", "ms", 6)
        case .heartbeatRMSSD: ("HRV (heartbeat RMSSD)", "ms", 6)
        case .sdnn: ("HRV (SDNN)", "ms", 8)
        case .restingHeartRate: ("Resting heart rate", "bpm", 2)
        case .respiratoryRate: ("Respiratory rate", "br/min", 0.8)
        case .temperature: ("Wrist temperature", "°C", 0.25)
        case .oxygen: ("Blood oxygen", "%", 0.8)
        }
    }

    var tuning: RobustSeriesConfig {
        let sigma = scale.floor
        return RobustSeriesConfig(floor: sigma, cap: 3 * sigma, huber: 1.75 * sigma,
                                  flag: 2.35 * sigma, rhythm: sigma, velocity: 0.5 * sigma)
    }
}

struct BallastVitalsTrendEngine {
    struct Calibration {
        var references: [NightlyVital: RobustBaseline] = [:]
        var details: [VitalsBaseline] = []
    }

    private struct Night {
        let day: String
        let offset: Int
        let reading: RecoverySummary
    }

    private struct Observation {
        let night: Night
        let step: HoltStep
        let info: PointOutlierInfo
        var value: Double { step.observation.rawValue }
        var retained: Bool { info.confirmation != .pending && info.confirmation != .confirmedTransient }
    }

    private let nights: [Night]
    private let originWeekday: Int
    private let calendar: Calendar
    private let endDay: String

    // Daily keys already identify local civil days. GMT arithmetic gives consecutive
    // ordinals even when two local midnights are 23 or 25 hours apart.
    init?(ending day: String, includingEndDay: Bool, ascending: [DailyHealthSummary]) {
        guard let end = BulkheadHealthCodec.date(fromDayString: day, timeZone: .gmt) else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = .gmt
        let lastNight = includingEndDay ? end : end.addingTimeInterval(-86400)
        calendar = gregorian
        endDay = BulkheadHealthCodec.dayString(from: lastNight, timeZone: .gmt)
        originWeekday = gregorian.component(.weekday, from: lastNight)

        // Warm up the filter's 21-residual history before the 60-day reference.
        // The shared classifier can look forward to confirm a change. Cut the input
        // here, before seeding, forecasting or classifying even one point.
        let eligible = ascending.prefix { includingEndDay ? $0.day <= day : $0.day < day }
        nights = eligible.suffix(81).compactMap { summary in
            guard let rec = summary.recovery,
                  let date = BulkheadHealthCodec.date(fromDayString: summary.day, timeZone: .gmt) else { return nil }
            let offset = Int(date.timeIntervalSince(lastNight) / 86400)
            guard (-80...0).contains(offset) else { return nil }
            return Night(day: summary.day, offset: offset, reading: rec)
        }
    }

    private func observations(_ metric: NightlyVital) -> [Observation] {
        var measured: [Night] = []
        let points = nights.compactMap { night -> SeriesObservation? in
            guard let value = metric.value(night.reading), value.isFinite else { return nil }
            measured.append(night)
            return SeriesObservation(ordinal: night.offset, rawValue: value)
        }
        let steps = DampedHuberHoltFilter.filter(points, config: metric.tuning)
        let labels = OutlierClassifier.classify(steps, originWeekday: originWeekday, rhythm: nil, config: metric.tuning)
        return steps.indices.compactMap { index in
            guard measured[index].offset > -60 else { return nil }
            return Observation(night: measured[index], step: steps[index], info: labels[index])
        }
    }

    func calibration() -> Calibration {
        var result = Calibration()
        for metric in NightlyVital.allCases {
            let history = observations(metric)
            guard !history.isEmpty else { continue }
            let values = history.filter(\.retained).map(\.value)
            let reference = RobustBaseline.compute(metric: metric.rawValue, values: values, minSigmaFloor: metric.scale.floor)
            result.references[metric] = reference
            result.details.append(VitalsBaseline(metric: metric.rawValue, sampleCount: values.count,
                                                 withheldCount: history.count - values.count, median: reference?.median))
        }
        return result
    }

    func report(days: Int) -> VitalsTrendReport {
        let series = NightlyVital.allCases.compactMap { metric -> VitalsTrendSeries? in
            let history = observations(metric)
            guard !history.isEmpty else { return nil }
            let markers = history.compactMap { point -> VitalsTrendMarker? in
                guard point.night.offset > -days, point.info.kind != .normal else { return nil }
                return VitalsTrendMarker(day: point.night.day, value: point.value, kind: point.info.kind.rawValue,
                                         confirmation: point.info.confirmation.rawValue)
            }
            let summaries = [30, 60].compactMap { span -> VitalsTrendSummary? in
                let raw = history.filter { $0.night.offset > -span }
                guard !raw.isEmpty else { return nil }
                let typical = raw.filter(\.retained).map(\.value)
                return VitalsTrendSummary(days: span, rawMean: raw.map(\.value).reduce(0, +) / Double(raw.count),
                                          typicalMean: typical.isEmpty ? nil : typical.reduce(0, +) / Double(typical.count),
                                          sampleCount: raw.count, typicalCount: typical.count)
            }
            let rhythm = PersonalWeeklyRhythmEngine.analyze(
                history.map(\.step), originWeekday: originWeekday, config: metric.tuning, calendar: calendar
            ).map {
                VitalsWeeklyRhythm(peakDay: $0.peakDay.shortLabel, troughDay: $0.troughDay.shortLabel,
                                   peakOffset: $0.peakDay.medianOffset, troughOffset: $0.troughDay.medianOffset,
                                   weeksAnalyzed: $0.weeksAnalyzed)
            }
            return VitalsTrendSeries(metric: metric.rawValue, title: metric.scale.title, unit: metric.scale.unit,
                                     markers: markers, summaries: summaries, rhythm: rhythm)
        }
        return VitalsTrendReport(throughDay: endDay, series: series)
    }
}
