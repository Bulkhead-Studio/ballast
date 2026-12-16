// TrainingTrends — Device-local numbers for Train cards and their detail sheets.
// INVARIANT: Missing measurements stay absent. Daily totals and comparisons use local civil days.
// WHY: Sparse readings, running totals and distributions all need different visual treatments.

import Foundation

public enum TrainingMetric: String, CaseIterable, Codable, Identifiable, Sendable {
    case time, energy, vo2, recovery, mix, zones, running, cycling, steps, sets, volume, muscles, lift

    public var id: Self { self }
    public var strength: Bool { [.sets, .volume, .muscles, .lift].contains(self) }
    public var compact: Bool { self != .muscles && self != .lift }
    public var accumulates: Bool { [.time, .energy, .running, .cycling, .sets, .volume].contains(self) }
}

public struct TrainingTrends: Sendable {
    public struct Reading: Equatable, Sendable {
        public let date: Date
        public let value: Double
        public init(date: Date, value: Double) { self.date = date; self.value = value }
    }

    public struct Series: Sendable {
        public let readings: [Reading]
        public let line: [Double]
        public let comparison: [Double]
        public let value: Double?
        public let change: Double?
    }

    public let strength: PerformedStrength?
    public let series: [TrainingMetric: Series]
    public let sports: [(name: String, minutes: Double)]
    public let zones: [(index: Int, minutes: Double)]
    public let start: Date
    public let end: Date
    public let incompleteEnergy: Bool
    public let incompleteDistance: Bool

    public init(workouts: [WorkoutDeltaRecord], strength: PerformedStrength?,
                vo2: [Reading], recovery: [Reading], now: Date, timeZone: TimeZone = .current) {
        var civil = Calendar(identifier: .gregorian)
        civil.timeZone = timeZone
        let today = civil.startOfDay(for: now)
        let boundaries = (-13...0).map { civil.date(byAdding: .day, value: $0, to: today)! }
        let week = boundaries[7]
        start = week
        end = now
        self.strength = strength
        var mix = [String: Double](), zoneMinutes = [Int: Double]()
        var totals = [TrainingMetric: [Date: Double]]()
        var seen = Set<UUID>()
        var partialEnergy = false, partialDistance = false
        for record in workouts where record.start <= now && record.end <= now && seen.insert(record.id).inserted {
            let sport = WorkoutActivityCatalog.descriptor(for: record.activityType)
            let run = WorkoutActivityCatalog.isRunning(record.activityType)
            let cycle = ["cycling", "indoor_cycling"].contains(sport.canonicalName)
            guard [.running, .cycling, .cardio, .swimming].contains(sport.category) ||
                    BallastFeatures.isSupportedCardio(record.activityType) else { continue }
            let day = civil.startOfDay(for: record.start)
            let minutes = record.durationSeconds / 60
            guard minutes.isFinite && minutes > 0 else { continue }
            totals[.time, default: [:]][day, default: 0] += minutes
            if let kcal = record.activeEnergyKcal, kcal.isFinite, kcal >= 0 {
                totals[.energy, default: [:]][day, default: 0] += kcal
            } else if day >= boundaries[0] { partialEnergy = true }
            if run {
                if let meters = record.distanceMeters, meters.isFinite, meters >= 0 {
                    totals[.running, default: [:]][day, default: 0] += meters / 1000
                } else if day >= boundaries[0] { partialDistance = true }
            }
            if cycle { totals[.cycling, default: [:]][day, default: 0] += minutes }
            guard day >= week else { continue }
            let name = run ? "Running" : cycle ? "Cycling" : sport.displayName
            mix[name, default: 0] += minutes
            for zone in record.heartRateZones where zone.durationSeconds.isFinite && zone.durationSeconds > 0 {
                zoneMinutes[zone.zoneIndex, default: 0] += zone.durationSeconds / 60
            }
        }
        incompleteEnergy = partialEnergy
        incompleteDistance = partialDistance
        sports = mix.map { ($0.key, $0.value) }.sorted {
            $0.minutes == $1.minutes ? $0.name < $1.name : $0.minutes > $1.minutes
        }
        zones = zoneMinutes.keys.sorted().map { ($0, zoneMinutes[$0]!) }
        if let strength {
            for (key, log) in strength.days {
                guard let day = BulkheadHealthCodec.date(fromDayString: key, timeZone: timeZone), day <= today else { continue }
                totals[.sets, default: [:]][day] = Double(log.sets)
                totals[.volume, default: [:]][day] = log.volumeKg
            }
        }

        var data = [TrainingMetric: Series]()
        for (metric, values) in totals {
            let readings = values.map { Reading(date: $0.key, value: $0.value) }.sorted { $0.date < $1.date }
            func line(_ dates: ArraySlice<Date>) -> [Double] {
                guard dates.contains(where: { values[$0] != nil }) else { return [] }
                return dates.reduce(into: [0]) { $0.append(($0.last ?? 0) + (values[$1] ?? 0)) }
            }
            let active = line(boundaries.suffix(7))
            let partial = (metric == .energy && partialEnergy) || (metric == .running && partialDistance)
            let prior = partial ? [] : line(boundaries.prefix(7))
            let difference = active.last.flatMap { current in prior.last.map { current - $0 } }
            data[metric] = Series(readings: readings, line: active, comparison: prior,
                                  value: active.last, change: difference)
        }
        for (metric, list) in [(TrainingMetric.vo2, vo2), (.recovery, recovery)] {
            let readings = list.filter { $0.value.isFinite && $0.value > 0 && $0.date <= now }.sorted { $0.date < $1.date }
            let current = readings.filter { $0.date >= week }
            let prior = readings.last { $0.date >= boundaries[0] && $0.date < week }
            let change = current.last.flatMap { latest in prior.map { latest.value - $0.value } }
            data[metric] = Series(readings: readings, line: current.map(\.value), comparison: [],
                                  value: current.last?.value, change: change)
        }
        self.series = data
    }

    public func hasData(_ metric: TrainingMetric) -> Bool {
        switch metric {
        case .mix: !sports.isEmpty
        case .zones: !zones.isEmpty
        case .muscles: (strength?.mappedSets ?? 0) > 0
        case .lift: strength?.highlight != nil
        default: series[metric]?.value != nil
        }
    }
}
