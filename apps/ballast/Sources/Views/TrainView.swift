// TrainView — Day-filtered training plan, Program view, Training Load gauges, and 1-tap Hevy / Apple Watch handoffs.
// INVARIANT: Programs anchor their weeks; empty programs never shadow populated active programs; Workout History lives
// on its dedicated clock-icon screen so Train stays calm, scannable, and free of floating overlays.
// WHY: Tapping any day focuses immediately on that day's 1–2 sessions with direct Hevy & WorkoutKit handoffs.

import SwiftUI
import WorkoutKit
import BulkheadUI
import BulkheadHealth

struct TrainView: View {
    enum Destination: Hashable {
        case session(UUID)
        case history
    }

    @Bindable var state: BallastAppState
    @State private var path: [Destination] = []
    @State private var programID: UUID?
    @State private var overview = false
    @State private var userSelectedProgram = false
    @State private var undoRevision: Int?
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorScheme) private var scheme
    @AppStorage("ballast.train.dismissedReceiptID") private var dismissedReceiptID = ""
    @State private var showUpdateToast = false
    @State private var selectedDay: String?
    @State private var selectedPRWorkout: WorkoutHistoryView.HistoryItem?
    @State private var prLookupTask: Task<Void, Never>?
    @State private var newSlot: TrainingSlot?
    @State private var editingProgram: TrainingProgram?
    @State private var copying = false

    private var hasOptions: Bool {
        !state.ownsCalendar || state.config.aiEnabled || program != nil || (!copyable.isEmpty && maxCopies > 0)
    }

    private func enabled(_ slot: TrainingSlot) -> Bool {
        state.features.allows(slot)
    }

    private var program: TrainingProgram? {
        state.training.visiblePrograms(for: state.features).first { $0.id == programID }
    }

    private var today: String {
        BulkheadHealthCodec.dayString(from: .now, timeZone: program.flatMap { TimeZone(identifier: $0.timeZone) } ?? .current)
    }

    private var activeDay: String {
        selectedDay ?? today
    }

    private var week: TrainWeek {
        let day = activeDay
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

    private var focusedDayKey: String {
        let current = activeDay
        return week.days.contains(current) ? current : (week.days.contains(today) ? today : week.days[0])
    }

    private var selectedDayEntries: [TrainingEntry] {
        visibleEntries.filter { $0.slot.day == focusedDayKey }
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
            ZStack(alignment: .bottom) {
                Group {
                    if overview {
                        programOverviewContent
                    } else {
                        planContent
                    }
                }

                if showUpdateToast, let receipt = freshAcceptedReceipt {
                    updateToast(receipt: receipt)
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .background(BallastTheme.canvas(for: scheme))
            .navigationTitle("Train")
            .navigationDestination(for: Destination.self) { dest in
                switch dest {
                case .session(let id):
                    TrainSessionDetail(state: state, id: id, onSave: focus)
                case .history:
                    WorkoutHistoryView(state: state)
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Workout History", systemImage: "clock.arrow.circlepath") {
                        path.append(.history)
                    }
                    .accessibilityLabel("Workout History")

                    if state.ownsCalendar || hasOptions {
                        Menu("Add", systemImage: "plus") {
                            if state.ownsCalendar { addActions }
                            if hasOptions {
                                Divider()
                                if !state.ownsCalendar || state.config.aiEnabled {
                                    TrainingReviewButton(state: state)
                                }
                                if state.ownsCalendar {
                                    if let program {
                                        Button("Edit Program", systemImage: "pencil") { editingProgram = program }
                                    }
                                    if !copyable.isEmpty && maxCopies > 0 {
                                        Button("Copy Week", systemImage: "doc.on.doc") { copying = true }
                                    }
                                }
                            }
                        }
                        .accessibilityIdentifier("train.addMenu")
                    }

                    Button("Settings", systemImage: "gearshape") { state.openSettings() }
                }
            }
            .confirmationDialog("Undo the last calendar edit?", isPresented: Binding(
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
            .sheet(item: $selectedPRWorkout) { item in
                WorkoutHistoryDetailSheet(state: state, item: item) {}
            }
            .onDisappear { prLookupTask?.cancel() }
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

    // MARK: - Segmented Mode Switch

    private var modePicker: some View {
        Picker("Train view", selection: Binding(
            get: { overview },
            set: { nextOverview in
                if nextOverview && program == nil { chooseDefaultProgram() }
                overview = nextOverview
            }
        )) {
            Text("Plan").tag(false)
            Text("Program").tag(true)
        }
        .pickerStyle(.segmented)
    }

    // MARK: - Plan Canvas (Day-Filtered, Zero Floating Chrome)

    private var planContent: some View {
        ScrollView {
            VStack(spacing: 16) {
                modePicker

                weekHeader

                dayStrip

                if !state.ownsCalendar || (state.config.aiEnabled && (state.trainingReviewCount > 0 || state.trainingUnreadable > 0)) {
                    TrainingReviewButton(state: state, prominent: true)
                        .ballastCard(cornerRadius: 18, padding: 14)
                }

                if let rejected = latestRejectedReceipt {
                    rejectedReceiptBanner(rejected)
                }

                selectedDaySection

                if state.features.strength && !state.isHevyConnected {
                    hevyConnectBanner
                }

                fitnessMetricsSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .background(BallastTheme.canvas(for: scheme))
        .refreshable {
            await state.refreshTraining()
            if state.isHevyConnected {
                await state.syncHevyNow(syncRoutines: true, syncWorkouts: true)
            }
        }
    }

    // MARK: - Program Overview (Preserves Existing Rich Programme Matrix)

    private var programOverviewContent: some View {
        List {
            Section {
                modePicker
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            let resolvedProgram = program ?? Self.preferredProgram(
                in: state.training.visiblePrograms(for: state.features),
                entries: state.training.entries,
                on: activeDay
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
                        path.append(.session(slot.id))
                    }
                )
            } else if state.ownsCalendar {
                Section {
                    Button("New Program", systemImage: "calendar.badge.plus") { createProgram() }
                } footer: {
                    Text("Create a program to track weekly sets, running volume, and muscle balance.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(BallastTheme.canvas(for: scheme))
        .refreshable { await state.refreshTraining() }
    }

    // MARK: - Interactive 7-Day Selector Strip

    private var dayStrip: some View {
        let visible = week.days
        let groups = Dictionary(grouping: visibleEntries, by: { $0.slot.day })
        let focused = focusedDayKey
        let current = today

        return HStack(spacing: 6) {
            ForEach(visible, id: \.self) { key in
                dayPill(
                    key: key,
                    sessions: groups[key] ?? [],
                    isSelected: key == focused,
                    isToday: key == current
                )
            }
        }
    }

    private func dayPill(key: String, sessions: [TrainingEntry], isSelected: Bool, isToday: Bool) -> some View {
        let date = TrainWeek.date(key)
        let seafoam = BallastTheme.seafoam(for: scheme)
        let brass = BallastTheme.brass(for: scheme)
        let primary = sessions.first { $0.status == .planned } ?? sessions.first

        return Button {
            withAnimation(.snappy(duration: 0.2)) {
                selectedDay = key
            }
        } label: {
            VStack(spacing: 5) {
                Text(date, format: Date.FormatStyle(calendar: TrainWeek.calendar, timeZone: .gmt).weekday(.narrow))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isSelected ? .white.opacity(0.88) : .secondary)

                Text(date, format: Date.FormatStyle(calendar: TrainWeek.calendar, timeZone: .gmt).day())
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? .white : .primary)

                Group {
                    if let workout = primary {
                        if workout.status == .completed {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(isSelected ? .white : seafoam)
                        } else {
                            Circle()
                                .fill(isSelected ? Color.white : (workout.slot.isStrength ? brass : seafoam))
                                .frame(width: 6, height: 6)
                        }
                    } else {
                        Circle()
                            .fill(Color.clear)
                            .frame(width: 6, height: 6)
                    }
                }
                .frame(height: 10)
            }
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(
                isSelected ? seafoam : BallastTheme.card(for: scheme),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.clear : (isToday ? seafoam.opacity(0.8) : BallastTheme.hairline(for: scheme)),
                        lineWidth: isToday && !isSelected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(key.trainWeekdayLabel)
        .accessibilityValue(sessions.isEmpty ? "Rest day" : "\(sessions.count) \(sessions.count == 1 ? "session" : "sessions")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Focused Day Sessions (Zero Redundancy)

    private var selectedDaySection: some View {
        let dayKey = focusedDayKey
        let daySessions = selectedDayEntries
        let heading = dayKey == today ? "Today · \(dayKey.trainDateLabel)" : dayKey.trainWeekdayLabel

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(heading)
                    .font(.headline.weight(.bold))
                Spacer()
                if dayKey != today {
                    Button("Jump to Today") {
                        withAnimation(.snappy(duration: 0.2)) { selectedDay = today }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(BallastTheme.seafoam(for: scheme))
                }
            }
            .padding(.horizontal, 2)

            if daySessions.isEmpty {
                restDayCard(after: dayKey)
            } else {
                ForEach(daySessions) { entry in
                    sessionCard(entry)
                }
            }
        }
    }

    private func sessionCard(_ entry: TrainingEntry) -> some View {
        let slot = entry.slot
        let accent = slot.isStrength ? BallastTheme.brass(for: scheme) : BallastTheme.seafoam(for: scheme)
        let seafoam = BallastTheme.seafoam(for: scheme)
        let mergedExercises = slot.isStrength ? MergedStrengthExercise.group(slot.exercises) : []
        let totalSets = mergedExercises.reduce(0) { $0 + $1.totalWorkingSets }
        let linkedHevy = slot.isStrength
            ? (state.hevyWorkout(forSessionID: entry.id) ?? entry.workoutID.flatMap { state.hevyWorkout(forHealthID: $0) })
            : nil
        let hevyURL = slot.isStrength ? state.hevyRoutineURL(for: slot.id) : nil
        let watchPlan = !slot.isStrength ? state.workoutPlan(for: slot) : nil
        let isOnWatch = !slot.isStrength && state.scheduledWatchPlans.contains { $0.id == entry.id }
        let withinHevyHorizon = slot.day >= today && slot.day <= TrainWeek.shift(today, by: 7)
        let meta = sessionMeta(
            slot: slot,
            mergedCount: mergedExercises.count,
            totalSets: totalSets,
            linkedHevy: linkedHevy,
            hasHevyURL: hevyURL != nil,
            isOnWatch: isOnWatch
        )

        return VStack(alignment: .leading, spacing: 12) {
            Button {
                path.append(.session(entry.id))
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Image(systemName: trainingIcon(for: slot.activity))
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(accent)
                            .frame(width: 44, height: 44)
                            .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 13, style: .continuous))

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(slot.title)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                if entry.status == .completed || linkedHevy != nil {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(seafoam)
                                }
                            }

                            Text(meta)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        Image(systemName: "chevron.right")
                            .font(.caption.bold())
                            .foregroundStyle(.tertiary)
                    }

                    // Compact inline preview of first 3 exercises (tappable with the card body)
                    if slot.isStrength && !mergedExercises.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(mergedExercises.prefix(3)) { group in
                                HStack {
                                    Text(group.name)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    Text("\(group.totalWorkingSets) sets")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if mergedExercises.count > 3 {
                                Text("+\(mergedExercises.count - 3) more exercises")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 10)
                        .background(BallastTheme.well(for: scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if entry.status == .planned {
                HStack(spacing: 10) {
                    if slot.isStrength {
                        if let hevyURL {
                            Link(destination: hevyURL) {
                                Label("Open in Hevy", systemImage: "arrow.up.right")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(seafoam, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                        } else if state.isHevyConnected && withinHevyHorizon {
                            Button {
                                Task { await state.syncHevyNow(syncRoutines: true, syncWorkouts: false) }
                            } label: {
                                Label(state.isHevySyncing ? "Syncing Hevy…" : "Push to Hevy", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(seafoam, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(state.isHevySyncing)
                        } else {
                            Button {
                                path.append(.session(entry.id))
                            } label: {
                                Label("View Prescription", systemImage: "list.bullet.clipboard")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(BallastTheme.well(for: scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    } else if let watchPlan {
                        WorkoutPreviewButton(plan: watchPlan) {
                            Label(isOnWatch ? "Preview Watch Workout" : "Send to Apple Watch", systemImage: "applewatch")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .background(seafoam, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .ballastCard(cornerRadius: 20, padding: 15)
    }

    private func sessionMeta(
        slot: TrainingSlot,
        mergedCount: Int,
        totalSets: Int,
        linkedHevy: HevyWorkoutRecord?,
        hasHevyURL: Bool,
        isOnWatch: Bool
    ) -> String {
        if let linkedHevy {
            return "\(linkedHevy.workingSetCount) sets · \(Int(linkedHevy.totalTonnageKg.rounded())) kg · Logged in Hevy"
        }
        if slot.isStrength {
            let exLabel = mergedCount == 1 ? "1 exercise" : "\(mergedCount) exercises"
            let statusSuffix = hasHevyURL ? " · Hevy Ready" : ""
            return "\(exLabel) · \(totalSets) sets\(statusSuffix)"
        }
        let watchSuffix = isOnWatch ? " · On Watch" : ""
        return "\(slot.trainSummary)\(watchSuffix)"
    }

    private func restDayCard(after dayKey: String) -> some View {
        let filterID = program?.id
        let nextUpcoming = state.training.entries.filter {
            $0.status == .planned && enabled($0.slot) && $0.slot.day > dayKey && (filterID == nil || $0.slot.programID == filterID)
        }.min {
            ($0.slot.day, $0.slot.order) < ($1.slot.day, $1.slot.order)
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "leaf.fill")
                    .font(.title3)
                    .foregroundStyle(BallastTheme.seafoam(for: scheme))
                    .frame(width: 40, height: 40)
                    .background(BallastTheme.seafoam(for: scheme).opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rest Day")
                        .font(.headline)
                    Text("No sessions scheduled for \(dayKey.trainDateLabel).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 10) {
                if let nextUpcoming {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            selectedDay = nextUpcoming.slot.day
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text("Up next · \(nextUpcoming.slot.day.trainDateLabel)")
                                .font(.caption.weight(.semibold))
                            Image(systemName: "arrow.right")
                                .font(.caption2.bold())
                        }
                        .foregroundStyle(BallastTheme.seafoam(for: scheme))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(BallastTheme.seafoam(for: scheme).opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if state.ownsCalendar {
                    Menu {
                        if state.features.strength {
                            Button("Add Strength Session", systemImage: "dumbbell.fill") { add(lift: true, day: dayKey) }
                        }
                        if state.features.running {
                            Button("Add Run", systemImage: "figure.run") { add(lift: false, day: dayKey) }
                        }
                    } label: {
                        Label("Add", systemImage: "plus")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(BallastTheme.well(for: scheme), in: Capsule())
                    }
                }
            }
        }
        .ballastCard(cornerRadius: 20, padding: 15)
    }

    private var hevyConnectBanner: some View {
        Button {
            state.openSettings()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "dumbbell.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(BallastTheme.brass(for: scheme))
                    .frame(width: 36, height: 36)
                    .background(BallastTheme.brass(for: scheme).opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect Hevy")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                    Text("Auto-sync routines to your Ballast folder and pull logged sets.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.bold())
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
            .ballastCard(cornerRadius: 18, padding: 14)
        }
        .buttonStyle(.plain)
    }

    private func rejectedReceiptBanner(_ rejected: TrainingReceipt) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(BallastTheme.coral(for: scheme))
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
        .ballastCard(cornerRadius: 16, padding: 12)
    }

    // MARK: - Dismissible Program Updated Toast

    private func updateToast(receipt: TrainingReceipt) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(BallastTheme.seafoam(for: scheme))
            Text("Program updated")
                .font(.footnote.weight(.semibold))
            Button("Undo") { undoRevision = receipt.revision }
                .font(.footnote.weight(.bold))
                .foregroundStyle(BallastTheme.seafoam(for: scheme))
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

    // MARK: - Training Load & Cardio PRs

    @ViewBuilder private var fitnessMetricsSection: some View {
        let acwr = state.trainACWR ?? state.cockpit?.strain.acwr ?? state.trendsReport?.latestACWR
        let prs = !state.trainPersonalRecords.isEmpty
            ? state.trainPersonalRecords
            : (state.cockpit?.personalRecords ?? state.trendsReport?.personalRecords ?? [])
        let weekRange = week.days
        let weekVolume = state.features.strength
            ? MuscleVolumeEngine.weeklyVolume(
                calendar: state.training,
                hevyWorkouts: state.hevyWorkouts,
                hevyTemplates: state.hevyState.templatesByID,
                fromDay: weekRange.first ?? today,
                throughDay: weekRange.last ?? today,
                programID: program?.id
            )
            : nil
        let doneSets = weekVolume?.totalPerformedSets ?? 0
        let plannedSets = weekVolume?.totalPlannedSets ?? 0

        if acwr != nil || plannedSets > 0 || doneSets > 0 {
            VStack(alignment: .leading, spacing: 10) {
                Text("Training Load")
                    .font(.headline.weight(.bold))
                    .padding(.horizontal, 2)

                HStack(spacing: 12) {
                    if let acwr {
                        let progress = min(1.0, max(0.0, acwr.ratio / 2.0))
                        let color: Color = switch acwr.status {
                        case .sweetSpot: BallastTheme.seafoam(for: scheme)
                        case .taper, .calibrating: BallastTheme.steelBlue(for: scheme)
                        case .overreaching: BallastTheme.brass(for: scheme)
                        case .spike: BallastTheme.coral(for: scheme)
                        }
                        NavigationLink {
                            TrainingLoadDetailView(load: acwr, points: state.trendsReport?.points ?? [])
                                .task {
                                    if state.trendsReport == nil && state.features.recovery {
                                        await state.reloadTrends(days: 30)
                                    }
                                }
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
                                tint: BallastTheme.brass(for: scheme)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }

        if !prs.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Cardio Personal Records")
                    .font(.headline.weight(.bold))
                    .padding(.horizontal, 2)

                VStack(spacing: 12) {
                    ForEach(prs) { pr in
                        Button {
                            openPRWorkout(pr)
                        } label: {
                            HStack {
                                Image(systemName: "trophy.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(BallastTheme.brass(for: scheme))
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(recordCategoryTitle(pr.category))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("\(pr.activityType.capitalized) · \(pr.achievedAt.formatted(date: .abbreviated, time: .omitted))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(formatPR(pr))
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.primary)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .ballastCard(cornerRadius: 18, padding: 14)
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

    private func openPRWorkout(_ pr: CardioPersonalRecord) {
        prLookupTask?.cancel()
        prLookupTask = Task {
            guard let hw = await state.loadHealthWorkout(matchingID: pr.workoutID), !Task.isCancelled else { return }
            let sup = state.workoutSupplements[hw.externalUUID]
            let title = sup?.title ?? hw.brandName ?? WorkoutActivityCatalog.descriptor(for: hw.activityType).displayName
            selectedPRWorkout = WorkoutHistoryView.HistoryItem(
                id: "hk-\(hw.externalUUID.uuidString)",
                start: hw.start,
                end: hw.end,
                durationSeconds: hw.durationSeconds,
                title: title,
                activityType: hw.activityType,
                isStrength: WorkoutActivityCatalog.isStrength(hw.activityType),
                healthWorkout: hw,
                hevyWorkout: state.hevyWorkout(forHealthID: hw.externalUUID),
                legacyLift: nil,
                supplement: sup
            )
        }
    }

    // MARK: - Smart Default Program Selection

    /// Prefer an active program that actually has sessions over an empty placeholder program.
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
        let day = activeDay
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
            .frame(minWidth: 40, minHeight: 40)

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
                VStack(spacing: 2) {
                    HStack(spacing: 5) {
                        Text(program?.name ?? "All Sessions").font(.subheadline.weight(.bold))
                        Image(systemName: "chevron.down").font(.caption2.bold())
                    }
                    let range = visible.days[0].trainDateLabel + " – " + visible.days[6].trainDateLabel
                    let prefix = visible.number.map { "Week \($0) of \(program?.weeks ?? 1) · " } ?? ""
                    Text(prefix + range).font(.caption).foregroundStyle(.secondary)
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
            .frame(minWidth: 40, minHeight: 40)
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder private var addActions: some View {
        if state.features.strength { Button("New Strength Session", systemImage: "dumbbell.fill") { add(lift: true) } }
        if state.features.running { Button("New Run", systemImage: "figure.run") { add(lift: false) } }
        Button("New Program", systemImage: "calendar.badge.plus") { createProgram() }
    }

    private func createProgram() {
        editingProgram = TrainingProgram(name: "", startDay: defaultDay, weeks: 8)
    }

    private var defaultDay: String { week.days.contains(focusedDayKey) ? focusedDayKey : (week.days.contains(today) ? today : week.days[0]) }

    private func add(lift: Bool, day: String? = nil) {
        newSlot = TrainingSlot(
            programID: program?.id, day: day ?? defaultDay, timeZone: program?.timeZone ?? TimeZone.current.identifier,
            title: lift ? "Strength" : "Run", activity: lift ? "strength_training" : "running",
            goal: lift ? nil : PlannedWorkoutStep(goalKind: .timeSeconds, goalValue: 1800)
        )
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
