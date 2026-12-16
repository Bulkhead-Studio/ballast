// StepHistory — Daily step counts for Today and Train in the device’s local calendar.
// INVARIANT: Every day has a slot. Only a recorded zero represents zero steps.
// WHY: Compare matched, finished days so a partial day or a missing reading cannot imply a decline.

import Foundation

public struct StepHistory: Equatable, Sendable {
    static let capacity = 365

    public struct Day: Identifiable, Equatable, Sendable {
        public var id: Date { date }
        public let date: Date
        public let steps: Int?
        public let isToday: Bool
    }

    public struct Trend: Equatable, Identifiable, Sendable {
        public let id: Date
        public let average: Double
        public let segment: Int
    }

    public struct Window: Equatable, Sendable {
        public let days: [Day]
        public let loggedDays: Int
        public let total: Int?
        public let average: Double?
        public let best: Day?
        /// Mean change in steps per day. Pairs are exactly one window apart.
        public let change: Double?
        public let comparedDays: Int

        /// Plot complete trailing windows only. Missing observations break the line.
        public var rollingWeek: [Trend] {
            var total = 0, coverage = 0, segment = 0
            var series = [Trend]()
            for i in days.indices {
                if let steps = days[i].steps { total += steps; coverage += 1 }
                if i >= 7, let expired = days[i-7].steps { total -= expired; coverage -= 1 }
                guard coverage == 7, !days[i].isToday else { segment += 1; continue }
                series.append(.init(id: days[i].date, average: Double(total) / 7, segment: segment))
            }
            return series
        }
    }

    public let days: [Day]
    public var today: Int? { days.last?.steps }

    /// Values are already combined daily totals. A later observation replaces a prior one on the same day.
    public init(now: Date = .now, dailyTotals: [Date: Int] = [:], timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        var totals = [Date: Int]()
        for (date, steps) in dailyTotals.sorted(by: { $0.key < $1.key }) {
            guard date <= now, steps >= 0, steps <= Int.max / Self.capacity else { continue }
            totals[calendar.startOfDay(for: date)] = steps
        }
        days = (1 - Self.capacity ... 0).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { return nil }
            let start = calendar.startOfDay(for: date)
            return Day(date: start, steps: totals[start], isToday: offset == 0)
        }
    }

    /// Totals and the logged-day average include today so far. The comparison excludes both
    /// today and its counterpart. No comparison is made beyond the available calendar history.
    public func window(days requested: Int) -> Window {
        let count = min(days.count, max(1, requested))
        let current = days.suffix(count)
        let logged = current.filter { $0.steps != nil }
        let total = logged.isEmpty ? nil : logged.compactMap(\.steps).reduce(0, +)
        let best = logged.max { ($0.steps ?? 0) < ($1.steps ?? 0) }
        var paired = 0
        var difference = 0.0
        if days.count >= 2 * count {
            for index in current.indices where !days[index].isToday {
                guard let value = days[index].steps, let previous = days[index - count].steps else { continue }
                paired += 1
                difference += Double(value - previous)
            }
        }
        return Window(
            days: Array(current), loggedDays: logged.count, total: total,
            average: total.map { Double($0) / Double(logged.count) }, best: best,
            change: paired > 0 ? difference / Double(paired) : nil, comparedDays: paired
        )
    }
}
