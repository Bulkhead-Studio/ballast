// TrainView — Planned week, program overview, fitness load/PRs, and one-tap floating workout launch.
// INVARIANT: Programs anchor their weeks; empty programs never shadow populated active programs.
// WHY: Next planned workout is one bottom-right Play tap away while empty/ad-hoc workouts stay tucked in +.

import SwiftUI
import BulkheadUI
import BulkheadHealth

struct TrainView: View {
    @Bindable var state: BallastAppState
    @State private var path: [UUID] = []
    @State private var programID: UUID?
    @State private var overview = false
    @State private var userSelectedProgram = false
    @State private var undoRevision: Int?
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorScheme) private var scheme
    @AppStorage("ballast.lift.includeHealth") private var includeHealth = true
    @AppStorage("ballast.train.dismissedReceiptID") private var dismissedReceiptID = ""
    @State private var showUpdateToast = false
    @State private var selectedDay: String?
    @State private var newSlot: TrainingSlot?
    @State private var editingProgram: TrainingProgram?
    @State private var copying = false
    @State private var expandedWorkoutID: UUID?
    @State private var editingWorkoutSupplement: WorkoutDeltaRecord?
    @State private var startingQuick = false

    private var activeLiftEntry: TrainingEntry? { state.activeLiftEntry }

    private var nextPlannedEntry: TrainingEntry? {
        let currentDay = today
        let planned = state.training.entries.filter {
            $0.status == .planned && $0.lift == nil && enabled($0.slot)
        }.sorted {
            ($0.slot.day, $0.slot.time ?? "24:00", $0.slot.order, $0.slot.title, $0.id.uuidString) <
                ($1.slot.day, $1.slot.time ?? "24:00", $1.slot.order, $1.slot.title, $1.id.uuidString)
        }
        if let upcoming = planned.first(where: { $0.slot.day >= currentDay }) {
            return upcoming
        }
        return planned.last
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

    private var freshAcceptedReceipt: TrainingReceipt? {
        guard state.training.canUndo(for: state.features),
              let last = state.training.receipts.last,
              last.revision == state.training.revision,
              ["accepted", "revised"].contains(last.status),
              last.id.uuidString != dismissedReceiptID else { return nil }
        return last
    }

    private var latestRejectedReceipt: TrainingReceipt? {
        guard let last = state.training.receipts.last,
              last.status == "rejected",
              last.id.uuidString != dismissedReceiptID else { return nil }
        return last
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack(alignment: .bottomTrailing) {
                List {
                    Section {
                        Picker("Train view", selection: Binding(
                            get: { overview },
                            set: { nextOverview in
                                if nextOverview && program == nil { chooseDefaultProgram() }
                                overview = nextOverview
                            }
                        )) {
                            Text("Week").tag(false)
                            Text("Program").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        if !overview {
                            weekHeader.listRowBackground(Color.clear).listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        }
                    }

                    if !overview && (!state.ownsCalendar || (state.config.aiEnabled && (state.trainingReviewCount > 0 || state.trainingUnreadable > 0))) {
                        Section { TrainingReviewButton(state: state, prominent: true) }
                    }

                    if let rejected = latestRejectedReceipt {
                        Section {
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("MCP change was rejected").font(.subheadline.weight(.semibold))
                                    if let msg = rejected.message {
                                        Text(msg).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button("Dismiss", systemImage: "xmark") {
                                    dismissedReceiptID = rejected.id.uuidString
                                }
                                .labelStyle(.iconOnly)
                                .font(.caption)
                                .buttonStyle(.borderless)
                            }
                        }
                    }

                    if overview {
                        let resolvedProgram = program ?? Self.preferredProgram(
                            in: state.training.visiblePrograms(for: state.features),
                            entries: state.training.entries,
                            on: selectedDay ?? today
                        )
                        if let resolvedProgram {
                            TrainProgrammeView(
                                state: state,
                                program: resolvedProgram,
                                week: week.number ?? 1,
                                select: { programID = $0.id; userSelectedProgram = true; selectedDay = nil },
                                focus: { selectedDay = $0 },
                                openWeek: { overview = false },
                                openSlot: { slot in
                                    selectedDay = slot.day
                                    overview = false
                                    path.append(slot.id)
                                }
                            )
                        } else if state.ownsCalendar {
                            Section {
                                Button("New Program", systemImage: "calendar.badge.plus") { createProgram() }
                            } footer: { Text("Create a program to track weekly sets, running volume, and muscle balance.") }
                        }
                    } else {
                        if let hero = activeLiftEntry ?? nextPlannedEntry {
                            Section {
                                upNextHeroCard(hero)
                                    .listRowInsets(EdgeInsets())
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                            }
                        }
                        weekContents
                        fitnessMetricsSection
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
                .contentMargins(.bottom, 86, for: .scrollContent)

                VStack(alignment: .trailing, spacing: 10) {
                    if showUpdateToast, let receipt = freshAcceptedReceipt {
                        updateToast(receipt: receipt)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if state.ownsCalendar && activeLiftEntry == nil && (nextPlannedEntry != nil || state.features.strength) {
                        floatingPlayButton
                    }
                }
                .padding(.trailing, 18)
                .padding(.bottom, 16)
            }
            .confirmationDialog("Undo the last edit and update the Watch schedule?", isPresented: Binding(
                get: { undoRevision != nil }, set: { if !$0 { undoRevision = nil } }
            ), titleVisibility: .visible, presenting: undoRevision) { revision in
                Button("Undo Edit") {
                    Task {
                        do {
                            try await state.undoTraining(revision)
                            showUpdateToast = false
                        } catch {
                            state.trainingError = error.localizedDescription
                        }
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
                                    Button("Edit Program", systemImage: "pencil") { editingProgram = program }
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
        .task(id: freshAcceptedReceipt?.id) {
            guard let receipt = freshAcceptedReceipt else {
                withAnimation(.snappy) { showUpdateToast = false }
                return
            }
            withAnimation(.snappy) { showUpdateToast = true }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled && freshAcceptedReceipt?.id == receipt.id {
                dismissedReceiptID = receipt.id.uuidString
                withAnimation(.snappy) { showUpdateToast = false }
            }
        }
        .onChange(of: state.training.revision, initial: true) { _, _ in
            if !userSelectedProgram, selectedDay == nil {
                chooseDefaultProgram(onlyIfSingleOrPopulated: true)
            }
            if program == nil {
                programID = nil
                if overview { chooseDefaultProgram() }
            }
        }
        .onChange(of: state.trainingFocus) { _, _ in focusFromToday() }
    }

    // MARK: - Floating Bottom-Right Play FAB (#10)

    private var floatingPlayButton: some View {
        let target = nextPlannedEntry
        let pillFill = scheme == .dark ? Color(red: 0.07, green: 0.48, blue: 0.33) : Color(red: 0.04, green: 0.43, blue: 0.29)

        return Button {
            launchPrimaryWorkout(next: target)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: target?.slot.isStrength == false ? trainingIcon(for: target?.slot.activity ?? "running") : "play.fill")
                    .font(.headline.weight(.bold))
                Text(target != nil ? "Start" : "Start Lift")
                    .font(.headline.weight(.bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .frame(minHeight: 54)
            .background(pillFill, in: Capsule())
            .glassEffect(.regular.tint(pillFill.opacity(0.45)).interactive(), in: .capsule)
            .shadow(color: pillFill.opacity(0.34), radius: 12, x: 0, y: 5)
        }
        .buttonStyle(.plain)
        .disabled(startingQuick)
        .accessibilityLabel(target.map { "Start \($0.slot.title)" } ?? "Start Empty Lift")
        .contextMenu {
            if state.features.strength {
                Button("Start Empty Lift", systemImage: "dumbbell.fill") { startEmptyLift() }
            }
            if state.features.running {
                Button("Quick Run", systemImage: "figure.run") { startQuickCardio(activity: "running", title: "Open Run") }
                Button("Quick Cycling", systemImage: "bicycle") { startQuickCardio(activity: "cycling", title: "Open Ride") }
                Button("Quick Walk", systemImage: "figure.walk") { startQuickCardio(activity: "walking", title: "Open Walk") }
            }
        }
    }

    private func launchPrimaryWorkout(next: TrainingEntry?) {
        guard let next else {
            if state.features.strength { startEmptyLift() }
            return
        }
        if next.slot.isStrength {
            startPlannedLift(next)
        } else if state.isWatchAppAvailable && LiftHealthRecorder.supportedCardioActivity(from: next.slot.activity) != nil {
            startCardioOnWatch(entry: next, activity: next.slot.activity, indoor: next.slot.indoor, fallbackTitle: nil)
        } else {
            path.append(next.id)
        }
    }

    private func startCardioOnWatch(entry: TrainingEntry? = nil, activity: String, indoor: Bool, fallbackTitle: String? = nil) {
        guard !startingQuick else { return }
        startingQuick = true
        Task {
            defer { startingQuick = false }
            do {
                try await state.launchCardioOnWatch(
                    entry: entry,
                    activity: activity,
                    title: entry?.slot.title ?? fallbackTitle ?? "Workout",
                    indoor: indoor
                )
            } catch {
                if let entry {
                    path.append(entry.id)
                } else if let fallbackTitle {
                    addCardio(activity: activity, title: fallbackTitle)
                } else {
                    state.trainingError = error.localizedDescription
                }
            }
        }
    }

    private func startQuickCardio(activity: String, title: String) {
        if state.isWatchAppAvailable && LiftHealthRecorder.supportedCardioActivity(from: activity) != nil {
            startCardioOnWatch(entry: nil, activity: activity, indoor: false, fallbackTitle: title)
        } else {
            addCardio(activity: activity, title: title)
        }
    }

    private func startPlannedLift(_ entry: TrainingEntry) {
        guard !startingQuick else { return }
        startingQuick = true
        let revision = state.training.revision
        Task {
            defer { startingQuick = false }
            do {
                let id = try await LiftHealthRecorder.shared.start(
                    state: state,
                    plannedID: entry.id,
                    revision: revision,
                    health: includeHealth
                )
                state.openActiveLift(id)
            } catch {
                state.trainingError = error.localizedDescription
            }
        }
    }

    private func startEmptyLift() {
        guard !startingQuick else { return }
        startingQuick = true
        let revision = state.training.revision
        Task {
            defer { startingQuick = false }
            do {
                let id = try await LiftHealthRecorder.shared.start(
                    state: state,
                    plannedID: nil,
                    revision: revision,
                    health: includeHealth
                )
                programID = nil
                selectedDay = nil
                state.openActiveLift(id)
            } catch {
                state.trainingError = error.localizedDescription
            }
        }
    }

    // MARK: - Dismissible Program Updated Toast (#11)

    private func updateToast(receipt: TrainingReceipt) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(BallastInk.emerald(for: scheme))
            Text("Program updated")
                .font(.footnote.weight(.semibold))
            Button("Undo") { undoRevision = receipt.revision }
                .font(.footnote.weight(.bold))
                .foregroundStyle(BallastInk.emerald(for: scheme))
                .buttonStyle(.borderless)
            Button {
                dismissedReceiptID = receipt.id.uuidString
                withAnimation(.snappy) { showUpdateToast = false }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss update notice")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: Capsule())
    }

    // MARK: - Up Next Workout Hero Card

    private func upNextHeroCard(_ entry: TrainingEntry) -> some View {
        let slot = entry.slot
        let isActive = entry.lift?.active == true
        let exerciseCount = entry.lift?.orderedExercises.count ?? slot.exercises.count
        let setsCount = entry.lift?.rows.filter { $0.performance != nil }.count ?? slot.exercises.reduce(0) { $0 + $1.sets }
        let meta = slot.isStrength
            ? "\(exerciseCount) \(exerciseCount == 1 ? "exercise" : "exercises") · \(setsCount) \(setsCount == 1 ? "set" : "sets")"
            : slot.trainSummary

        return Button {
            if isActive {
                state.openActiveLift(entry.id)
            } else {
                path.append(entry.id)
            }
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill((slot.isStrength ? BulkheadPalette.marineBrass : BulkheadPalette.gaugeEmerald).opacity(0.16))
                        .frame(width: 48, height: 48)
                    Image(systemName: trainingIcon(for: slot.activity))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(slot.isStrength ? BulkheadPalette.marineBrass : BulkheadPalette.gaugeEmerald)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(isActive ? "IN PROGRESS" : (slot.day == today ? "TODAY'S WORKOUT" : "UP NEXT · \(slot.day.trainDateLabel.uppercased())"))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(isActive ? BulkheadPalette.gaugeEmerald : .secondary)
                    Text(slot.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(meta)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.caption.bold())
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .ballastCard(cornerRadius: 20, padding: 14)
    }

    // MARK: - Fitness Metrics Section (Training Load + Cardio PRs separated from Biology, #8)

    @ViewBuilder private var fitnessMetricsSection: some View {
        let acwr = state.trainACWR ?? state.cockpit?.strain.acwr ?? state.trendsReport?.latestACWR
        let prs = !state.trainPersonalRecords.isEmpty
            ? state.trainPersonalRecords
            : (state.cockpit?.personalRecords ?? state.trendsReport?.personalRecords ?? [])
        let weekRange = week.days
        let weekVolume = state.features.strength
            ? MuscleVolumeEngine.weeklyVolume(
                calendar: state.training,
                fromDay: weekRange.first ?? today,
                throughDay: weekRange.last ?? today,
                programID: program?.id
            )
            : nil
        let doneSets = weekVolume?.totalPerformedSets ?? 0
        let plannedSets = weekVolume?.totalPlannedSets ?? 0

        if acwr != nil || plannedSets > 0 || doneSets > 0 {
            Section("Training Load") {
                HStack(spacing: 12) {
                    if let acwr {
                        let progress = min(1.0, max(0.0, acwr.ratio / 2.0))
                        let color: Color = switch acwr.status {
                        case .sweetSpot: BallastInk.emerald(for: scheme)
                        case .taper, .calibrating: .blue
                        case .overreaching: BallastInk.amber(for: scheme)
                        case .spike: .red
                        }
                        NavigationLink {
                            List { TrainingLoadDetails(load: acwr) }
                                .navigationTitle("Training Load")
                                .navigationBarTitleDisplayMode(.inline)
                        } label: {
                            SemiCircularLoadGauge(
                                title: "Cardio",
                                statusLabel: acwr.status.displayLabel,
                                valueText: String(format: "%.2f×", acwr.ratio),
                                progress: progress,
                                optimalStart: 0.40,
                                optimalEnd: 0.65,
                                rangeMinLabel: "0",
                                rangeMaxLabel: "2.0",
                                optimalCaption: "Optimal: 0.8 – 1.3",
                                tint: color
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    if state.features.strength && (plannedSets > 0 || doneSets > 0) {
                        let denom = max(1, plannedSets)
                        let frac = min(1.0, Double(doneSets) / Double(denom))
                        Button {
                            overview = true
                            if program == nil { chooseDefaultProgram() }
                        } label: {
                            SemiCircularLoadGauge(
                                title: "Muscular",
                                statusLabel: doneSets >= plannedSets && plannedSets > 0 ? "Target Hit" : (doneSets > 0 ? "Building" : "Ready"),
                                valueText: "\(doneSets)",
                                progress: frac,
                                optimalStart: 0.65,
                                optimalEnd: 1.0,
                                rangeMinLabel: "0",
                                rangeMaxLabel: "\(max(doneSets, plannedSets))",
                                optimalCaption: plannedSets > 0 ? "Plan: \(plannedSets) sets" : "Working sets",
                                tint: BallastInk.amber(for: scheme)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }

        if !prs.isEmpty {
            Section("Cardio Personal Records") {
                ForEach(prs) { pr in
                    HStack {
                        Image(systemName: "trophy.fill")
                            .font(.subheadline)
                            .foregroundStyle(BulkheadPalette.marineBrass)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(recordCategoryTitle(pr.category))
                                .font(.subheadline.weight(.semibold))
                            Text("\(pr.activityType.capitalized) · \(pr.achievedAt.formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(formatPR(pr))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                    }
                }
            }
        }
    }

    private func recordCategoryTitle(_ raw: String) -> String {
        switch raw.lowercased() {
        case "fastest_5k_pace": return "Fastest 5K Pace"
        case "fastest_10k_pace": return "Fastest 10K Pace"
        case "highest_avg_power": return "Peak Running Power"
        case "longest_distance": return "Longest Distance"
        default: return raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private func formatPR(_ pr: CardioPersonalRecord) -> String {
        if pr.unit == "sec/km" {
            let total = Int(pr.value.rounded())
            return String(format: "%d:%02d/km", total / 60, total % 60)
        }
        return String(format: "%.1f %@", pr.value, pr.unit)
    }

    // MARK: - Smart Default Program Selection (#13 fix)

    /// Prefer an active program that actually has sessions over an empty placeholder program (e.g. "Test").
    nonisolated static func preferredProgram(
        in programs: [TrainingProgram],
        entries: [TrainingEntry],
        on day: String
    ) -> TrainingProgram? {
        guard !programs.isEmpty else { return nil }
        let counts = Dictionary(grouping: entries.filter { $0.status != .cancelled && $0.slot.programID != nil }, by: { $0.slot.programID! })
            .mapValues(\.count)
        let scored = programs.sorted { lhs, rhs in
            let lCount = counts[lhs.id, default: 0]
            let rCount = counts[rhs.id, default: 0]
            let lActive = lhs.startDay <= day && day <= lhs.trainEndDay
            let rActive = rhs.startDay <= day && day <= rhs.trainEndDay
            let lPopulatedActive = lActive && lCount > 0
            let rPopulatedActive = rActive && rCount > 0
            if lPopulatedActive != rPopulatedActive { return lPopulatedActive }
            if (lCount > 0) != (rCount > 0) { return lCount > 0 }
            if lActive != rActive { return lActive }
            if lCount != rCount { return lCount > rCount }
            return lhs.startDay > rhs.startDay
        }
        return scored.first
    }

    private func chooseDefaultProgram(onlyIfSingleOrPopulated: Bool = false) {
        let day = selectedDay ?? today
        let programs = state.training.visiblePrograms(for: state.features)
        guard let best = Self.preferredProgram(in: programs, entries: state.training.entries, on: day) else { return }
        if onlyIfSingleOrPopulated {
            let hasStandaloneThisWeek = state.training.entries.contains {
                $0.status != .cancelled && $0.slot.programID == nil && enabled($0.slot) && week.days.contains($0.slot.day)
            }
            if !hasStandaloneThisWeek {
                programID = best.id
            }
        } else {
            programID = best.id
        }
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
                Picker("Program", selection: Binding(
                    get: { programID },
                    set: { programID = $0; userSelectedProgram = true; selectedDay = nil }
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
            .accessibilityHint("Select a program or jump to a week")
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
        if state.features.strength { Button("New Strength Session", systemImage: "dumbbell.fill") { add(lift: true) } }
        if state.features.running { Button("New Run", systemImage: "figure.run") { add(lift: false) } }
        Button("New Program", systemImage: "calendar.badge.plus") { createProgram() }
        Divider()
        Menu("Start Empty Workout", systemImage: "play.circle") {
            if state.features.strength {
                Button("Strength Lift", systemImage: "dumbbell.fill") { startEmptyLift() }
            }
            if state.features.running {
                Button("Run", systemImage: "figure.run") { startQuickCardio(activity: "running", title: "Open Run") }
                Button("Cycling", systemImage: "bicycle") { startQuickCardio(activity: "cycling", title: "Open Ride") }
                Button("Walk", systemImage: "figure.walk") { startQuickCardio(activity: "walking", title: "Open Walk") }
                Button("Swim", systemImage: "figure.pool.swim") { startQuickCardio(activity: "swimming", title: "Open Swim") }
            }
        }
    }

    private func createProgram() {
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

    private func addCardio(activity: String, title: String) {
        newSlot = TrainingSlot(
            programID: nil, day: today, timeZone: TimeZone.current.identifier,
            title: title, activity: activity,
            goal: PlannedWorkoutStep(goalKind: .open)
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
