// TrainProgrammeView — Browse the accepted training program block without leaving Train.
// INVARIANT: Each chart uses its own scale and its bars span the card cleanly without left-alignment dead space.
// WHY: A lifter can inspect volume and targets across the block with zero agent-config clutter.

import SwiftUI
import BulkheadHealth
import BulkheadUI

struct TrainProgrammeView: View {
    let state: BallastAppState
    let program: TrainingProgram
    let week: Int
    let select: (TrainingProgram) -> Void
    let focus: (String) -> Void
    let openWeek: () -> Void
    let openSlot: (TrainingSlot) -> Void
    @State private var showingTargets = false
    @ScaledMetric(relativeTo: .caption) private var minColumn: CGFloat = 40

    var body: some View {
        let overview = TrainProgramme(program: program, entries: state.training.entries.filter {
            state.features.allows($0.slot)
        })
        let current = overview.weeks.first { $0.id == week }
        let hasStrengthBars = state.features.strength && overview.weeks.contains { $0.sets > 0 }
        let hasRunBars = state.features.running && overview.weeks.contains { $0.seconds > 0 }

        Section {
            HStack {
                Menu {
                    ForEach(state.training.visiblePrograms(for: state.features)) { item in
                        Button(item.name) { select(item) }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(program.name).font(.title2.bold())
                            Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                        }
                        Text("\(program.startDay.trainDateLabel) – \(program.trainEndDay.trainDateLabel) · \(program.weeks) weeks")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }.multilineTextAlignment(.leading)
                }.tint(.primary).accessibilityLabel("Choose program, \(program.name)")
                Spacer(minLength: 4)
                if !overview.targets.isEmpty {
                    Button { showingTargets = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "dumbbell.fill")
                            Text("By lift")
                        }.font(.subheadline.weight(.medium)).fixedSize().frame(minHeight: 44)
                    }.buttonStyle(.borderless)
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2))
        }

        Section {
            VStack(alignment: .leading, spacing: 14) {
                if hasStrengthBars || hasRunBars {
                    chart(overview.weeks, showStrength: hasStrengthBars, showRuns: hasRunBars)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "chart.bar.xaxis")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text("No sessions scheduled in \(program.name) yet.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                }
                if hasRunBars && overview.weeks.contains(where: { $0.untimed > 0 }) {
                    Text("Only runs with a full time target count toward minutes. A dash means no timed runs.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
        }
        .sheet(isPresented: $showingTargets) {
            TrainLiftTargets(overview: overview, library: state.training.strengthLibrary, week: week, open: openSlot)
        }

        if let current {
            Section {
                Button(action: openWeek) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Week \(week) · \(current.range)").font(.headline)
                            Text(volume(current)).font(.subheadline).foregroundStyle(.secondary)
                            if current.untimed > 0 {
                                Text("\(current.untimed) without a time target").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text("View week").font(.subheadline.weight(.medium)).foregroundStyle(.tint)
                    }.padding(.vertical, 3).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }

            if state.features.strength {
                let muscleReport = MuscleVolumeEngine.weeklyVolume(
                    calendar: state.training,
                    hevyWorkouts: state.hevyWorkouts,
                    hevyTemplates: state.hevyState.templatesByID,
                    fromDay: current.start,
                    throughDay: TrainWeek.shift(current.start, by: 6),
                    programID: program.id
                )
                let muscles = Array(Set(muscleReport.planned.map(\.muscle) + muscleReport.performed.map(\.muscle)))
                    .sorted { lhs, rhs in
                        let lVal = max(muscleReport.performed.first { $0.muscle == lhs }?.effectiveSets ?? 0,
                                       muscleReport.planned.first { $0.muscle == lhs }?.effectiveSets ?? 0)
                        let rVal = max(muscleReport.performed.first { $0.muscle == rhs }?.effectiveSets ?? 0,
                                       muscleReport.planned.first { $0.muscle == rhs }?.effectiveSets ?? 0)
                        return lVal == rVal ? lhs.rawValue < rhs.rawValue : lVal > rVal
                    }
                if !muscles.isEmpty {
                    let peak = max(1.0, muscles.map { m in
                        max(muscleReport.performed.first { $0.muscle == m }?.effectiveSets ?? 0,
                            muscleReport.planned.first { $0.muscle == m }?.effectiveSets ?? 0)
                    }.max() ?? 1.0)
                    Section {
                        ForEach(muscles) { muscle in
                            let done = muscleReport.performed.first { $0.muscle == muscle }?.effectiveSets ?? 0
                            let plan = muscleReport.planned.first { $0.muscle == muscle }?.effectiveSets ?? 0
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(muscle.displayName).font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text("\(done.formatted(.number.precision(.fractionLength(0...1)))) / \(plan.formatted(.number.precision(.fractionLength(0...1)))) sets")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.primary.opacity(0.08))
                                        if plan > 0 {
                                            Capsule()
                                                .fill(BulkheadPalette.marineBrass.opacity(0.32))
                                                .frame(width: max(4, geo.size.width * min(1, plan / peak)))
                                        }
                                        if done > 0 {
                                            Capsule()
                                                .fill(BulkheadPalette.gaugeEmerald)
                                                .frame(width: max(4, geo.size.width * min(1, done / peak)))
                                        }
                                    }
                                }
                                .frame(height: 6)
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        Text("Week \(week) Muscle Volume")
                    } footer: {
                        Text("Primary muscles count as 1 set; secondary muscles count as 0.5 sets. Warm-ups and skips are excluded.")
                    }
                }
            }
        }
    }

    private func volume(_ item: TrainProgramme.Week) -> String {
        if state.features.strength && state.features.running { return item.volume }
        if state.features.strength { return item.lifts == 1 ? "1 lift" : "\(item.lifts) lifts" }
        return item.runs == 1 ? "1 run" : "\(item.runs) runs"
    }

    private func values(_ item: TrainProgramme.Week) -> String {
        let runs = item.minutes == "—" ? "no timed runs" : "\(item.minutes) running minutes"
        return [state.features.strength ? "\(item.sets) working sets" : nil, state.features.running ? runs : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private func chart(_ weeks: [TrainProgramme.Week], showStrength: Bool, showRuns: Bool) -> some View {
        let maxSets = Double(max(1, weeks.map(\.sets).max() ?? 0))
        let maxTime = max(1, weeks.map(\.seconds).max() ?? 0)
        let sets = BulkheadPalette.marineBrass
        let run = BulkheadPalette.gaugeEmerald
        let band: CGFloat = 86
        let titleHeight: CGFloat = 28
        let rowsCount = (showStrength ? 1 : 0) + (showRuns ? 1 : 0)
        let totalHeight = CGFloat(rowsCount) * (band + titleHeight) + 34

        return GeometryReader { geo in
            let colWidth = max(minColumn, geo.size.width / CGFloat(max(1, weeks.count)))
            let barWidth = min(28, max(16, colWidth * 0.44))

            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(weeks) { item in
                            let selected = item.id == week
                            Button { focus(item.start) } label: {
                                VStack(spacing: 0) {
                                    if showStrength {
                                        bar(String(item.sets), value: Double(item.sets) / maxSets, color: sets, selected: selected, width: barWidth)
                                            .frame(height: band).padding(.top, titleHeight)
                                    }
                                    if showRuns {
                                        bar(item.minutes, value: item.seconds / maxTime, color: run, selected: selected, width: barWidth)
                                            .frame(height: band).padding(.top, titleHeight)
                                    }
                                    Text("W\(item.id)").font(.caption.weight(.semibold))
                                        .foregroundStyle(selected ? Color(uiColor: .systemBackground) : Color.secondary)
                                        .padding(.horizontal, 9).padding(.vertical, 5)
                                        .background(selected ? Color.primary : Color.clear, in: .capsule)
                                }
                                .frame(width: colWidth)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).id(item.id)
                            .accessibilityLabel("Week \(item.id), \(item.range)")
                            .accessibilityValue(values(item))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .frame(minWidth: geo.size.width)
                }
                .scrollIndicators(.hidden)
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: band) {
                        if showStrength { heading("Working sets", icon: "dumbbell.fill", color: sets).frame(height: titleHeight) }
                        if showRuns { heading("Running minutes", icon: "figure.run", color: run).frame(height: titleHeight) }
                    }.allowsHitTesting(false)
                }
                .onAppear { reader.scrollTo(week, anchor: .center) }
                .onChange(of: week) { _, index in reader.scrollTo(index, anchor: .center) }
            }
        }
        .frame(height: totalHeight)
    }

    private func heading(_ text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 22)
            Text(text).font(.subheadline.weight(.semibold))
        }
    }

    private func bar(_ label: String, value: Double, color: Color, selected: Bool, width: CGFloat) -> some View {
        VStack(spacing: 5) {
            Spacer(minLength: 0)
            Text(label).font(.caption.monospacedDigit().weight(selected ? .bold : .medium))
                .lineLimit(1).minimumScaleFactor(0.68).foregroundStyle(selected ? .primary : .secondary)
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(color.opacity(selected ? 1 : 0.42))
                .frame(width: width, height: max(3, 56 * value))
        }.padding(.bottom, 8)
    }
}

private struct TrainLiftTargets: View {
    let overview: TrainProgramme
    let library: StrengthLibrary
    let week: Int
    let open: (TrainingSlot) -> Void
    @State private var chosen: TrainProgramme.LiftID?
    @Environment(\.dismiss) private var dismiss

    private func title(_ row: TrainProgramme.Target) -> String {
        let e = row.exercise
        guard e.variantID != nil else { return "\(e.name) · \(row.slot.day.trainDateLabel) · \(row.slot.title) · #\(row.id.offset+1)" }
        let station = library.station(e.stationID)
        return [e.name, station.map { "\($0.gym) · \($0.name)" }, library.variant(e.variantID)?.kind == .bodyweight ? nil : e.unit, e.basis(library)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        let targets = overview.targets
        let initial = targets.first { $0.week == week && $0.exercise.variantID != nil }
            ?? targets.first { $0.exercise.variantID != nil } ?? targets.first
        let selected = chosen ?? initial?.key
        var seen = Set<TrainProgramme.LiftID>()
        let choices = targets.filter { seen.insert($0.key).inserted }
        return NavigationStack {
            List {
                Section {
                    Picker("Exercise", selection: Binding(get: { selected }, set: { chosen = $0 })) {
                        ForEach(choices, id: \.key) { row in Text(title(row)).tag(Optional(row.key)) }
                    }.pickerStyle(.navigationLink)
                }
                Section("Planned targets") {
                    ForEach(targets.filter { $0.key == selected }) { row in
                        Button {
                            dismiss()
                            open(row.slot)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(spacing: 2) {
                                    Text("W\(row.week)").font(.subheadline.bold())
                                    Text(row.slot.day.trainDateLabel).font(.caption)
                                }
                                .foregroundStyle(row.week == week ? BulkheadPalette.gaugeEmerald : Color.secondary)
                                .frame(minWidth: 54)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(row.exercise.compactTarget(library)).font(.subheadline.weight(.medium))
                                    Text(row.slot.title).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("By lift").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
