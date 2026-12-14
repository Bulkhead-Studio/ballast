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

public enum LiftSetKind: String, Codable, CaseIterable, Hashable, Sendable {
    case normal
    case warmup
    case failure
    case dropSet = "drop_set"

    public var displayName: String {
        switch self {
        case .normal: "Normal"
        case .warmup: "Warm-up"
        case .failure: "Failure"
        case .dropSet: "Drop Set"
        }
    }

    public var badgeLetter: String? {
        switch self {
        case .normal: nil
        case .warmup: "W"
        case .failure: "F"
        case .dropSet: "D"
        }
    }
}

public struct SetPerformance: Codable, Equatable, Sendable {
    public var segments: [SetSegment]
    public var effort: SetEffort?
    public var warmup: Bool
    public var kind: LiftSetKind?

    public var setKind: LiftSetKind {
        get {
            if let kind { return kind }
            return warmup ? .warmup : .normal
        }
        set {
            warmup = (newValue == .warmup)
            kind = (newValue == .normal || newValue == .warmup) ? nil : newValue
        }
    }

    public init(segments: [SetSegment], effort: SetEffort? = nil, warmup: Bool = false, kind: LiftSetKind? = nil) {
        self.segments = segments
        self.effort = effort
        let resolved: LiftSetKind = kind ?? (warmup ? .warmup : .normal)
        self.warmup = (resolved == .warmup)
        self.kind = (resolved == .normal || resolved == .warmup) ? nil : resolved
    }

    private enum CodingKeys: String, CodingKey {
        case segments, effort, warmup, kind
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        segments = try c.decode([SetSegment].self, forKey: .segments)
        effort = try c.decodeIfPresent(SetEffort.self, forKey: .effort)
        let decodedWarmup = try c.decodeIfPresent(Bool.self, forKey: .warmup) ?? false
        let decodedKind = try c.decodeIfPresent(LiftSetKind.self, forKey: .kind)
        let resolved: LiftSetKind = decodedKind ?? (decodedWarmup ? .warmup : .normal)
        warmup = (resolved == .warmup)
        kind = (resolved == .normal || resolved == .warmup) ? nil : resolved
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(segments, forKey: .segments)
        try c.encodeIfPresent(effort, forKey: .effort)
        try c.encode(warmup, forKey: .warmup)
        try c.encodeIfPresent(kind, forKey: .kind)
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

    public init(index: Int, round: Int, warmup: Bool) {
        self.index = index
        self.round = round
        self.warmup = warmup
    }

    public var storageKey: String { "\(index):\(round):\(warmup ? 1 : 0)" }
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
    public fileprivate(set) var consumesSlot: Bool? = nil
    public var isWarmup: Bool {
        if let performance { return performance.warmup }
        return plannedWarmup == true
    }
    public var setKind: LiftSetKind {
        if let performance { return performance.setKind }
        return plannedWarmup == true ? .warmup : .normal
    }
    public var slotID: LiftSetID? { position }
    var position: LiftSetID? {
        if consumesSlot == true {
            return .init(index: index, round: round, warmup: plannedWarmup == true)
        }
        if isWarmup && plannedWarmup != true { return nil } // An extra warm-up never consumes a planned set.
        return .init(index: index, round: round, warmup: plannedWarmup == true)
    }
    public fileprivate(set) var performance: SetPerformance?
}

// Sort favorites so an offline replay has the same digest as the original picker selection.
public struct LiftLibrarySelection: Codable, Equatable, Sendable {
    let custom: [LiftVariant]
    let stations: [GymStation]
    let favorites: [String]

    public init(_ library: StrengthLibrary) {
        custom = library.custom
        stations = library.stations
        favorites = library.favorites.sorted()
    }

    func validated(previous: StrengthLibrary) throws -> StrengthLibrary {
        var library = StrengthLibrary()
        library.custom = custom
        library.stations = stations
        library.favorites = Set(favorites)
        try library.validate(previous: previous)
        return library
    }
}

public enum LiftAction: Codable, Equatable, Sendable {
    case startEmpty(timeZone: String, health: Bool), startWithHealth
    case exercise(index: Int?, target: StrengthExercise, library: LiftLibrarySelection?)
    case reorder([Int])
    case recordSet(LiftSetID, SetPerformance), skipSet(LiftSetID), restoreSkip(UUID), setKind(LiftSetID, LiftSetKind)
    case prepareWatch(UUID), setWatchAside
    case start, record(SetPerformance), skip, swap(StrengthExercise), correct(UUID, SetPerformance)
    case undo, finish(effort: Int?), finishEarly(effort: Int?), endRest, adjustRest(seconds: Int), discardEmpty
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
    public private(set) var recordsHealth: Bool?
    // Slot indices are permanent. Reordering a workout must never reinterpret a confirmed row.
    public let plan: [StrengthExercise]
    private var additions: [StrengthExercise]?
    private var order: [Int]?
    public var liveExercises: [StrengthExercise] {
        (plan + (additions ?? [])).enumerated().map { replacements[$0.offset] ?? $0.element }
    }
    public var executionOrder: [Int] { order ?? Array(0..<(plan.count + (additions?.count ?? 0))) }
    public var orderedExercises: [StrengthExercise] {
        let exercises = liveExercises
        return executionOrder.map { exercises[$0] }
    }
    public private(set) var rows: [LiftRow] = []
    public private(set) var finishedAt: Date?
    public private(set) var workoutEffort: Int?
    public private(set) var restUntil: Date?
    private var replacements: [Int: StrengthExercise] = [:]
    private var pendingKinds: [String: LiftSetKind]?
    var receipts: [String: String] = [:]

    public struct SetDisplay: Equatable, Sendable {
        public let kind: LiftSetKind
        public let workingNumber: Int
        public let workingTotal: Int
        public let warmupNumber: Int
        public let warmupTotal: Int

        public var label: String {
            switch kind {
            case .warmup:
                return warmupTotal > 1 ? "Warm-up \(warmupNumber) of \(warmupTotal)" : "Warm-up"
            case .failure:
                return "Failure · Set \(workingNumber) of \(workingTotal)"
            case .dropSet:
                return "Drop Set · Set \(workingNumber) of \(workingTotal)"
            case .normal:
                return "Set \(workingNumber) of \(workingTotal)"
            }
        }
    }

    public func pendingSetKind(for target: LiftTarget) -> LiftSetKind {
        pendingKinds?[target.id.storageKey] ?? (target.isWarmup ? .warmup : .normal)
    }

    /// Single source of truth for working-set and warm-up ordinals across LiftTable, LiftLogger, and Apple Watch.
    public func display(for target: LiftTarget) -> SetDisplay {
        let kind = pendingSetKind(for: target)
        let exercise = target.exercise
        func sameIdentity(_ a: StrengthExercise, _ b: StrengthExercise) -> Bool {
            a.variantID == b.variantID && a.name == b.name && a.stationID == b.stationID &&
                a.unit == b.unit && (a.pairTotal == true) == (b.pairTotal == true)
        }
        struct SlotItem {
            let order: Int
            let isTarget: Bool
            let kind: LiftSetKind
        }
        var items: [SlotItem] = []
        for row in rows where row.index == target.index && sameIdentity(row.exercise, exercise) {
            let order: Int
            if row.plannedWarmup == true { order = row.round }
            else if row.slotID == nil && row.isWarmup { order = 1000 + row.round * 2 }
            else { order = 1000 + row.round * 2 + 1 }
            items.append(.init(order: order, isTarget: false, kind: row.setKind))
        }
        for pendingItem in remaining where pendingItem.index == target.index && sameIdentity(pendingItem.exercise, exercise) {
            let order = pendingItem.isWarmup ? pendingItem.round : 1000 + pendingItem.round * 2 + 1
            items.append(.init(order: order, isTarget: pendingItem.id == target.id, kind: pendingSetKind(for: pendingItem)))
        }
        items.sort { $0.order < $1.order }
        var workingTotal = 0
        var warmupTotal = 0
        var workingNumber = 1
        var warmupNumber = 1
        for item in items {
            if item.kind == .warmup {
                warmupTotal += 1
                if item.isTarget { warmupNumber = warmupTotal }
            } else {
                workingTotal += 1
                if item.isTarget { workingNumber = workingTotal }
            }
        }
        return SetDisplay(
            kind: kind,
            workingNumber: workingNumber,
            workingTotal: max(1, workingTotal),
            warmupNumber: warmupNumber,
            warmupTotal: max(1, warmupTotal)
        )
    }

    private enum Undo: Codable, Equatable {
        case removeLast(Date?, Bool?)
        case removeLastWithKind(Date?, Bool?, LiftSetID, LiftSetKind?)
        case correct(Int, SetPerformance)
        case swap(Int, StrengthExercise?)
        case swapWithKinds(Int, StrengthExercise?, [String: LiftSetKind]?)
        case restoreKind(LiftSetID, LiftSetKind?)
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
        switch operation.action {
        case .startWithHealth: recordsHealth = true
        case .startEmpty(_, let health): recordsHealth = health
        default: break
        }
    }

    public func canRestore(_ row: LiftRow) -> Bool {
        guard finishedAt == nil, row.performance == nil, executionOrder.contains(row.index) else { return false }
        let active = liveExercises[row.index]
        let prior = row.exercise
        guard active.variantID == prior.variantID, active.name == prior.name,
              active.stationID == prior.stationID, active.unit == prior.unit,
              (active.pairTotal == true) == (prior.pairTotal == true) else { return false }
        return row.round <= (row.plannedWarmup == true ? (active.warmups?.count ?? 0) : active.sets)
    }

    public var next: LiftTarget? { pending(firstOnly: true).first }
    public var remaining: [LiftTarget] { pending(firstOnly: false) }

    private func pending(firstOnly: Bool) -> [LiftTarget] {
        guard finishedAt == nil else { return [] }
        let resolved = Set(rows.compactMap(\.position))
        var targets: [LiftTarget] = []
        var groups = Set<String>()
        let exercises = liveExercises
        let sequence = executionOrder
        for i in sequence {
            var indices = [i]
            if let group = exercises[i].group, !group.isEmpty {
                guard groups.insert(group).inserted else { continue }
                indices = sequence.filter { exercises[$0].group == group }
            }
            for j in indices {
                let exercise = exercises[j]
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
            let rounds = indices.map { exercises[$0].sets }.max() ?? 0
            for round in 0..<rounds {
                for j in indices where round < exercises[j].sets {
                    let id = LiftSetID(index: j, round: round + 1, warmup: false)
                    if resolved.contains(id) { continue }
                    targets.append(.init(id: id, exercise: exercises[j]))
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
        case .start, .startWithHealth, .startEmpty, .prepareWatch, .setWatchAside, .discardEmpty: throw invalid
        case .exercise(let index, let target, _):
            guard active, owner == .phone else { throw invalid }
            try library.validate(target)
            if let index {
                guard executionOrder.contains(index) else { throw invalid }
                let priorActive = liveExercises[index]
                let sameExercise = priorActive.variantID == target.variantID && priorActive.name == target.name &&
                    priorActive.stationID == target.stationID && priorActive.unit == target.unit &&
                    (priorActive.pairTotal == true) == (target.pairTotal == true)
                for row in rows where row.index == index {
                    guard let position = row.position else { continue }
                    if position.warmup {
                        // Rows from a pre-swap exercise are validated against row.exercise.warmups, not the replacement.
                        let rowMatchesCurrent = row.exercise.variantID == priorActive.variantID &&
                            row.exercise.name == priorActive.name &&
                            row.exercise.stationID == priorActive.stationID &&
                            row.exercise.unit == priorActive.unit &&
                            (row.exercise.pairTotal == true) == (priorActive.pairTotal == true)
                        guard !rowMatchesCurrent || !sameExercise || position.round <= (target.warmups?.count ?? 0) else {
                            throw TrainingError.invalid("sets", "Keep all logged and skipped sets in this workout.")
                        }
                    } else {
                        guard position.round <= target.sets else {
                            throw TrainingError.invalid("sets", "Keep all logged and skipped sets in this workout.")
                        }
                    }
                }
                replacements[index] = target
                prunePendingKinds()
            } else {
                let index = liveExercises.count
                guard index < 64 else { throw TrainingError.invalid("exercises", "Use up to 64 exercises.") }
                additions = (additions ?? []) + [target]
                order?.append(index)
            }
            undo = nil
            updateRest()
        case .reorder(let indices):
            guard active, owner == .phone, Set(indices).count == indices.count,
                  Set(indices).isSubset(of: Set(executionOrder)),
                  rows.allSatisfy({ indices.contains($0.index) }) else {
                throw TrainingError.invalid("order", "Keep exercises with logged or skipped sets.")
            }
            order = indices
            prunePendingKinds()
            undo = nil
            updateRest()
        case .setKind(let id, let kind):
            guard active, owner == .phone, let target = remaining.first(where: { $0.id == id }) else { throw invalid }
            let previousOverride = pendingKinds?[id.storageKey]
            let baseline: LiftSetKind = target.isWarmup ? .warmup : .normal
            var map = pendingKinds ?? [:]
            if kind == baseline {
                map.removeValue(forKey: id.storageKey)
            } else {
                map[id.storageKey] = kind
            }
            pendingKinds = map.isEmpty ? nil : map
            undo = .restoreKind(id, previousOverride)
        case .record, .recordSet, .skip, .skipSet:
            let pending: LiftTarget?
            switch op.action {
            case .skipSet(let id), .recordSet(let id, _): pending = remaining.first { $0.id == id }
            default: pending = next
            }
            guard let target = pending else { throw invalid }
            let previousOverride = pendingKinds?[target.id.storageKey]
            let wasTaggedPending = previousOverride != nil
            var performance: SetPerformance?
            switch op.action {
            case .record(let result), .recordSet(_, let result):
                try result.validate(target.exercise, library: library)
                performance = result
            default: break
            }
            if var map = pendingKinds {
                map.removeValue(forKey: target.id.storageKey)
                pendingKinds = map.isEmpty ? nil : map
            }
            let prior = next?.id
            undo = previousOverride == nil
                ? .removeLast(restUntil, restEnded)
                : .removeLastWithKind(restUntil, restEnded, target.id, previousOverride)
            let isExplicitSlot: Bool
            switch op.action {
            case .recordSet, .skipSet: isExplicitSlot = true
            default: isExplicitSlot = false
            }
            let consumesSlot: Bool? = (!target.isWarmup && performance?.warmup == true && (wasTaggedPending || isExplicitSlot)) ? true : nil
            rows.append(.init(id: op.id, index: target.index, round: target.round,
                              exercise: target.exercise, at: now, plannedWarmup: target.isWarmup ? true : nil,
                              consumesSlot: consumesSlot, performance: performance))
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
            guard active, let target = next, exercise.variantID != nil else { throw invalid }
            exercise.sets = target.exercise.sets
            exercise.group = target.exercise.group
            // Do not import the replacement's previous warm-up plan into an active lift.
            exercise.warmups = nil
            try library.validate(exercise)
            let previousKinds = pendingKinds
            let previousReplacement = replacements[target.index]
            replacements[target.index] = exercise
            prunePendingKinds()
            undo = pendingKinds == previousKinds
                ? .swap(target.index, previousReplacement)
                : .swapWithKinds(target.index, previousReplacement, previousKinds)
        case .correct(let id, let result):
            guard let i = rows.firstIndex(where: { $0.id == id }), let old = rows[i].performance else { throw invalid }
            if rows[i].position == nil && !result.warmup { throw invalid }
            try result.validate(rows[i].exercise, library: library)
            if rows[i].position != nil && result.warmup != old.warmup {
                rows[i].consumesSlot = true
            }
            undo = .correct(i, old)
            rows[i].performance = result
        case .undo:
            guard let undo else { throw invalid }
            switch undo {
            case .removeLast(let deadline, let priorRestEnded):
                rows.removeLast()
                restUntil = deadline
                restEnded = priorRestEnded
            case .removeLastWithKind(let deadline, let priorRestEnded, let slotID, let priorKind):
                rows.removeLast()
                restUntil = deadline
                restEnded = priorRestEnded
                if let priorKind {
                    var map = pendingKinds ?? [:]
                    map[slotID.storageKey] = priorKind
                    pendingKinds = map
                }
            case .correct(let index, let prior): rows[index].performance = prior
            case .swap(let index, let prior): replacements[index] = prior
            case .swapWithKinds(let index, let prior, let priorKinds):
                replacements[index] = prior
                pendingKinds = priorKinds
            case .restoreKind(let slotID, let priorKind):
                var map = pendingKinds ?? [:]
                if let priorKind { map[slotID.storageKey] = priorKind }
                else { map.removeValue(forKey: slotID.storageKey) }
                pendingKinds = map.isEmpty ? nil : map
            }
            self.undo = nil
        case .endRest:
            restUntil = nil
            restEnded = true
        case .adjustRest(let delta):
            guard active, (-600...600).contains(delta), let current = restUntil else { throw invalid }
            let adjusted = current.addingTimeInterval(Double(delta))
            if adjusted <= now {
                restUntil = nil
                restEnded = true
            } else {
                restUntil = min(adjusted, now.addingTimeInterval(3600))
                restEnded = false
            }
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
        let existing = entries.firstIndex(where: { $0.id == op.sessionID })
        let digest = try op.digest()
        if let i = existing, let old = entries[i].lift?.receipts[op.id.uuidString] {
            guard old == digest else { throw conflict }
            return
        }
        guard op.revision == revision else { throw conflict }
        if case .startEmpty(let zoneID, _) = op.action {
            guard existing == nil, let zone = TimeZone(identifier: zoneID),
                  !entries.contains(where: { $0.lift?.active == true || $0.lift?.id == op.id }) else { throw conflict }
            let slot = TrainingSlot(id: op.sessionID, day: BulkheadHealthCodec.dayString(from: now, timeZone: zone),
                                    timeZone: zoneID, title: "Open Lift", activity: "strength_training", indoor: true)
            var entry = TrainingEntry(slot: slot)
            entry.pinned = true
            entry.delivery = .notApplicable
            entry.lift = LiftRecord(operation: op, plan: [], now: now)
            entry.lift?.receipts[op.id.uuidString] = digest
            entries.append(entry)
            revision += 1
            undo = nil
            return
        }
        guard let i = existing, entries[i].slot.isStrength else { throw conflict }
        var entry = entries[i]
        switch op.action {
        case .start, .startWithHealth, .prepareWatch:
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
            if entry.slot.exercises.isEmpty {
                entries.remove(at: i)
                revision += 1
                undo = nil
                return
            }
            entry.lift = nil
        default:
            guard var log = entry.lift else { throw conflict }
            var selected: StrengthLibrary?
            if case .exercise(_, _, let edits) = op.action {
                selected = try edits?.validated(previous: strengthLibrary)
            }
            try log.apply(op, library: selected ?? strengthLibrary, now: now)
            if let selected { library = selected }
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
        let exercises = liveExercises
        let indices = Set(executionOrder)
        guard owner == .phone || (additions == nil && order == nil && recordsHealth == nil),
              exercises.count <= 64, exercises.allSatisfy({ (1...100).contains($0.sets) && ($0.warmups?.count ?? 0) <= 12 }),
              indices.count == executionOrder.count, indices.isSubset(of: Set(exercises.indices)),
              (owner == .watch) == (watchID != nil), setAside != true || owner == .watch, entry.slot.isStrength, plan == entry.slot.exercises,
              entry.status == (finishedAt == nil ? .planned : .completed),
              Set(rows.map(\.id)).count == rows.count,
              Set(rows.compactMap(\.position)).count == rows.compactMap(\.position).count,
              rows.allSatisfy({ row in
                  guard indices.contains(row.index), (1...100).contains(row.round) else { return false }
                  if row.plannedWarmup == true {
                      return row.round <= (row.exercise.warmups?.count ?? 0)
                  }
                  return row.position == nil || row.round <= exercises[row.index].sets
              }),
              replacements.keys.allSatisfy(exercises.indices.contains) else { return false }
        switch undo {
        case .removeLast, .removeLastWithKind: return !rows.isEmpty && finishedAt == nil
        case .correct(let i, _): return rows.indices.contains(i)
        case .swap(let i, _), .swapWithKinds(let i, _, _): return indices.contains(i) && finishedAt == nil
        case .restoreKind: return finishedAt == nil
        case nil: return true
        }
    }

    private mutating func prunePendingKinds() {
        guard var map = pendingKinds else { return }
        let validKeys = Set(remaining.map(\.id.storageKey))
        map = map.filter { validKeys.contains($0.key) }
        pendingKinds = map.isEmpty ? nil : map
    }
}
