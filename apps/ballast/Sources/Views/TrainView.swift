// TrainView — One week of running and strength, plus recorded Apple Health workouts.
// INVARIANT: A programme anchors its own weeks. Unmanaged Watch workouts stay read-only.
// WHY: Calendar controls and the next session stay visible while editing lives one tap away.

import SwiftUI
import BulkheadUI
import BulkheadHealth

struct TrainView: View {
    @Bindable var state: BallastAppState
    @State private var path: [UUID] = []
    @State private var programID: UUID?
    @State private var selectedDay: String?
    @State private var newSlot: TrainingSlot?
    @State private var editingProgram: TrainingProgram?
    @State private var copying = false
    @State private var expandedWorkoutID: UUID?

    private var program: TrainingProgram? {
        state.training.programs.first { $0.id == programID }
    }

    private var today: String {
        BulkheadHealthCodec.dayString(from: .now, timeZone: program.flatMap { TimeZone(identifier: $0.timeZone) } ?? .current)
    }

    private var week: TrainWeek {
        let day = selectedDay ?? today
        guard let program else { return TrainWeek(day: day, program: nil) }
        return TrainWeek(day: min(max(program.startDay, day), program.trainEndDay), program: program)
    }

    private var visibleEntries: [TrainingEntry] {
        let days = Set(week.days)
        let filterID = program?.id
        return state.training.entries.filter {
            $0.status != .cancelled && days.contains($0.slot.day) && (filterID == nil || $0.slot.programID == filterID)
        }.sorted {
            ($0.slot.day, $0.slot.time ?? "24:00", $0.slot.order, $0.slot.title, $0.id.uuidString) <
                ($1.slot.day, $1.slot.time ?? "24:00", $1.slot.order, $1.slot.title, $1.id.uuidString)
        }
    }

    private var copyable: [TrainingSlot] {
        visibleEntries.filter { $0.status != .skipped }.map(\.slot)
    }

    private var maxCopies: Int {
        let remaining = copyable.compactMap { slot -> Int? in
            guard let block = state.training.programs.first(where: { $0.id == slot.programID }),
                  let index = TrainWeek(day: slot.day, program: block).number else { return nil }
            return block.weeks - index
        }.min() ?? 51
        return min(remaining, 512 / max(1, copyable.count))
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    weekHeader
                    if state.trainingReviewCount > 0 || !state.ownsCalendar { TrainingReviewButton(state: state) }
                }
                weekContents
                otherWatchWorkouts
                Section("Recent Workouts") {
                    if state.recentWorkouts.isEmpty {
                        Text("Workouts from Apple Health will appear here.").foregroundStyle(.secondary)
                    }
                    ForEach(state.recentWorkouts) { workout in
                        WorkoutRow(workout: workout, isExpanded: expandedWorkoutID == workout.id) {
                            expandedWorkoutID = expandedWorkoutID == workout.id ? nil : workout.id
                        }
                    }
                }
            }
            .navigationTitle("Train")
            .navigationDestination(for: UUID.self) { id in
                TrainSessionDetail(state: state, id: id, onSave: focus)
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu("Training Options", systemImage: "ellipsis") {
                        TrainingReviewButton(state: state)
                        if state.ownsCalendar {
                            if let program {
                                Button("Edit Programme", systemImage: "pencil") { editingProgram = program }
                            }
                            if !copyable.isEmpty && maxCopies > 0 {
                                Button("Copy Week", systemImage: "doc.on.doc") { copying = true }
                            }
                            watchAccess
                        }
                    }
                    if state.ownsCalendar { Menu("Add", systemImage: "plus") { addActions } }
                }
            }
            .refreshable { await state.refreshTraining() }
            .sheet(item: $newSlot) { slot in
                TrainSessionEditor(state: state, slot: slot, isNew: true, onSave: focus)
            }
            .sheet(item: $editingProgram) { block in
                TrainProgramEditor(state: state, program: block) { saved in
                    programID = saved.id
                    selectedDay = saved.startDay
                }
            }
            .sheet(isPresented: $copying) {
                TrainCopyEditor(state: state, slots: copyable, limit: maxCopies) {
                    selectedDay = TrainWeek.shift(week.days[0], by: 7)
                }
            }
            .alert("Training", isPresented: Binding(
                get: { state.trainingError != nil }, set: { if !$0 { state.trainingError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: { Text(state.trainingError ?? "") }
        }
        .onAppear { focusFromToday() }
        .onChange(of: state.trainingFocus) { _, _ in focusFromToday() }
    }

    private func focusFromToday() {
        guard let slot = state.trainingFocus else { return }
        path = []
        programID = slot.programID
        selectedDay = slot.day
        state.trainingFocus = nil
    }

    private func focus(_ slot: TrainingSlot) {
        selectedDay = slot.day
        if programID != nil { programID = slot.programID }
    }

    private var weekHeader: some View {
        let visible = week
        return HStack(spacing: 4) {
            Button("Previous Week", systemImage: "chevron.left") {
                selectedDay = TrainWeek.shift(visible.days[0], by: -7)
            }
            .disabled(visible.number == 1)
            .labelStyle(.iconOnly)
            .frame(minWidth: 44, minHeight: 44)
            Spacer(minLength: 0)
            Menu {
                Button("This Week", systemImage: "calendar") { selectedDay = nil }
                Picker("Programme", selection: Binding(
                    get: { programID },
                    set: { programID = $0; selectedDay = nil }
                )) {
                    Text("All Sessions").tag(UUID?.none)
                    ForEach(state.training.programs) { block in
                        Text(block.name).tag(Optional(block.id))
                    }
                }
                if let program {
                    Menu("Go to Week", systemImage: "calendar.badge.clock") {
                        ForEach(0..<program.weeks, id: \.self) { index in
                            Button("Week \(index + 1)") { selectedDay = TrainWeek.shift(program.startDay, by: index * 7) }
                        }
                    }
                }
            } label: {
                VStack(spacing: 4) {
                    HStack(spacing: 5) {
                        Text(program?.name ?? "All Sessions").font(.headline)
                        Image(systemName: "chevron.down").font(.caption.bold())
                    }
                    let range = visible.days[0].trainDateLabel + " – " + visible.days[6].trainDateLabel
                    let prefix = visible.number.map { "Week \($0) of \(program?.weeks ?? 1) · " } ?? ""
                    Text(prefix + range).font(.caption).foregroundStyle(Color(uiColor: .secondaryLabel))
                }
                .multilineTextAlignment(.center)
                .foregroundStyle(.primary)
            }
            .tint(.primary)
            .accessibilityHint("Select a programme or jump to a week")
            Spacer(minLength: 0)
            Button("Next Week", systemImage: "chevron.right") {
                selectedDay = TrainWeek.shift(visible.days[0], by: 7)
            }
            .disabled(program != nil && visible.number == program?.weeks)
            .labelStyle(.iconOnly)
            .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder private var weekContents: some View {
        let groups = Dictionary(grouping: visibleEntries, by: { $0.slot.day })
        if groups.isEmpty {
            Section {
                if state.ownsCalendar {
                    Menu("Add to This Week", systemImage: "plus.circle") { addActions }
                } else {
                    Text("No sessions this week").foregroundStyle(.secondary)
                }
                if let next = state.training.entries.filter({
                    $0.status == .planned && $0.slot.day > week.days[6] && (program == nil || $0.slot.programID == programID)
                }).min(by: { $0.slot.day < $1.slot.day }) {
                    Button("Next session · \(next.slot.day.trainDateLabel)") { selectedDay = next.slot.day }
                }
            }
        }
        ForEach(groups.keys.sorted(), id: \.self) { day in
            Section(day == today ? "Today" : day.trainWeekdayLabel) {
                ForEach(groups[day] ?? []) { entry in
                    NavigationLink(value: entry.id) { sessionLabel(entry) }
                }
            }
        }
    }

    private func sessionLabel(_ entry: TrainingEntry) -> some View {
        let slot = entry.slot
        let cue = [slot.time, slot.trainSummary, entry.trainStatus].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 12) {
            Image(systemName: trainingIcon(for: slot.activity))
                .font(.title3).frame(width: 27)
                .foregroundStyle(slot.isStrength ? BulkheadPalette.marineBrass : BulkheadPalette.gaugeEmerald)
            VStack(alignment: .leading, spacing: 3) {
                Text(slot.title).font(.subheadline.weight(.semibold))
                Text(cue).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if entry.pinned {
                Spacer(minLength: 0)
                Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary)
                    .accessibilityLabel("Pinned")
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var otherWatchWorkouts: some View {
        let others = state.scheduledWatchPlans.filter { !state.training.manages($0) }
        if !others.isEmpty {
            Section {
                DisclosureGroup("Other Watch Workouts (\(others.count))") {
                    ForEach(Array(others.enumerated()), id: \.offset) { _, plan in
                        Label {
                            VStack(alignment: .leading) {
                                Text(plan.displayName)
                                if let date = plan.scheduledDate {
                                    Text(date, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } icon: {
                            Image(systemName: plan.isComplete ? "checkmark.circle" : trainingIcon(for: plan.activityType))
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var addActions: some View {
        Button("New Run", systemImage: "figure.run") { add(lift: false) }
        Button("New Strength Session", systemImage: "dumbbell.fill") { add(lift: true) }
        Button("New Programme", systemImage: "calendar.badge.plus") {
            editingProgram = TrainingProgram(name: "", startDay: defaultDay, weeks: 8)
        }
    }

    private var defaultDay: String { week.days.contains(today) ? today : week.days[0] }

    private func add(lift: Bool) {
        newSlot = TrainingSlot(
            programID: program?.id, day: defaultDay, timeZone: program?.timeZone ?? TimeZone.current.identifier,
            title: lift ? "Strength" : "Run", activity: lift ? "strength_training" : "running",
            goal: lift ? nil : PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 1800)
        )
    }

    @ViewBuilder private var watchAccess: some View {
        switch state.watchAuthState {
        case .notDetermined:
            Button("Connect Apple Watch", systemImage: "applewatch") {
                Task { await state.authorizeWorkoutKit() }
            }
        case .denied: Text("Apple Watch access denied")
        case .restricted: Text("Apple Watch access restricted")
        case .unsupported: Text("Watch scheduling unavailable")
        case .authorized:
            Button("Sync Watch Schedule", systemImage: "arrow.clockwise") {
                Task { await state.refreshTraining() }
            }
        }
    }
}

extension TrainingProgram {
    var trainEndDay: String { TrainWeek.shift(startDay, by: weeks * 7 - 1) }
}

extension String {
    var trainDateLabel: String {
        TrainWeek.date(self).formatted(Date.FormatStyle(calendar: TrainWeek.calendar, timeZone: .gmt).month(.abbreviated).day())
    }

    var trainWeekdayLabel: String {
        TrainWeek.date(self).formatted(Date.FormatStyle(calendar: TrainWeek.calendar, timeZone: .gmt).weekday(.wide).day().month())
    }
}
