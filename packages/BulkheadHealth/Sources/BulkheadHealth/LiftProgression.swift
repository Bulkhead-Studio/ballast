// LiftProgression — Evaluate the latest comparable exposure against current local equipment.
// INVARIANT: Never edit the target or infer an effort rating from a prescription.
// WHY: A gap in the rack is a reason to hold or progress reps within the agreed range.

import Foundation

public struct LiftPolicy: Codable, Equatable, Sendable {
    public var maxJumpPercent: Int
    public var allowMoreReps: Bool
    public init(maxJumpPercent: Int = 5, allowMoreReps: Bool = true) {
        self.maxJumpPercent = maxJumpPercent
        self.allowMoreReps = allowMoreReps
    }
}

public struct LiftSuggestion: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case hold, reps, load }
    public let kind: Kind
    public let load: Double?
    public let count: Int
    public let reason: String
}

extension StrengthLibrary {
    func validate(_ e: StrengthExercise, checkInventory: Bool = true) throws {
        guard !e.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, e.name.count <= 120,
              (e.group?.count ?? 0) <= 80, (1...100).contains(e.sets), (1...1000).contains(e.minReps),
              (e.minReps...1000).contains(e.maxReps), ["kg", "lb"].contains(e.unit),
              (0...5000).contains(e.load ?? 0), (1...10).contains(e.rpe ?? 1),
              (0...10).contains(e.rir ?? 0), (e.rir == nil || e.rpe == nil),
              (0...3600).contains(e.restSeconds ?? 0), (1...86400).contains(e.seconds ?? 1),
              (0...100).contains(e.policy?.maxJumpPercent ?? 0) else {
            throw TrainingError.invalid("exercise", "Check the exercise name, sets, range, weight, effort, policy and rest.")
        }
        guard (e.warmups?.count ?? 0) <= 12, (0...3600).contains(e.transitionSeconds ?? 0),
              e.warmups?.allSatisfy({ item in
                  (1...(e.seconds == nil ? 1000 : 86400)).contains(item.count) &&
                  (0...3600).contains(item.restSeconds ?? 0) && (0...5000).contains(item.load ?? 0)
              }) != false else { throw TrainingError.invalid("warmups", "Check warm-up targets and rest times.") }
        let mismatch = TrainingError.invalid("variant", "Check the exercise identity, equipment, load basis and units.")
        guard let v = variant(e.variantID) else {
            guard e.variantID == nil, e.stationID == nil, e.seconds == nil, e.pairTotal == nil, e.policy == nil else {
                throw mismatch
            }
            return
        }
        guard e.name == v.name, (e.seconds != nil) == (v.measure == .seconds),
              e.pairTotal != true || (v.kind == .dumbbell && v.measure != .eachSide),
              v.kind != .bodyweight || (e.load == nil && e.warmups?.contains { $0.load != nil } != true) else { throw mismatch }
        if let id = e.stationID {
            guard let station = station(id), v.kind == station.kind, station.unit == e.unit else { throw mismatch }
            if checkInventory {
                let available = try station.loads(pairTotal: e.pairTotal == true)
                for load in ([e.load] + (e.warmups ?? []).map(\.load)).compactMap({ $0 }) where !available.contains(load) {
                    throw TrainingError.invalid("load", "\(load.formatted()) \(e.unit) isn’t available at \(station.name). Check the inventory.")
                }
            }
        }
    }
}

extension TrainingCalendar {
    public func recentVariants(gym: String?) -> [String] {
        entries.compactMap(\.lift).sorted { $0.startedAt > $1.startedAt }.flatMap { log in
            log.rows.reversed().compactMap { row in
                guard row.performance != nil, gym == nil || strengthLibrary.station(row.exercise.stationID)?.gym == gym else { return nil }
                return row.exercise.variantID
            }
        }
    }

    public func previousWork(for exercise: StrengthExercise, excluding sessionID: UUID? = nil) -> [LiftRow] {
        comparableWork(for: exercise, excluding: sessionID, limit: 1).first ?? []
    }

    public func comparableWork(for exercise: StrengthExercise, excluding sessionID: UUID? = nil,
                               limit: Int = 8) -> [[LiftRow]] {
        var sessions = [[LiftRow]]()
        guard limit > 0, let variant = strengthLibrary.variant(exercise.variantID),
              variant.kind == .bodyweight || strengthLibrary.station(exercise.stationID) != nil else { return [] }
        for log in entries.filter({ $0.id != sessionID }).compactMap(\.lift).filter({ $0.finishedAt != nil })
            .sorted(by: { ($0.finishedAt ?? $0.startedAt, $0.id.uuidString) > ($1.finishedAt ?? $1.startedAt, $1.id.uuidString) }) {
            let rows = log.rows.filter { row in
                let e = row.exercise
                return e.variantID == exercise.variantID && e.stationID == exercise.stationID &&
                    e.unit == exercise.unit && (e.pairTotal == true) == (exercise.pairTotal == true) &&
                    !row.isWarmup
            }
            if !rows.isEmpty { sessions.append(rows) }
            if sessions.count == limit { break }
        }
        return sessions
    }

    public func suggestion(for e: StrengthExercise, excluding sessionID: UUID? = nil) -> LiftSuggestion? {
        guard let policy = e.policy, let variant = strengthLibrary.variant(e.variantID) else { return nil }
        let rows = previousWork(for: e, excluding: sessionID)
        guard let last = rows.last else { return nil }
        let results = rows.compactMap(\.performance)
        let parts = results.flatMap(\.segments)
        let count = parts.map(\.count).min() ?? 0
        let load = parts.first?.load
        func hold(_ why: String) -> LiftSuggestion {
            .init(kind: .hold, load: load, count: count, reason: why)
        }
        guard rows.count == e.sets, last.exercise.sets == e.sets, results.count == e.sets,
              rows.allSatisfy({ $0.index == last.index }),
              results.allSatisfy({ result in
                  variant.measure == .eachSide ? result.segments.count == 2 &&
                    Set(result.segments.compactMap(\.side)) == [.left, .right] : result.segments.count == 1
              }), parts.allSatisfy({ $0.misses == 0 && $0.partials == 0 && $0.load == load }),
              count >= (e.seconds ?? e.minReps) else { return hold("Review the last sets, skips or changed load.") }
        guard results.last?.effort != nil else { return hold("Last set effort was unrated.") }
        for effort in results.compactMap(\.effort) {
            switch effort {
            case .rir(let n) where last.exercise.rpe == nil && e.rpe == nil &&
                n >= max(last.exercise.rir ?? 1, e.rir ?? 1) && n > 0: break
            case .rpe(let n) where last.exercise.rir == nil && e.rir == nil &&
                n <= min(last.exercise.rpe ?? 9, e.rpe ?? 9) && n < 10: break
            default: return hold("Effort exceeded the target or the scale changed.")
            }
        }
        let station = strengthLibrary.station(e.stationID)
        let weights = (try? station?.loads(pairTotal: e.pairTotal == true)) ?? []
        if variant.kind != .bodyweight && !weights.contains(where: { $0 == load }) {
            return hold("Check the last load against this station.")
        }
        if variant.measure != .seconds && count < e.maxReps && policy.allowMoreReps {
            return .init(kind: .reps, load: load, count: count + 1, reason: "One more rep within the range.")
        }
        guard count >= (e.seconds ?? e.maxReps) else { return hold("The upper target hasn’t been reached.") }
        guard let load, load > 0, let station else {
            return hold(variant.kind == .bodyweight ? "At the rep or time limit." : "Check the last load against this station.")
        }
        let harder = station.kind == .assistance ? weights.last { $0 < load } : weights.first { $0 > load }
        guard let harder else { return hold("No harder setting available.") }
        let jump = abs(harder - load) * 100 / load
        guard jump <= Double(policy.maxJumpPercent) + 1e-9 else {
            let percent = jump.formatted(.number.precision(.fractionLength(0...2)))
            return hold("\(harder.formatted()) \(e.unit) is a \(percent)% step. Limit \(policy.maxJumpPercent)%.")
        }
        return .init(kind: .load, load: harder, count: e.seconds ?? e.minReps,
                     reason: station.kind == .assistance ? "Less assistance." : "Next available load.")
    }
}
