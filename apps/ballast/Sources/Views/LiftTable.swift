// LiftTable — Render the frozen plan and actual work in a centered, tactile card grid.
// INVARIANT: A row retains its own exercise after a swap. Only a checkmark confirms work.
// WHY: Centered circular set badges, rounded numeric pills, and superset connectors keep live logging effortless.

import SwiftUI
import BulkheadHealth
import BulkheadUI

enum LiftAnchor: Hashable {
    case slot(LiftSetID)
    case extra(UUID)
}

struct LiftLine: Identifiable {
    private let source: Source
    private enum Source { case actual(LiftRow), pending(LiftTarget, LiftSetKind) }
    var displayNumber: Int = 1

    init(_ row: LiftRow) { source = .actual(row) }
    init(_ target: LiftTarget, kind: LiftSetKind) { source = .pending(target, kind) }

    var exercise: StrengthExercise {
        switch source { case .actual(let row): row.exercise; case .pending(let target, _): target.exercise }
    }
    var row: LiftRow? { if case .actual(let row) = source { return row }; return nil }
    var target: LiftTarget? { if case .pending(let target, _) = source { return target }; return nil }
    var round: Int { row?.round ?? target?.round ?? 0 }
    var setKind: LiftSetKind {
        switch source {
        case .actual(let row): row.setKind
        case .pending(_, let kind): kind
        }
    }
    var warmup: Bool { setKind == .warmup }
    var id: LiftAnchor {
        switch source {
        case .actual(let row):
            if let slot = row.slotID { return .slot(slot) }
            return .extra(row.id)
        case .pending(let target, _):
            return .slot(target.id)
        }
    }
    var title: String {
        switch setKind {
        case .warmup: "Warm-up \(displayNumber)"
        case .failure: "Failure Set \(displayNumber)"
        case .dropSet: "Drop Set \(displayNumber)"
        case .normal: "Set \(displayNumber)"
        }
    }
    var skipped: Bool { row != nil && row?.performance == nil }
    var order: Int {
        switch source {
        case .pending(let target, _):
            return target.isWarmup ? target.round : 1000 + target.round * 2 + 1
        case .actual(let row):
            if row.plannedWarmup == true { return row.round }
            if row.slotID == nil && row.isWarmup { return 1000 + row.round * 2 }
            return 1000 + row.round * 2 + 1
        }
    }
}

struct LiftBlock: Identifiable {
    let index: Int
    let exercise: StrengthExercise
    var lines: [LiftLine]
    var live: StrengthExercise?
    var groupLabel: String?
    var joinsNext = false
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
        for item in remaining { append(item.index, LiftLine(item, kind: log.pendingSetKind(for: item))) }
        for i in blocks.indices {
            blocks[i].lines.sort { $0.order < $1.order }
            var workingIndex = 0
            var warmupIndex = 0
            for j in blocks[i].lines.indices {
                if !blocks[i].lines[j].warmup {
                    workingIndex += 1
                    blocks[i].lines[j].displayNumber = workingIndex
                } else {
                    warmupIndex += 1
                    blocks[i].lines[j].displayNumber = warmupIndex
                }
            }
        }
        let order = log.executionOrder
        let exercises = log.liveExercises
        func rank(_ block: LiftBlock) -> (Int, Int) {
            let position = order.firstIndex(of: block.index) ?? Int.max
            guard let group = exercises[block.index].group, !group.isEmpty else { return (position, position) }
            return (order.firstIndex { exercises[$0].group == group } ?? position, position)
        }
        blocks.sort { rank($0) < rank($1) }
        for i in blocks.indices {
            let index = blocks[i].index
            let active = exercises[index]
            if log.active, log.owner == .phone, LiftBlock(index: index, exercise: active, lines: []).id == blocks[i].id {
                blocks[i].live = active
            }
            guard let group = active.group, !group.isEmpty else { continue }
            let members = order.filter { exercises[$0].group == group }
            guard members.count > 1, let offset = members.firstIndex(of: index) else { continue }
            blocks[i].groupLabel = "\(group)\(offset + 1)"
            if i > 0, exercises[blocks[i - 1].index].group == group { blocks[i - 1].joinsNext = true }
        }
        return blocks
    }
}

struct LiftTable: View {
    static let spacing: CGFloat = 14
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
    @Environment(\.colorScheme) private var scheme
    private var library: StrengthLibrary { calendar.strengthLibrary }
    private var exercise: StrengthExercise { block.exercise }
    private var variant: LiftVariant? { library.variant(exercise.variantID) }
    private var loaded: Bool { variant?.kind != .bodyweight }
    private var ink: Color { BallastInk.emerald(for: scheme) }
    private var current: Bool { block.lines.contains { $0.target != nil && $0.target?.id == next?.id } }
    private var readOnly: Bool { log.owner == .watch }

    private var subtitleText: String? {
        var parts: [String] = []
        if let kind = variant?.kind { parts.append(kind.rawValue.capitalized) }
        if let primary = variant?.primaryMuscles.first { parts.append(primary.displayName) }
        if let station = library.station(exercise.stationID) { parts.append("\(station.gym) · \(station.name)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        let previous = calendar.previousWork(for: exercise, excluding: sessionID)
            .sorted { ($0.round, $0.at) < ($1.round, $1.at) }
        let suggestion = calendar.suggestion(for: exercise)
        let dark = scheme == .dark

        VStack(spacing: 0) {
            header
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 6)

            if size < .xxLarge { columns }

            VStack(spacing: 4) {
                ForEach(block.lines) { line in
                    let prior = line.warmup ? nil : (previous.indices.contains(line.displayNumber - 1) ? previous[line.displayNumber - 1] : nil)
                    let active = line.target != nil && line.target?.id == next?.id
                    VStack(spacing: 0) {
                        values(line, prior: prior, active: active)
                        if let result = line.row?.performance, result.segments.count > 1 || result.effort != nil ||
                            result.segments.contains(where: { $0.misses > 0 || $0.partials > 0 }) {
                            Text(result.label(line.exercise, library))
                                .font(.footnote).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 6)
                        }
                    }
                    .background {
                        if active {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(ink.opacity(dark ? 0.18 : 0.12))
                                .padding(.horizontal, 6)
                        }
                    }
                    .id(line.id)
                }
            }
            .padding(.bottom, 6)

            if let live = block.live, live.sets < 100 {
                Divider().padding(.horizontal, 14)
                HStack(spacing: 0) {
                    if let suggestion {
                        HStack(spacing: 5) {
                            Image(systemName: "chart.line.uptrend.xyaxis")
                                .font(.caption)
                                .foregroundStyle(ink)
                            Text(suggestion.kind == .hold ? "Hold" : "Next")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        Divider().frame(height: 20)
                    }
                    Button {
                        var updated = live
                        updated.sets += 1
                        commit(.exercise(index: block.index, target: updated, library: nil))
                    } label: {
                        Label("Add Set", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ink)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add Set, \(exercise.name)")
                }
            }
        }
        .background(
            dark ? Color(red: 0.125, green: 0.133, blue: 0.152) : Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(
                    block.groupLabel != nil
                        ? Color.blue.opacity(dark ? 0.45 : 0.35)
                        : (dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)),
                    lineWidth: block.groupLabel != nil ? 1.2 : 0.8
                )
        )
        .shadow(color: dark ? .clear : Color.black.opacity(0.04), radius: 8, x: 0, y: 3)
        .overlay(alignment: .bottom) {
            if block.joinsNext {
                ZStack {
                    Rectangle()
                        .fill(Color.blue.opacity(0.55))
                        .frame(width: 2, height: Self.spacing + 12)
                    Image(systemName: "link")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Color.blue, in: .circle)
                }
                .offset(y: Self.spacing / 2 + 6)
                .accessibilityHidden(true)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            NavigationLink {
                ExerciseDetail(exercise: exercise, library: library, calendar: calendar, excluding: sessionID)
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(current ? ink.opacity(0.16) : Color.primary.opacity(scheme == .dark ? 0.08 : 0.06))
                            .frame(width: 40, height: 40)
                        if let kind = Equipment(exercise, in: library) {
                            TrainEquipmentGlyph(kind: kind, width: 22)
                                .foregroundStyle(current ? ink : Color.secondary)
                        } else {
                            Image(systemName: "dumbbell.fill")
                                .font(.callout)
                                .foregroundStyle(current ? ink : Color.secondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            if let groupLabel = block.groupLabel {
                                Text(groupLabel)
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.blue.opacity(0.18), in: Capsule())
                                    .foregroundStyle(.blue)
                            }
                            Text(exercise.name)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                        }
                        if let subtitleText {
                            Text(subtitleText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(variant == nil)

            Spacer(minLength: 4)

            if block.live != nil {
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
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                        .background(Color.primary.opacity(scheme == .dark ? 0.08 : 0.05), in: .circle)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(current ? "Exercise Options" : "Options, \(exercise.name)")
            }
        }
    }

    private var unit: String {
        let basis = exercise.basis(library)
        return [exercise.unit, basis == "incl. bar" ? "" : basis].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private var columns: some View {
        HStack(spacing: 8) {
            Text("SET").frame(width: 44, alignment: .center)
            Text("PREVIOUS").frame(maxWidth: .infinity, alignment: .center)
            if loaded {
                Text(unit.uppercased()).frame(width: 78, alignment: .center)
            }
            Text(exercise.seconds != nil ? "SEC" : (variant?.measure == .eachSide ? "SIDE" : "REPS"))
                .frame(width: 64, alignment: .center)
            Image(systemName: "checkmark").frame(width: 44, alignment: .center).accessibilityHidden(true)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
    }

    private func values(_ line: LiftLine, prior: LiftRow?, active: Bool) -> some View {
        let actual = line.row?.performance
        let action = line.skipped ? "Restore" : "Adjust"
        let details = line.skipped ? "Skipped" : actual?.label(line.exercise, library) ?? line.exercise.compactTarget(library)
        let canRestore = line.skipped && !readOnly && line.row.map { log.canRestore($0) } == true
        let dark = scheme == .dark

        return HStack(spacing: 8) {
            let badge = setBadge(for: line, active: active, logged: actual != nil, dark: dark)

            // Single structural Menu branch across pending -> logged transitions prevents SwiftUI row-badge flashing.
            if !readOnly && !line.skipped && (line.target != nil || line.row?.performance != nil) {
                Menu {
                    Section("Set Type") {
                        ForEach(LiftSetKind.allCases, id: \.self) { kind in
                            if let target = line.target {
                                Button {
                                    commit(.setKind(target.id, kind))
                                } label: {
                                    Label(
                                        setTypeMenuTitle(kind),
                                        systemImage: line.setKind == kind ? "checkmark" : setTypeMenuIcon(kind)
                                    )
                                }
                            } else if let row = line.row, let perf = row.performance, (row.slotID != nil || kind == .warmup) {
                                Button {
                                    var updated = perf
                                    updated.setKind = kind
                                    commit(.correct(row.id, updated))
                                } label: {
                                    Label(
                                        setTypeMenuTitle(kind),
                                        systemImage: line.setKind == kind ? "checkmark" : setTypeMenuIcon(kind)
                                    )
                                }
                            }
                        }
                    }
                    Divider()
                    Button(line.target != nil ? "Adjust Load / Reps" : "Edit Set", systemImage: "slider.horizontal.3") { edit(line) }
                    if let target = line.target {
                        Button("Skip Set", systemImage: "forward.end", role: .destructive) { commit(.skipSet(target.id)) }
                    }
                } label: { badge }
                    .accessibilityLabel("Set type for \(line.title), \(exercise.name)")
                    .accessibilityValue(line.setKind.displayName)
            } else if let row = line.row, line.skipped, canRestore {
                Button { commit(.restoreSkip(row.id)) } label: { badge }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Restore \(line.title), \(exercise.name)")
            } else { badge }

            Button {
                if let row = line.row, line.skipped { commit(.restoreSkip(row.id)) }
                else { edit(line) }
            } label: {
                if line.skipped {
                    HStack(spacing: 6) {
                        Text("Skipped").foregroundStyle(.secondary)
                        if canRestore { Text("Restore").foregroundStyle(ink).fontWeight(.semibold) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                } else if size >= .xxLarge {
                    VStack(alignment: .leading) {
                        Text(details)
                        if let prior { Text("Previous · \(short(prior))").foregroundStyle(.secondary).font(.footnote) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                } else {
                    HStack(spacing: 8) {
                        Text(prior.map(short) ?? "–")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity, alignment: .center)
                        if loaded {
                            let amount = actual == nil ? line.exercise.load : actual?.segments.first?.load
                            pillCell(amount?.formatted() ?? "–", width: 78, logged: actual != nil, active: active)
                        }
                        let count = actual?.segments.first?.count ?? line.exercise.seconds ?? line.exercise.minReps
                        pillCell("\(count)", width: 64, logged: actual != nil, active: active)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(line.row == nil ? "\(action) \(line.title), \(exercise.name)" : "\(line.title), \(exercise.name), \(details)")
            .accessibilityValue(line.row == nil ? details : "")
            .accessibilityHint(line.skipped ? "Restore skipped set" : "Edit set")
            .disabled(readOnly || (line.skipped && !canRestore))

            Button {
                if let target = line.target { confirm(target) }
                else if let row = line.row, line.skipped { commit(.restoreSkip(row.id)) }
                else { edit(line) }
            } label: {
                Image(systemName: line.skipped ? "forward.end" : (actual == nil ? "circle" : "checkmark.circle.fill"))
                    .font(.system(size: line.skipped ? 18 : 26, weight: active ? .semibold : .regular))
                    .foregroundStyle(actual != nil || active ? ink : Color(uiColor: .tertiaryLabel))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(active ? "Log Set" : "\(line.skipped ? "Restore" : actual == nil ? "Log" : "Correct") \(line.title), \(exercise.name)")
            .accessibilityValue(details)
            .disabled(readOnly || (line.skipped && !canRestore))
        }
        .font(.subheadline.monospacedDigit())
        .padding(.horizontal, 10)
    }

    private func setBadge(for line: LiftLine, active: Bool, logged: Bool, dark: Bool) -> some View {
        let tint: Color = switch line.setKind {
        case .warmup: Color.orange
        case .failure: Color.red
        case .dropSet: Color.blue
        case .normal: (active || logged) ? ink : Color.secondary
        }
        let fill: Color = switch line.setKind {
        case .warmup: Color.orange.opacity(dark ? 0.24 : 0.16)
        case .failure: Color.red.opacity(dark ? 0.24 : 0.16)
        case .dropSet: Color.blue.opacity(dark ? 0.24 : 0.16)
        case .normal:
            if active { ink.opacity(0.22) }
            else if logged { ink.opacity(dark ? 0.18 : 0.12) }
            else { Color.primary.opacity(dark ? 0.08 : 0.06) }
        }
        let text = line.setKind.badgeLetter ?? "\(line.displayNumber)"
        return ZStack {
            Circle()
                .fill(fill)
                .frame(width: 30, height: 30)
            Text(text)
                .font(.system(.footnote, design: .rounded, weight: (line.setKind != .normal || active || logged) ? .bold : .semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
        }
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }

    private func setTypeMenuTitle(_ kind: LiftSetKind) -> String {
        switch kind {
        case .normal: "Normal"
        case .warmup: "Warm-up (W)"
        case .failure: "Failure (F)"
        case .dropSet: "Drop Set (D)"
        }
    }

    private func setTypeMenuIcon(_ kind: LiftSetKind) -> String {
        switch kind {
        case .normal: "number.circle"
        case .warmup: "flame.fill"
        case .failure: "bolt.fill"
        case .dropSet: "arrow.down.circle.fill"
        }
    }

    private func pillCell(_ number: String, width: CGFloat, logged: Bool, active: Bool) -> some View {
        let dark = scheme == .dark
        return Text(number)
            .font(.system(.body, design: .rounded, weight: active || logged ? .bold : .medium))
            .monospacedDigit()
            .foregroundStyle(logged ? .primary : (active ? .primary : .secondary))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 4)
            .frame(width: width, height: 34, alignment: .center)
            .background(
                logged
                    ? ink.opacity(dark ? 0.18 : 0.12)
                    : Color.primary.opacity(dark ? (active ? 0.12 : 0.07) : (active ? 0.08 : 0.045)),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(active && !logged ? ink.opacity(0.45) : Color.clear, lineWidth: 1)
            )
    }

    private func short(_ row: LiftRow) -> String {
        guard let result = row.performance, let segment = result.segments.first else { return "Skipped" }
        if result.segments.count > 1 || segment.partials > 0 || segment.misses > 0 {
            return result.label(row.exercise, library)
        }
        return (segment.load.map { $0.formatted() + " × " } ?? "") + "\(segment.count)"
    }
}
