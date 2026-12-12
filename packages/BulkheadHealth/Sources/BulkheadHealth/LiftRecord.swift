// LiftRecord — A single owner's confirmed sets, skips, substitutions and corrections.
// INVARIANT: Planned rows and rest deadlines never count as results. Retries retain operation IDs.
// WHY: The owner can recover a partially completed superset without repeating a confirmation.

import Foundation
import CryptoKit

public enum SetEffort: Codable, Sendable, Hashable {
    case rir(Double), rpe(Double)

    var valid: Bool {
        switch self {
        case .rir(let n): (0...10).contains(n)
        case .rpe(let n): (1...10).contains(n)
        }
    }
}

public struct SetSegment: Codable, Equatable, Sendable {
    public enum Side: String, Codable, Sendable { case left, right }
    public var load: Double?
    public var count: Int
    public var partials: Int
    public var misses: Int
    public var side: Side?

    public init(load: Double? = nil, count: Int, partials: Int = 0, misses: Int = 0, side: Side? = nil) {
        self.load = load
        self.count = count
        self.partials = partials
        self.misses = misses
        self.side = side
    }
}

public struct SetPerformance: Codable, Equatable, Sendable {
    public var segments: [SetSegment]
    public var effort: SetEffort?
    public var warmup: Bool

    public init(segments: [SetSegment], effort: SetEffort? = nil, warmup: Bool = false) {
        self.segments = segments
        self.effort = effort
        self.warmup = warmup
    }

    func validate(_ exercise: StrengthExercise, library: StrengthLibrary) throws {
        let variant = library.variant(exercise.variantID)
        let timed = exercise.seconds != nil
        let unilateral = variant?.measure == .eachSide
        guard (1...20).contains(segments.count), effort?.valid != false,
              segments.allSatisfy({ s in
                  (0...(timed ? 86400 : 1000)).contains(s.count) && (0...100).contains(s.partials) &&
                  (0...100).contains(s.misses) && (s.count + s.partials + s.misses > 0) &&
                  (!timed || (s.partials == 0 && s.misses == 0)) && (s.side != nil) == unilateral &&
                  (0...5000).contains(s.load ?? 0) && (variant?.kind != .bodyweight || s.load == nil)
              }) else { throw TrainingError.invalid("set", "Check load, completed work, sides, attempts and effort.") }
    }
}

// A slot in this frozen occurrence, independent of the order in which skips are entered.
public struct LiftSetID: Codable, Hashable, Sendable {
    public let index: Int
    public let round: Int
    public let warmup: Bool
}

public struct LiftTarget: Codable, Equatable, Identifiable, Sendable {
    public let id: LiftSetID
    public let exercise: StrengthExercise
    public var index: Int { id.index }
    public var round: Int { id.round }
    public var isWarmup: Bool { id.warmup }
}

public struct LiftRow: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let index: Int
    public let round: Int
    public let exercise: StrengthExercise
    public let at: Date
    public let plannedWarmup: Bool?
    public var isWarmup: Bool { plannedWarmup == true || performance?.warmup == true }
    var position: LiftSetID? {
        if isWarmup && plannedWarmup != true { return nil } // An extra warm-up never consumes a planned set.
        return .init(index: index, round: round, warmup: isWarmup)
    }
    public fileprivate(set) var performance: SetPerformance?
}

public enum LiftAction: Codable, Equatable, Sendable {
    case recordSet(LiftSetID, SetPerformance), skipSet(LiftSetID), restoreSkip(UUID)
    case prepareWatch(UUID), setWatchAside
    case start, record(SetPerformance), skip, swap(StrengthExercise), correct(UUID, SetPerformance)
    case undo, finish(effort: Int?), finishEarly(effort: Int?), endRest, discardEmpty
}

public struct LiftOperation: Codable, Equatable, Sendable {
    public let id: UUID
    public let sessionID: UUID
    public let revision: Int
    public let action: LiftAction

    public init(id: UUID = UUID(), sessionID: UUID, revision: Int, action: LiftAction) {
        self.id = id
        self.sessionID = sessionID
        self.revision = revision
        self.action = action
    }

    func digest() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return Data(SHA256.hash(data: try encoder.encode(self))).base64EncodedString()
    }
}

public struct LiftRecord: Codable, Equatable, Identifiable, Sendable {
    public enum Owner: String, Codable, Sendable { case phone, watch }
    public let id: UUID
    public let owner: Owner
    public internal(set) var startedAt: Date
    public let watchID: UUID?
    var watchCount: Int?
    public internal(set) var setAside: Bool?
    public var active: Bool { finishedAt == nil && setAside != true }
    private var restEnded: Bool?
    public let plan: [StrengthExercise]
    public private(set) var rows: [LiftRow] = []
    public private(set) var finishedAt: Date?
    public private(set) var workoutEffort: Int?
    public private(set) var restUntil: Date?
    private var replacements: [Int: StrengthExercise] = [:]
    var receipts: [String: String] = [:]
    private enum Undo: Codable, Equatable {
        case removeLast(Date?, Bool?), correct(Int, SetPerformance), swap(Int, StrengthExercise?)
    }
    private var undo: Undo?
    public var canUndo: Bool { undo != nil }

    init(operation: LiftOperation, plan: [StrengthExercise], now: Date) {
        self.id = operation.id
        if case .prepareWatch(let watch) = operation.action {
            self.owner = .watch
            watchID = watch
        } else {
            self.owner = .phone
            watchID = nil
        }
        self.startedAt = now
        self.plan = plan
    }

    public func canRestore(_ row: LiftRow) -> Bool {
        guard finishedAt == nil, row.performance == nil, plan.indices.contains(row.index) else { return false }
        let active = replacements[row.index] ?? plan[row.index]
        if row.plannedWarmup == true { return (active.warmups?.count ?? 0) >= row.round }
        return active == row.exercise
    }

    public var next: LiftTarget? { pending(firstOnly: true).first }
    public var remaining: [LiftTarget] { pending(firstOnly: false) }

    private func pending(firstOnly: Bool) -> [LiftTarget] {
        guard finishedAt == nil else { return [] }
        let resolved = Set(rows.compactMap(\.position))
        var targets: [LiftTarget] = []
        var groups = Set<String>()
        for i in plan.indices {
            var indices = [i]
            if let group = plan[i].group, !group.isEmpty {
                guard groups.insert(group).inserted else { continue }
                indices = plan.indices.filter { plan[$0].group == group }
            }
            for j in indices {
                let exercise = replacements[j] ?? plan[j]
                for (offset, warmup) in (exercise.warmups ?? []).enumerated() {
                    let id = LiftSetID(index: j, round: offset + 1, warmup: true)
                    if resolved.contains(id) { continue }
                    var target = exercise
                    if target.seconds != nil { target.seconds = warmup.count }
                    else { target.minReps = warmup.count; target.maxReps = warmup.count }
                    target.load = warmup.load
                    target.rpe = nil
                    target.rir = nil
                    target.restSeconds = warmup.restSeconds ?? exercise.restSeconds
                    targets.append(.init(id: id, exercise: target))
                    if firstOnly { return targets }
                }
            }
            let rounds = indices.map { plan[$0].sets }.max() ?? 0
            for round in 0..<rounds {
                for j in indices where round < plan[j].sets {
                    let id = LiftSetID(index: j, round: round + 1, warmup: false)
                    if resolved.contains(id) { continue }
                    targets.append(.init(id: id, exercise: replacements[j] ?? plan[j]))
                    if firstOnly { return targets }
                }
            }
        }
        return targets
    }

    public func restSeconds(after target: LiftTarget) -> Int? {
        let following = remaining.first { $0.id != target.id }
        return duration(after: target.exercise, round: target.round, warmup: target.isWarmup, before: following)
    }

    private func duration(after exercise: StrengthExercise, round: Int, warmup: Bool, before following: LiftTarget?) -> Int? {
        guard let following else { return nil }
        let transition = !warmup && !following.isWarmup && following.round == round &&
            exercise.group?.isEmpty == false && exercise.group == following.exercise.group
        return (transition ? exercise.transitionSeconds : nil) ?? exercise.restSeconds
    }

    private mutating func updateRest() {
        guard restEnded != true, let last = rows.last(where: { $0.performance != nil }),
              let seconds = duration(after: last.exercise, round: last.round, warmup: last.isWarmup, before: next),
              seconds > 0 else { restUntil = nil; return }
        restUntil = last.at.addingTimeInterval(Double(seconds))
    }

    mutating func apply(_ op: LiftOperation, library: StrengthLibrary, now: Date, actor: Owner = .phone) throws {
        let invalid = TrainingError.conflict("lift", "The set changed. Reopen the lift and check the last result.")
        guard owner == actor, receipts.count < 50_000 else { throw invalid }
        switch op.action {
        case .start, .prepareWatch, .setWatchAside, .discardEmpty: throw invalid
        case .record, .recordSet, .skip, .skipSet:
            let pending: LiftTarget?
            switch op.action {
            case .skipSet(let id), .recordSet(let id, _): pending = remaining.first { $0.id == id }
            default: pending = next
            }
            guard let target = pending else { throw invalid }
            var performance: SetPerformance?
            switch op.action {
            case .record(let result), .recordSet(_, let result):
                guard !target.isWarmup || result.warmup else { throw invalid }
                try result.validate(target.exercise, library: library)
                performance = result
            default: break
            }
            let prior = next?.id
            undo = .removeLast(restUntil, restEnded)
            rows.append(.init(id: op.id, index: target.index, round: target.round,
                              exercise: target.exercise, at: now, plannedWarmup: target.isWarmup ? true : nil,
                              performance: performance))
            if performance != nil { restEnded = false }
            if performance != nil || prior != next?.id { updateRest() }
        case .restoreSkip(let id):
            guard let index = rows.firstIndex(where: { $0.id == id }), canRestore(rows[index]) else {
                throw invalid
            }
            let prior = next?.id
            rows.remove(at: index)
            if prior != next?.id { updateRest() }
            undo = nil
        case .swap(var exercise):
            guard let target = next, exercise.variantID != nil else { throw invalid }
            exercise.sets = target.exercise.sets
            exercise.group = target.exercise.group
            // Do not import the replacement's previous warm-up plan into an active lift.
            exercise.warmups = nil
            try library.validate(exercise)
            undo = .swap(target.index, replacements[target.index])
            replacements[target.index] = exercise
        case .correct(let id, let result):
            guard let i = rows.firstIndex(where: { $0.id == id }), let old = rows[i].performance,
                  result.warmup == old.warmup else { throw invalid }
            try result.validate(rows[i].exercise, library: library)
            undo = .correct(i, old)
            rows[i].performance = result
        case .undo:
            guard let undo else { throw invalid }
            switch undo {
            case .removeLast(let deadline, let priorRestEnded):
                rows.removeLast()
                restUntil = deadline
                restEnded = priorRestEnded
            case .correct(let index, let prior): rows[index].performance = prior
            case .swap(let index, let prior): replacements[index] = prior
            }
            self.undo = nil
        case .endRest:
            restUntil = nil
            restEnded = true
        case .finishEarly(let effort):
            guard finishedAt == nil, rows.contains(where: { $0.performance != nil }),
                  (1...10).contains(effort ?? 1) else { throw invalid }
            for target in remaining {
                rows.append(.init(id: UUID(), index: target.index, round: target.round, exercise: target.exercise,
                                  at: now, plannedWarmup: target.isWarmup ? true : nil, performance: nil))
            }
            workoutEffort = effort
            finishedAt = now
            restUntil = nil
            undo = nil
        case .finish(let effort):
            guard finishedAt == nil, next == nil, (1...10).contains(effort ?? 1),
                  rows.contains(where: { $0.performance != nil }) else {
                throw TrainingError.invalid("finish", "Record at least one set and resolve the remaining targets.")
            }
            workoutEffort = effort
            finishedAt = now
            restUntil = nil
            undo = nil
        }
    }
}

extension TrainingEntry {
    // The imported external UUID wins when the athlete explicitly chooses a Health recording.
    public var strengthMetadata: StrengthWorkoutMetadataSeam? {
        guard let lift else { return nil }
        return StrengthWorkoutMetadataSeam(externalUUID: workoutID ?? lift.id, effortScore: lift.workoutEffort.map(Double.init))
    }
}

extension TrainingCalendar {
    mutating func performLift(_ op: LiftOperation, now: Date) throws {
        let conflict = TrainingError.conflict("lift", "The lift changed. Check the recorded work before continuing.")
        guard let i = entries.firstIndex(where: { $0.id == op.sessionID }), entries[i].slot.isStrength else { throw conflict }
        let digest = try op.digest()
        if let old = entries[i].lift?.receipts[op.id.uuidString] {
            guard old == digest else { throw conflict }
            return
        }
        guard op.revision == revision else { throw conflict }
        var entry = entries[i]
        switch op.action {
        case .start, .prepareWatch:
            guard entry.status == .planned, entry.lift == nil, !entry.slot.exercises.isEmpty,
                  !entries.contains(where: { $0.lift?.id == op.id || $0.lift?.active == true }) else {
                throw TrainingError.conflict("start", "Resume or finish the active lift first.")
            }
            if case .prepareWatch(let id) = op.action,
               entries.contains(where: { $0.lift?.watchID == id && $0.lift?.finishedAt == nil }) { throw conflict }
            entry.lift = LiftRecord(operation: op, plan: entry.slot.exercises, now: now)
            if let handoff = WatchOffer(entry, library: strengthLibrary) { _ = try handoff.encoded() }
        case .setWatchAside:
            guard let log = entry.lift, log.active, log.owner == .watch else { throw conflict }
            entry.lift?.setAside = true
        case .discardEmpty:
            guard let log = entry.lift, log.owner == .phone, log.finishedAt == nil, !log.rows.contains(where: { $0.performance != nil }) else {
                throw conflict
            }
            entry.lift = nil
        default:
            guard var log = entry.lift else { throw conflict }
            try log.apply(op, library: strengthLibrary, now: now)
            entry.lift = log
            if log.finishedAt != nil { entry.status = .completed }
        }
        entry.lift?.receipts[op.id.uuidString] = digest
        entries[i] = entry
        revision += 1
        undo = nil
    }
}

extension LiftRecord {
    func matches(_ entry: TrainingEntry) -> Bool {
        guard (owner == .watch) == (watchID != nil), setAside != true || owner == .watch, entry.slot.isStrength, plan == entry.slot.exercises,
              entry.status == (finishedAt == nil ? .planned : .completed),
              Set(rows.map(\.id)).count == rows.count,
              Set(rows.compactMap(\.position)).count == rows.compactMap(\.position).count,
              rows.allSatisfy({ row in
                  guard plan.indices.contains(row.index), (1...100).contains(row.round) else { return false }
                  if row.plannedWarmup == true {
                      return row.round <= (plan[row.index].warmups?.count ?? 0) && row.performance?.warmup != false
                  }
                  return row.round <= plan[row.index].sets
              }),
              replacements.keys.allSatisfy(plan.indices.contains) else { return false }
        switch undo {
        case .removeLast: return !rows.isEmpty && finishedAt == nil
        case .correct(let i, _): return rows.indices.contains(i)
        case .swap(let i, _): return plan.indices.contains(i) && finishedAt == nil
        case nil: return true
        }
    }
}
