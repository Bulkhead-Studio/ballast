// BodyTrendSnapshot — Replaceable daily body trends for Ballast and Ballast MCP.
// INVARIANT: Raw Health samples, identities and Journal associations never enter this file.
// WHY: One daily aggregate per metric is enough to replay Tare's filter for another mode or date.

import Foundation
import BulkheadSignals

public struct BodyTrendPoint: Codable, Equatable, Identifiable, Sendable {
    public var id: String { day }
    public let day: String
    public let rawValue: Double
    public let trendValue: Double
    public let sampleCount: Int
    public let residual: Double?
    public let classification: String?
    public let kind: String?
}

public struct BodyTrendMetric: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let unit: String
    /// Coverage counts include the full history used for the returned points.
    public let dayCount: Int
    public let sampleCount: Int
    public let rawMean30: Double?
    public let typicalMean30: Double?
    public private(set) var points: [BodyTrendPoint]
    public var latest: BodyTrendPoint? { points.last }

    fileprivate init(_ analysis: MetricTrendAnalysis, calendar: Calendar, counts: [String: Int]?) {
        id = analysis.metric.rawValue
        switch analysis.metric {
        case .weight, .leanMass: unit = "kg"
        case .waist: unit = "cm"
        case .bodyFat: unit = "%"
        case .bmi: unit = "kg/m²"
        }
        let series = analysis.dailyPoints.map { point in
            let day = BulkheadHealthCodec.dayString(from: point.date, timeZone: calendar.timeZone)
            return BodyTrendPoint(day: day, rawValue: point.rawValue, trendValue: point.rollingAverage,
                                  sampleCount: counts?[day] ?? point.sampleCount, residual: point.outlier?.residual,
                                  classification: point.outlier?.confirmation.rawValue, kind: point.outlier?.kind.rawValue)
        }
        points = series
        dayCount = series.count
        sampleCount = series.reduce(0) { $0 + $1.sampleCount }

        // Last 30 calendar days ending on this metric's latest measurement.
        let lower = (analysis.dayOrdinals.last ?? 0) - 29
        let recent = zip(analysis.dayOrdinals, series).compactMap { $0 >= lower ? $1 : nil }
        let typical = recent.filter { $0.classification != OutlierConfirmation.confirmedTransient.rawValue }
        rawMean30 = recent.isEmpty ? nil : recent.reduce(0) { $0 + $1.rawValue } / Double(recent.count)
        typicalMean30 = !analysis.isRobustMode || typical.isEmpty
            ? nil : typical.reduce(0) { $0 + $1.rawValue } / Double(typical.count)
    }

    fileprivate mutating func trim(from day: String?) {
        if let day {
            points.removeAll { $0.day < day }
        } else {
            points = Array(points.suffix(1))
        }
    }
}

public struct BodyTrendSnapshot: Codable, Equatable, Sendable {
    static let currentSchema = 1
    static let currentAlgorithm = "BulkheadSignals.body.v1"
    public let schemaVersion: Int
    public let algorithmVersion: String
    public let generatedAt: Date
    public let calendar: Calendar
    public let timeZoneIdentifier: String
    public let firstDay: String?
    public let lastDay: String?
    public let isRobustMode: Bool
    public private(set) var metrics: [BodyTrendMetric]

    public var weight: BodyTrendMetric? { metrics.first { $0.id == BodyMetric.weight.rawValue } }
    public var trendWeightKg: Double? {
        guard let weight, weight.dayCount >= 2 else { return nil }
        return weight.latest?.trendValue
    }

    public static func analyze(
        weights: [NormalizedBodySample], fats: [NormalizedBodySample] = [], bmis: [NormalizedBodySample] = [],
        leans: [NormalizedBodySample] = [], waists: [NormalizedBodySample] = [],
        calendar: Calendar = .current, generatedAt: Date = Date(), enabled: Bool = false
    ) -> Self {
        let joined = BodyArchiveJoin.join(weights: weights, fats: fats, bmis: bmis, leans: leans,
                                          waists: waists, calendar: calendar)
        return Self(measurements: joined.records.map(\.measurement), calendar: calendar,
                    generatedAt: generatedAt, enabled: enabled)
    }

    private init(measurements: [BodyMeasurement], calendar: Calendar, generatedAt: Date,
                 enabled: Bool, counts: [String: [String: Int]] = [:]) {
        let analyses = BodyMeasurementTrendEngine.analyzeAll(
            measurements, calendar: calendar, outlierSettings: TrendOutlierSettings(isEnabled: enabled)
        )
        let metrics = BodyMetric.allCases.compactMap { metric in
            analyses[metric].map { BodyTrendMetric($0, calendar: calendar, counts: counts[metric.rawValue]) }
        }
        schemaVersion = Self.currentSchema
        algorithmVersion = Self.currentAlgorithm
        self.generatedAt = generatedAt
        self.calendar = calendar
        timeZoneIdentifier = calendar.timeZone.identifier
        let weights = metrics.first { $0.id == BodyMetric.weight.rawValue }
        firstDay = weights?.points.first?.day
        lastDay = weights?.latest?.day
        isRobustMode = enabled
        self.metrics = metrics
    }

    /// Select from the full stored snapshot before limiting display rows. Reclassify the prefix
    /// for historical queries because a later return to baseline can confirm an earlier spike.
    public func selecting(enabled: Bool, days: Int? = nil, through: String? = nil, latestOnly: Bool = false) -> Self {
        var result = self
        if enabled != isRobustMode || (through.map { $0 < (lastDay ?? "") } ?? false) {
            var values: [String: [String: Double]] = [:]
            var counts: [String: [String: Int]] = [:]
            for metric in metrics {
                for point in metric.points {
                    if let through, point.day > through { break }
                    values[point.day, default: [:]][metric.id] = point.rawValue
                    counts[metric.id, default: [:]][point.day] = point.sampleCount
                }
            }
            let rows = values.compactMap { day, fields -> BodyMeasurement? in
                guard let date = BulkheadHealthCodec.date(fromDayString: day, timeZone: calendar.timeZone),
                      let kg = fields[BodyMetric.weight.rawValue] else { return nil }
                return BodyMeasurement(date: date, weightKg: kg, bodyFatPercent: fields[BodyMetric.bodyFat.rawValue],
                                       bmi: fields[BodyMetric.bmi.rawValue], leanMassKg: fields[BodyMetric.leanMass.rawValue],
                                       waistCm: fields[BodyMetric.waist.rawValue])
            }
            result = Self(measurements: rows, calendar: calendar, generatedAt: generatedAt,
                          enabled: enabled, counts: counts)
        }
        if latestOnly {
            for index in result.metrics.indices { result.metrics[index].trim(from: nil) }
        } else if let days, days > 0, let end = through ?? result.lastDay,
                  let date = BulkheadHealthCodec.date(fromDayString: end, timeZone: .gmt) {
            let start = date.addingTimeInterval(-Double(days - 1) * 86400)
            let cutoff = BulkheadHealthCodec.dayString(from: start, timeZone: .gmt)
            for index in result.metrics.indices { result.metrics[index].trim(from: cutoff) }
        }
        return result
    }
}
