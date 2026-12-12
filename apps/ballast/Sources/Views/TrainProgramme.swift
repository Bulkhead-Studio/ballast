// TrainProgramme — Projections of accepted prescriptions, anchored to each programme's first day.
// INVARIANT: A distance goal or an open interval doesn't imply a duration. No logged data enters these totals.
// WHY: The same week selection drives the two graphs, the calendar and the per-lift drill-down.

import Foundation
import BulkheadHealth

struct TrainProgramme {
    struct Week: Identifiable {
        let id: Int
        let start: String
        var sets = 0
        var seconds = 0.0
        var runs = 0
        var untimed = 0
        var lifts = 0
        var others = 0

        var range: String { start.trainDateLabel + " – " + TrainWeek.shift(start, by: 6).trainDateLabel }
        var volume: String {
            [lifts == 1 ? "1 lift" : "\(lifts) lifts", runs == 1 ? "1 run" : "\(runs) runs",
             others > 0 ? "\(others) other" : nil].compactMap { $0 }.joined(separator: " · ")
        }
        var minutes: String {
            if runs > 0 && runs == untimed { return "—" }
            if seconds > 0 && seconds < 60 { return "<1" }
            return (seconds / 60).formatted(.number.precision(.fractionLength(0...1)))
        }
    }

    struct LiftID: Hashable {
        let variant: String?
        let station: UUID?
        let unit: String
        let pair: Bool
        let unidentified: Target.ID?
    }

    struct Target: Identifiable {
        struct ID: Hashable {
            let slot: UUID
            let offset: Int
        }
        let id: ID
        let week: Int
        let slot: TrainingSlot
        var exercise: StrengthExercise { slot.exercises[id.offset] }
        var key: LiftID {
            LiftID(variant: exercise.variantID, station: exercise.stationID, unit: exercise.unit,
                   pair: exercise.pairTotal == true, unidentified: exercise.variantID == nil ? id : nil)
        }
    }

    let weeks: [Week]
    let targets: [Target]

    init(program: TrainingProgram, entries: [TrainingEntry]) {
        var totals = (0..<program.weeks).map { Week(id: $0 + 1, start: TrainWeek.shift(program.startDay, by: $0 * 7)) }
        var rows: [Target] = []
        for entry in entries where entry.slot.programID == program.id &&
            (entry.status == .planned || entry.status == .completed) {
            let slot = entry.slot
            let day = TrainWeek.distance(from: program.startDay, to: slot.day)
            guard day >= 0, totals.indices.contains(day / 7) else { continue }
            let i = day / 7
            if slot.isStrength {
                totals[i].lifts += 1
                for j in slot.exercises.indices {
                    totals[i].sets += slot.exercises[j].sets
                    rows.append(.init(id: .init(slot: slot.id, offset: j), week: i + 1, slot: slot))
                }
            } else if slot.activity == "running" {
                totals[i].runs += 1
                if let seconds = slot.plannedRunSeconds { totals[i].seconds += seconds }
                else { totals[i].untimed += 1 }
            } else {
                totals[i].others += 1
            }
        }
        weeks = totals
        targets = rows.sorted {
            ($0.slot.day, $0.slot.time ?? "24:00", $0.slot.order, $0.slot.id.uuidString, $0.id.offset) <
            ($1.slot.day, $1.slot.time ?? "24:00", $1.slot.order, $1.slot.id.uuidString, $1.id.offset)
        }
    }
}

extension TrainingSlot {
    var plannedRunSeconds: Double? {
        guard activity == "running" else { return nil }
        switch kind {
        case .singleGoal: return goal?.goalKind == .timeSeconds ? goal?.goalValue : nil
        case .pacer: return durationSeconds
        case .custom:
            var total = 0.0
            for step in [warmup, cooldown].compactMap({ $0 }) {
                guard step.goalKind == .timeSeconds, let value = step.goalValue else { return nil }
                total += value
            }
            for block in blocks {
                for step in [block.work, block.recovery].compactMap({ $0 }) {
                    guard step.goalKind == .timeSeconds, let value = step.goalValue else { return nil }
                    total += Double(block.iterations) * value
                }
            }
            return total > 0 ? total : nil
        }
    }
}
