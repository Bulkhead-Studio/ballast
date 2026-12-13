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
    @State private var overview = false
    @State private var initialScopeChosen = false
    @State private var undoRevision: Int?
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var selectedDay: String?
    @State private var newSlot: TrainingSlot?
    @State private var editingProgram: TrainingProgram?
    @State private var copying = false
    @State private var expandedWorkoutID: UUID?
    @State private var editingWorkoutSupplement: WorkoutDeltaRecord?
    @State private var liveSlot: TrainingSlot?
    @State private var presentedExecution: UUID?

    private var restorable: TrainingEntry? {
        guard state.features.strength, state.ownsCalendar, state.selectedTab == .train else { return nil }
        return state.training.entries.first { $0.lift?.active == true && $0.lift?.owner == .phone }
    }

    private var hasOptions: Bool {
        !state.ownsCalendar || state.config.aiEnabled || program != nil || state.features.running ||
            (!copyable.isEmpty && maxCopies > 0)
    }

    private func enabled(_ slot: TrainingSlot) -> Bool {
        state.features.allows(slot)
    }

    private var recent: [WorkoutDeltaRecord] {
        state.recentWorkouts.filter(state.features.includes)
    }

    private var program: TrainingProgram? {
        state.training.visiblePrograms(for: state.features).first { $0.id == programID }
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
            $0.status != .cancelled && enabled($0.slot) && days.contains($0.slot.day) && (filterID == nil || $0.slot.programID == filterID)
        }.sorted {
            ($0.slot.day, $0.slot.time ?? "24:00", $0.slot.order, $0.slot.title, $0.id.uuidString) <
                ($1.slot.day, $1.slot.time ?? "24:00", $1.slot.order, $1.slot.title, $1.id.uuidString)
        }
    }

    private var copyable: [TrainingSlot] {
        visibleEntries.filter { $0.status != .skipped && (!$0.slot.isStrength || !$0.slot.exercises.isEmpty) }.map(\.slot)
    }

    private var maxCopies: Int {
        let remaining = copyable.compactMap { slot -> Int? in
            guard let block = state.training.visiblePrograms(for: state.features).first(where: { $0.id == slot.programID }),
                  let index = TrainWeek(day: slot.day, program: block).number else { return nil }
            return block.weeks - index
        }.min() ?? 51
        return min(remaining, 512 / max(1, copyable.count))
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if state.ownsCalendar && state.features.strength && !overview {
                    Section {
                        if let active = state.training.entries.first(where: { $0.lift?.active == true }) {
                            if active.lift?.owner == .phone {
                                Button("Resume · \(active.slot.title)", systemImage: "play.fill") { liveSlot = active.slot }
                            } else {
                                NavigationLink(value: active.id) { Label("On Watch · \(active.slot.title)", systemImage: "applewatch") }
                            }
                        } else {
                            LiftStartButton(state: state, plannedID: nil) { id in
                                programID = nil
                                selectedDay = nil
                                liveSlot = state.training.entries.first(where: { $0.id == id })?.slot
                            }
                        }
                    }
                }
                Section {
                    Picker("Train view", selection: $overview) {
                        Text("Week").tag(false)
                        Text("Programme").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .onChange(of: overview) { _, showing in
                        if showing && program == nil { chooseDefaultProgramme() }
                    }
                    if !overview {
                        weekHeader.listRowBackground(Color.clear).listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    }
                }
                if !overview && (!state.ownsCalendar || (state.config.aiEnabled && (state.trainingReviewCount > 0 || state.trainingUnreadable > 0))) {
                    Section { TrainingReviewButton(state: state, prominent: true) }
                } else if state.training.canUndo(for: state.features) && state.training.receipts.last.map({
                    $0.revision == state.training.revision && ["accepted", "revised"].contains($0.status)
                }) == true {
                    Section {
                        HStack {
                            Label("Programme updated", systemImage: "checkmark.circle.fill")
                            Spacer()
                            Button("Undo") { undoRevision = state.training.revision }.buttonStyle(.borderless)
                        }
                    }
                }
                if overview {
                    if let program {
                        TrainProgrammeView(state: state, program: program, week: week.number ?? 1,
                                           select: { programID = $0.id; selectedDay = nil },
                                           focus: { selectedDay = $0 }, openWeek: { overview = false },
                                           openSlot: { slot in
                                               selectedDay = slot.day
                                               overview = false
                                               path.append(slot.id)
                                           })
                    } else if state.ownsCalendar {
                        Section {
                            Button("New Programme", systemImage: "calendar.badge.plus") { createProgramme() }
                        } footer: { Text("Create a programme to compare training weeks.") }
                    }
                } else {
                    weekContents
                    if state.inAppAgentEnabled, state.lastReview != nil {
                        Section {
                            Button("Latest workout review", systemImage: "text.bubble") { state.sheet = .brief }
                        }
                    }
                    if state.features.running { otherWatchWorkouts }
                    Section("Recent Workouts") {
                        if recent.isEmpty {
                            Text("Workouts from Apple Health will appear here.").foregroundStyle(.secondary)
                        }
                        ForEach(recent) { workout in
                            let linkedEntry = state.training.entries.first {
                                $0.workoutID == workout.externalUUID || $0.lift?.id == workout.externalUUID
                            }
                            let muscles = linkedEntry?.lift.map {
                                MuscleVolumeEngine.workoutVolume(lift: $0, library: state.training.strengthLibrary)
                            } ?? []
                            WorkoutRow(
                                workout: workout,
                                supplement: state.workoutSupplements[workout.externalUUID],
                                muscleVolume: muscles,
                                isExpanded: expandedWorkoutID == workout.id,
                                onToggle: {
                                    expandedWorkoutID = expandedWorkoutID == workout.id ? nil : workout.id
                                },
                                onEditNotes: {
                                    editingWorkoutSupplement = workout
                                }
                            )
                        }
                    }
                }
            }
            .listSectionSpacing(14)
            .confirmationDialog("Undo the last edit and update the Watch schedule?", isPresented: Binding(
                get: { undoRevision != nil }, set: { if !$0 { undoRevision = nil } }
            ), titleVisibility: .visible, presenting: undoRevision) { revision in
                Button("Undo Edit") {
                    Task {
                        do { try await state.undoTraining(revision) }
                        catch { state.trainingError = error.localizedDescription }
                    }
                }
            }
            .navigationTitle("Train")
            .navigationDestination(for: UUID.self) { id in
                TrainSessionDetail(state: state, id: id, onSave: focus)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Settings", systemImage: "gearshape") { state.openSettings() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if hasOptions {
                        Menu("Training Options", systemImage: "ellipsis") {
                            if !state.ownsCalendar || state.config.aiEnabled { TrainingReviewButton(state: state) }
                            if state.ownsCalendar {
                                if let program {
                                    Button("Edit Programme", systemImage: "pencil") { editingProgram = program }
                                }
                                if !copyable.isEmpty && maxCopies > 0 {
                                    Button("Copy Week", systemImage: "doc.on.doc") { copying = true }
                                }
                                if state.features.running { watchAccess }
                            }
                        }
                    }
                    if state.ownsCalendar { Menu("Add", systemImage: "plus") { addActions } }
                }
            }
            .refreshable { await state.refreshTraining() }
            .sheet(item: $liveSlot) { slot in
                LiftLogger(state: state, sessionID: slot.id)
            }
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
            .sheet(item: $editingWorkoutSupplement) { workout in
                WorkoutSupplementEditor(
                    workout: workout,
                    existing: state.workoutSupplements[workout.externalUUID]
                ) { supplement in
                    try await state.saveWorkoutSupplement(supplement)
                }
            }
            .alert("Training", isPresented: Binding(
                get: { state.trainingError != nil }, set: { if !$0 { state.trainingError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: { Text(state.trainingError ?? "") }
        }
        .onAppear { focusFromToday() }
        .onChange(of: restorable?.lift?.id, initial: true) { _, execution in
            guard let execution, execution != presentedExecution, let entry = restorable else { return }
            presentedExecution = execution
            // A normal start presents its own sheet. Only auto-open on recovery.
            guard path.isEmpty, liveSlot == nil, !LiftHealthRecorder.shared.starting else { return }
            liveSlot = entry.slot
        }
        .onChange(of: state.training.visiblePrograms(for: state.features), initial: true) { _, programs in
            if !initialScopeChosen && !programs.isEmpty {
                initialScopeChosen = true
                if programID == nil, selectedDay == nil, programs.count == 1, let only = programs.first,
                   only.startDay <= today, today <= only.trainEndDay,
                   state.training.entries.allSatisfy({ $0.slot.programID == only.id || $0.status == .cancelled }) {
                    programID = only.id
                }
            }
            if program == nil {
                programID = nil
                if overview { chooseDefaultProgramme() }
            }
        }
        .onChange(of: state.trainingFocus) { _, _ in focusFromToday() }
    }

    private func chooseDefaultProgramme() {
        let day = selectedDay ?? today
        let programs = state.training.visiblePrograms(for: state.features)
        programID = (programs.first { $0.startDay <= day && day <= $0.trainEndDay } ?? programs.first)?.id
    }

    private func focusFromToday() {
        guard let slot = state.trainingFocus else { return }
        path = []
        overview = false
        programID = slot.programID
        selectedDay = slot.day
        state.trainingFocus = nil
    }

    private func focus(_ slot: TrainingSlot) {
        overview = false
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
                    ForEach(state.training.visiblePrograms(for: state.features)) { block in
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
        let visible = week.days
        let entries = visibleEntries
        let groups = Dictionary(grouping: entries, by: { $0.slot.day })
        let current = today
        Section {
            HStack(spacing: 4) {
                ForEach(visible, id: \.self) { key in
                    dayMenu(key, sessions: groups[key] ?? [], current: current == key)
                }
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            ForEach(entries) { entry in
                NavigationLink(value: entry.id) { sessionLabel(entry) }
            }
            if entries.isEmpty {
                if state.ownsCalendar {
                    Menu("Add to This Week", systemImage: "plus.circle") { addActions }
                } else {
                    Text("No sessions this week").foregroundStyle(.secondary)
                }
                let chosen = program?.id
                if let next = state.training.entries.filter({
                    $0.status == .planned && enabled($0.slot) && $0.slot.day > visible[6] &&
                        (chosen == nil || $0.slot.programID == chosen)
                }).min(by: { $0.slot.day < $1.slot.day }) {
                    Button("Next session · \(next.slot.day.trainDateLabel)") { selectedDay = next.slot.day }
                }
            }
        }
    }

    private func dayMenu(_ key: String, sessions: [TrainingEntry], current: Bool) -> some View {
        let date = TrainWeek.date(key)
        let workout = sessions.first { $0.status == .planned } ?? sessions.first
        return Menu {
            ForEach(sessions) { entry in
                Button(entry.slot.title, systemImage: trainingIcon(for: entry.slot.activity)) { path.append(entry.id) }
            }
            if state.ownsCalendar {
                if state.features.strength { Button("New Strength Session", systemImage: "dumbbell") { add(lift: true, day: key) } }
                if state.features.running { Button("New Run", systemImage: "figure.run") { add(lift: false, day: key) } }
            }
        } label: {
            VStack(spacing: 6) {
                Text(date, format: Date.FormatStyle(calendar: TrainWeek.calendar, timeZone: .gmt).weekday(.narrow))
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(date, format: Date.FormatStyle(calendar: TrainWeek.calendar, timeZone: .gmt).day())
                    .font(.system(.headline, design: .rounded)).monospacedDigit()
                Group {
                    if let workout {
                        Image(systemName: workout.status == .completed ? "checkmark.circle.fill" :
                                (workout.status == .skipped ? "forward.end.fill" : trainingIcon(for: workout.slot.activity)))
                            .foregroundStyle(workout.slot.isStrength && workout.status != .completed
                                ? BulkheadPalette.marineBrass : BulkheadPalette.gaugeEmerald)
                    } else {
                        Image(systemName: "minus").foregroundStyle(.tertiary)
                    }
                }
                .font(.caption.bold()).frame(height: 16)
            }
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .frame(maxWidth: .infinity).padding(.vertical, 9)
            .background(current ? BulkheadPalette.gaugeEmerald.opacity(0.17) : Color(uiColor: .secondarySystemGroupedBackground),
                        in: .capsule)
            .overlay { if current { Capsule().strokeBorder(BulkheadPalette.gaugeEmerald.opacity(0.8)) } }
        }
        .tint(.primary)
        .buttonStyle(.borderless)
        .accessibilityLabel(key.trainWeekdayLabel)
        .accessibilityValue(sessions.isEmpty ? "Rest" : "\(sessions.count) sessions")
    }

    private func dayLabel(_ day: String) -> some View {
        Text(TrainWeek.date(day), format: Date.FormatStyle(calendar: TrainWeek.calendar, timeZone: .gmt).weekday(.abbreviated).day())
            .font(.footnote.weight(day == today ? .bold : .medium))
            .foregroundStyle(day == today ? BulkheadPalette.gaugeEmerald : Color.secondary)
            .frame(width: textSize.isAccessibilitySize ? nil : 58, alignment: .leading)
            .accessibilityLabel(day == today ? "Today" : day.trainWeekdayLabel)
    }

    private func sessionLabel(_ entry: TrainingEntry) -> some View {
        let slot = entry.slot
        let detail = [slot.time, entry.status == .completed ? nil : entry.trainStatus].compactMap { $0 }.joined(separator: " · ")
        let sets = entry.lift?.rows.filter { $0.performance != nil }.count ?? slot.exercises.reduce(0) { $0 + $1.sets }
        let summary = slot.isStrength ? "\(sets) \(sets == 1 ? "set" : "sets")" : slot.trainSummary
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            dayLabel(slot.day)
            Image(systemName: trainingIcon(for: slot.activity))
                .font(.body.weight(.medium)).frame(width: 25)
                .foregroundStyle(slot.isStrength ? BulkheadPalette.marineBrass : BulkheadPalette.gaugeEmerald)
            VStack(alignment: .leading, spacing: 3) {
                Text(slot.title).font(.body.weight(.medium))
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
            Text(summary).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            if entry.status == .completed {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(BulkheadPalette.gaugeEmerald).accessibilityLabel("Completed")
            } else if entry.pinned {
                Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Pinned")
            }
        }.padding(.vertical, 5)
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
        if state.features.running { Button("New Run", systemImage: "figure.run") { add(lift: false) } }
        if state.features.strength { Button("New Strength Session", systemImage: "dumbbell.fill") { add(lift: true) } }
        Button("New Programme", systemImage: "calendar.badge.plus") { createProgramme() }
    }

    private func createProgramme() {
        editingProgram = TrainingProgram(name: "", startDay: defaultDay, weeks: 8)
    }

    private var defaultDay: String { week.days.contains(today) ? today : week.days[0] }

    private func add(lift: Bool, day: String? = nil) {
        newSlot = TrainingSlot(
            programID: program?.id, day: day ?? defaultDay, timeZone: program?.timeZone ?? TimeZone.current.identifier,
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
