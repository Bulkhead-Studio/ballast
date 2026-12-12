// LiftTable — Render the frozen plan and actual work in the same columns.
// INVARIANT: A row retains its own exercise after a swap. Only a checkmark confirms work.
// WHY: The set number offers a one-time skip, leaving the prescription intact.

import SwiftUI
import BulkheadHealth
import BulkheadUI

enum LiftAnchor: Hashable {
    case pending(LiftSetID)
    case logged(UUID)
}

struct LiftLine: Identifiable {
    private let source: Source
    private enum Source { case actual(LiftRow), pending(LiftTarget) }
    init(_ row: LiftRow) { source = .actual(row) }
    init(_ target: LiftTarget) { source = .pending(target) }
    var exercise: StrengthExercise {
        switch source { case .actual(let row): row.exercise; case .pending(let target): target.exercise }
    }
    var row: LiftRow? { if case .actual(let row) = source { return row }; return nil }
    var target: LiftTarget? { if case .pending(let target) = source { return target }; return nil }
    var round: Int { row?.round ?? target?.round ?? 0 }
    var warmup: Bool { row?.isWarmup ?? target?.isWarmup ?? false }
    var id: LiftAnchor {
        switch source { case .actual(let row): .logged(row.id); case .pending(let target): .pending(target.id) }
    }
    var title: String { warmup ? "Warm-up \(round)" : "Set \(round)" }
    var skipped: Bool { row != nil && row?.performance == nil }
    var order: Int {
        if warmup && (row == nil || row?.plannedWarmup == true) { return round }
        return 1000 + round * 2 + (warmup ? 0 : 1)
    }
}

struct LiftBlock: Identifiable {
    let index: Int
    let exercise: StrengthExercise
    var lines: [LiftLine]
    var id: String { "\(index)-\(exercise.variantID ?? exercise.name)-\(exercise.stationID?.uuidString ?? "")-\(exercise.unit)-\(exercise.pairTotal == true)" }

    static func make(_ log: LiftRecord, remaining: [LiftTarget]) -> [LiftBlock] {
        var blocks: [LiftBlock] = []
        var locations: [String: Int] = [:]
        func append(_ index: Int, _ line: LiftLine) {
            let block = LiftBlock(index: index, exercise: line.exercise, lines: [])
            if locations[block.id] == nil {
                locations[block.id] = blocks.count
                blocks.append(block)
            }
            if let position = locations[block.id] { blocks[position].lines.append(line) }
        }
        for row in log.rows { append(row.index, LiftLine(row)) }
        for item in remaining { append(item.index, LiftLine(item)) }
        for i in blocks.indices {
            blocks[i].lines.sort { $0.order < $1.order }
        }
        let order = log.executionOrder
        let exercises = log.liveExercises
        func rank(_ block: LiftBlock) -> (Int, Int) {
            let position = order.firstIndex(of: block.index) ?? Int.max
            guard let group = exercises[block.index].group, !group.isEmpty else { return (position, position) }
            return (order.firstIndex { exercises[$0].group == group } ?? position, position)
        }
        return blocks.sorted { rank($0) < rank($1) }
    }
}

struct LiftTable: View {
    let block: LiftBlock
    let log: LiftRecord
    let next: LiftTarget?
    let calendar: TrainingCalendar
    let sessionID: UUID
    let edit: (LiftLine) -> Void
    let confirm: (LiftTarget) -> Void
    let commit: (LiftAction) -> Void
    let swap: () -> Void
    let change: (LiftChange.Kind) -> Void
    @Environment(\.dynamicTypeSize) private var size
    private var library: StrengthLibrary { calendar.strengthLibrary }
    private var exercise: StrengthExercise { block.exercise }
    private var variant: LiftVariant? { library.variant(exercise.variantID) }
    private var loaded: Bool { variant?.kind != .bodyweight }
    private var ink: Color { BulkheadPalette.gaugeEmerald }
    private var current: Bool { block.lines.contains { $0.target != nil && $0.target?.id == next?.id } }
    private var readOnly: Bool { log.owner == .watch }
    private var live: StrengthExercise? {
        guard log.active, !readOnly else { return nil }
        let active = log.liveExercises[block.index]
        return LiftBlock(index: block.index, exercise: active, lines: []).id == block.id ? active : nil
    }
    private var groupLabel: String? {
        let exercises = log.liveExercises
        guard let group = exercises[block.index].group, !group.isEmpty else { return nil }
        let order = log.executionOrder.filter { exercises[$0].group == group }
        guard order.count > 1, let offset = order.firstIndex(of: block.index) else { return nil }
        return "\(group)\(offset + 1)"
    }

    var body: some View {
        let previous = calendar.previousWork(for: exercise, excluding: sessionID)
        VStack(spacing: 0) {
            header.padding(.horizontal, 12)
            if size < .xxLarge { columns }
            ForEach(block.lines) { line in
                let prior = line.warmup ? nil : previous.last { $0.round == line.round }
                let active = line.target != nil && line.target?.id == next?.id
                VStack(spacing: 0) {
                    values(line, prior: prior, active: active)
                    if let result = line.row?.performance, result.segments.count > 1 || result.effort != nil ||
                        result.segments.contains(where: { $0.misses > 0 || $0.partials > 0 }) {
                        Text(result.label(line.exercise, library))
                            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal).padding(.bottom, 8)
                    }
                }
                .background(active ? ink.opacity(0.10) : Color.clear, in: .rect(cornerRadius: 18))
                .id(line.id)
            }
            if let live, live.sets < 100 {
                Button {
                    var updated = live
                    updated.sets += 1
                    commit(.exercise(index: block.index, target: updated, library: nil))
                } label: {
                    Label("Add Set", systemImage: "plus").font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Add Set, \(exercise.name)")
            }
        }
        .padding(.vertical, 6)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 24))
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let groupLabel { Text(groupLabel).foregroundStyle(ink).font(.subheadline.bold()) }
            NavigationLink {
                ExerciseDetail(exercise: exercise, library: library, calendar: calendar, excluding: sessionID)
            } label: {
                HStack(spacing: 8) {
                    if let kind = Equipment(exercise, in: library) {
                        TrainEquipmentGlyph(kind: kind, width: 22).foregroundStyle(.secondary)
                    }
                    Text(exercise.name).font(.headline)
                    if variant != nil { Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary) }
                }.frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(variant == nil)
            Spacer(minLength: 0)
            if live != nil {
                Menu {
                    if current, let next {
                        Button("Adjust", systemImage: "slider.horizontal.3") {
                            if let line = block.lines.first(where: { $0.target?.id == next.id }) { edit(line) }
                        }
                        Button("Skip Set", systemImage: "forward.end") { commit(.skipSet(next.id)) }
                        Button("Swap Exercise", systemImage: "arrow.left.arrow.right", action: swap)
                    }
                    Button("Edit Exercise", systemImage: "pencil") { change(.edit(block.index)) }
                    Button("Reorder Exercises", systemImage: "arrow.up.arrow.down") { change(.reorder) }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel(current ? "Exercise Options" : "Options, \(exercise.name)")
            }
        }
    }

    private var unit: String {
        let basis = exercise.basis(library)
        return [exercise.unit, basis == "incl. bar" ? "" : basis].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private var columns: some View {
        HStack(spacing: 4) {
            Text("Set").frame(width: 44)
            Text("Previous").frame(maxWidth: .infinity)
            if loaded {
                HStack(spacing: 3) {
                    if let kind = variant?.kind {
                        TrainEquipmentGlyph(kind: kind == .barbell ? .barbell : (kind == .dumbbell ? .dumbbell : .stack), width: 16)
                    }
                    Text(unit)
                }.frame(width: 76)
            }
            Text(exercise.seconds != nil ? "Sec" : (variant?.measure == .eachSide ? "Per side" : "Reps")).frame(width: 60)
            Image(systemName: "checkmark").frame(width: 44)
        }
        .font(.caption).foregroundStyle(.secondary).padding(.vertical, 5).padding(.horizontal, 6)
    }

    private func values(_ line: LiftLine, prior: LiftRow?, active: Bool) -> some View {
        let actual = line.row?.performance
        let action = line.skipped ? "Restore" : "Adjust"
        let details = line.skipped ? "Skipped" : actual?.label(line.exercise, library) ?? line.exercise.compactTarget(library)
        return HStack(spacing: 4) {
            let badge = Text(line.warmup ? "W" : "\(line.round)")
                .font(.subheadline.bold())
                .foregroundStyle(line.warmup ? BulkheadPalette.marineBrass : Color.primary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
            if let target = line.target, !readOnly {
                Menu {
                    Button("Skip Set", systemImage: "forward.end") { commit(.skipSet(target.id)) }
                    Button("Adjust", systemImage: "slider.horizontal.3") { edit(line) }
                } label: { badge }.accessibilityLabel("Options for \(line.title), \(exercise.name)")
            } else { badge }
            Button {
                if let row = line.row, line.skipped { commit(.restoreSkip(row.id)) }
                else { edit(line) }
            } label: {
                if line.skipped {
                    HStack {
                        Text("Skipped").foregroundStyle(.secondary)
                        if let row = line.row, log.canRestore(row), !readOnly { Text("Restore").foregroundStyle(ink) }
                    }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                } else if size >= .xxLarge {
                    VStack(alignment: .leading) {
                        Text(details)
                        if let prior { Text("Previous · \(short(prior))").foregroundStyle(.secondary).font(.footnote) }
                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                } else {
                    HStack(spacing: 4) {
                        Text(prior.map(short) ?? "–").foregroundStyle(.secondary).frame(maxWidth: .infinity)
                        if loaded {
                            let amount = actual == nil ? line.exercise.load : actual?.segments.first?.load
                            cell(amount?.formatted() ?? "–", width: 76, filled: actual == nil)
                        }
                        let count = actual?.segments.first?.count ?? line.exercise.seconds ?? line.exercise.minReps
                        cell("\(count)", width: 60, filled: actual == nil)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(line.row == nil ? "\(action) \(line.title), \(exercise.name)" : "\(line.title), \(exercise.name), \(details)")
            .accessibilityValue(line.row == nil ? details : "")
            .accessibilityHint(line.skipped ? "Restore skipped set" : "Edit set")
            .disabled(readOnly || (line.skipped && line.row.map { !log.canRestore($0) } == true))
            Button {
                if let target = line.target { confirm(target) }
                else if let row = line.row, line.skipped { commit(.restoreSkip(row.id)) }
                else { edit(line) }
            } label: {
                Image(systemName: line.skipped ? "forward.end" : (actual == nil ? "circle" : "checkmark.circle.fill"))
                    .font(.system(size: line.skipped ? 18 : 27, weight: active ? .medium : .regular))
                    .foregroundStyle(actual != nil || active ? ink : Color(uiColor: .tertiaryLabel))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(active ? "Log Set" : "\(line.skipped ? "Restore" : actual == nil ? "Log" : "Correct") \(line.title), \(exercise.name)")
            .accessibilityValue(details)
            .disabled(readOnly || (line.skipped && line.row.map { !log.canRestore($0) } == true))
        }
        .font(.subheadline.monospacedDigit()).padding(.horizontal, 6)
    }

    private func cell(_ number: String, width: CGFloat, filled: Bool) -> some View {
        Text(number).fontWeight(.medium).frame(width: width, height: 32)
            .background(filled ? Color(uiColor: .tertiarySystemFill) : .clear, in: .rect(cornerRadius: 9))
    }

    private func short(_ row: LiftRow) -> String {
        guard let result = row.performance, let segment = result.segments.first else { return "Skipped" }
        if result.segments.count > 1 || segment.partials > 0 || segment.misses > 0 {
            return result.label(row.exercise, library)
        }
        return (segment.load.map { $0.formatted() + " × " } ?? "") + "\(segment.count)"
    }
}
