import SwiftData
import SwiftUI
import UserNotifications

#Preview {
    NavigationStack {
        RemindersSettingsView()
    }
    .modelContainer(previewContainer)
}

private struct ReminderTemplate: Identifiable {
    let id = UUID()
    let title: String
    let emoji: String
    let timeSeconds: Int
}

private let reminderTemplates: [ReminderTemplate] = [
    ReminderTemplate(title: "Log breakfast", emoji: "🥣", timeSeconds: 28800),
    ReminderTemplate(title: "Log lunch", emoji: "🥗", timeSeconds: 46800),
    ReminderTemplate(title: "Log dinner", emoji: "🍽️", timeSeconds: 68400),
    ReminderTemplate(title: "Log snack", emoji: "🍎", timeSeconds: 57600),
    ReminderTemplate(title: "Log water", emoji: "💧", timeSeconds: 54000),
]

struct RemindersSettingsView: View {
    @Query private var allLogs: [DailyLog]
    @Query private var goalsArray: [UserGoals]
    @Query private var reminderSchedules: [ReminderSchedule]
    @Environment(\.modelContext) private var context

    @State private var notifications = NutritionNotifications()

    private var goals: UserGoals? { goalsArray.first }
    private var todayLog: DailyLog? {
        allLogs.first { $0.dateString == Date().isoDateString }
    }
    private var sortedReminders: [ReminderSchedule] {
        reminderSchedules.sorted {
            if $0.timeSeconds == $1.timeSeconds {
                return $0.createdAt < $1.createdAt
            }
            return $0.timeSeconds < $1.timeSeconds
        }
    }
    private var todayTargets: DayTargets {
        guard let goals else { return .default }
        let log = todayLog
        let base = goals.targetsFor(date: .now)
        let carbAdjustment = log?.carbTargetAdjustment ?? 0
        let fatAdjustment = log?.fatTargetAdjustment ?? 0
        return DayTargets(
            protein: base.protein,
            carb: max(0.5, base.carb + carbAdjustment),
            fat: max(0.5, base.fat + fatAdjustment)
        )
    }
    private var enabledReminders: [ReminderSchedule] {
        sortedReminders.filter(\.isEnabled)
    }
    private var permissionLabel: String {
        switch notifications.permissionStatus {
        case .authorized: "Allowed"
        case .denied: "Off"
        case .notDetermined: "Not Set"
        }
    }
    private var activeSummary: String {
        "\(enabledReminders.count.formatted(.number))"
    }
    private var nextReminderSummary: String {
        guard let reminder = enabledReminders.first else { return "None" }
        return reminderTimeString(for: reminder)
    }

    var body: some View {
        List {
            Section("Notifications") {
                LabeledContent("Status", value: permissionLabel)
                LabeledContent("Active", value: activeSummary)
                LabeledContent("Next", value: nextReminderSummary)

                switch notifications.permissionStatus {
                case .notDetermined:
                    Button("Allow Notifications") {
                        Task { await requestPermissionAndSync() }
                    }
                case .denied:
                    Text("Enable notifications in Settings > Notifications > Ballast to deliver reminders.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                case .authorized:
                    EmptyView()
                }
            }

            Section {
                if sortedReminders.isEmpty {
                    Text("Add reminders for meals, snacks, protein, or anything else you want to track.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(sortedReminders) { reminder in
                        NavigationLink {
                            ReminderEditorView(
                                reminder: reminder,
                                log: todayLog,
                                targets: todayTargets,
                                onDuplicate: { duplicate(reminder) },
                                onDelete: { delete(reminder) },
                                onSync: { Task { await syncReminders() } }
                            )
                        } label: {
                            ReminderSummaryRow(
                                reminder: reminder,
                                log: todayLog,
                                targets: todayTargets
                            )
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: false) {
                            Button(reminder.isEnabled ? "Pause" : "Enable", systemImage: reminder.isEnabled ? "pause.fill" : "bell.fill") {
                                reminder.isEnabled.toggle()
                                Task { await syncReminders() }
                            }
                            .tint(reminder.isEnabled ? .orange : .green)
                        }
                        .swipeActions {
                            Button("Duplicate", systemImage: "plus.square.on.square") {
                                duplicate(reminder)
                            }
                            .tint(.blue)

                            Button("Delete", systemImage: "trash", role: .destructive) {
                                delete(reminder)
                            }
                        }
                    }
                    .onDelete(perform: deleteReminders)
                }
            } header: {
                Text("Your Reminders")
            } footer: {
                Text("Reminders repeat every day and update their preview based on today's progress.")
            }

            Section {
                ForEach(reminderTemplates) { template in
                    Button {
                        addReminder(from: template, enabled: notifications.permissionStatus == .authorized)
                    } label: {
                        HStack(spacing: 12) {
                            Text(template.emoji)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(template.title)
                                Text((Calendar.current.date(from: DateComponents(hour: template.timeSeconds / 3600, minute: (template.timeSeconds % 3600) / 60)) ?? .now).formatted(.dateTime.hour().minute()))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                }

                Button("Custom Reminder", systemImage: "plus") {
                    addReminder(
                        from: ReminderTemplate(title: "Log meal", emoji: "⏰", timeSeconds: 72000),
                        enabled: notifications.permissionStatus == .authorized
                    )
                }
            } header: {
                Text("Quick Add")
            }
        }
        .navigationTitle("Reminders")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Add", systemImage: "plus") {
                    ForEach(reminderTemplates) { template in
                        Button("\(template.emoji) \(template.title)") {
                            addReminder(from: template, enabled: notifications.permissionStatus == .authorized)
                        }
                    }
                    Button("⏰ Custom Reminder") {
                        addReminder(
                            from: ReminderTemplate(title: "Log meal", emoji: "⏰", timeSeconds: 72000),
                            enabled: notifications.permissionStatus == .authorized
                        )
                    }
                }
            }

            if !sortedReminders.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton()
                }
            }
        }
        .task {
            await notifications.refreshPermissionStatus()
        }
    }

    private func reminderTimeString(for reminder: ReminderSchedule) -> String {
        let date = Calendar.current.date(from: reminder.timeComponents) ?? .now
        return date.formatted(.dateTime.hour().minute())
    }

    private func addReminder(from template: ReminderTemplate, enabled: Bool) {
        let reminder = ReminderSchedule(
            title: template.title,
            emoji: template.emoji,
            timeSeconds: template.timeSeconds,
            isEnabled: enabled
        )
        context.insert(reminder)
        Task { await syncReminders() }
    }

    private func duplicate(_ reminder: ReminderSchedule) {
        let copy = ReminderSchedule(
            title: reminder.displayTitle,
            emoji: reminder.displayEmoji,
            timeSeconds: reminder.timeSeconds,
            isEnabled: reminder.isEnabled
        )
        context.insert(copy)
        Task { await syncReminders() }
    }

    private func delete(_ reminder: ReminderSchedule) {
        context.delete(reminder)
        Task { await syncReminders() }
    }

    private func deleteReminders(at offsets: IndexSet) {
        for index in offsets {
            context.delete(sortedReminders[index])
        }
        Task { await syncReminders() }
    }

    private func requestPermissionAndSync() async {
        await notifications.requestPermission()
        await syncReminders()
    }

    private func syncReminders() async {
        guard goals != nil else { return }

        if enabledReminders.isEmpty {
            await notifications.cancelReminderNotifications()
            return
        }

        await notifications.refreshPermissionStatus()
        if notifications.permissionStatus == .notDetermined {
            await notifications.requestPermission()
        }

        guard notifications.permissionStatus == .authorized else {
            await notifications.cancelReminderNotifications()
            return
        }

        await notifications.scheduleReminders(
            reminders: enabledReminders,
            log: todayLog,
            targets: todayTargets
        )
    }
}

private struct ReminderSummaryRow: View {
    let reminder: ReminderSchedule
    let log: DailyLog?
    let targets: DayTargets

    private var reminderDate: Date {
        Calendar.current.date(from: reminder.timeComponents) ?? .now
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text(reminder.displayEmoji)
                Text(reminder.displayTitle)
                Spacer()
                Text(reminderDate, format: .dateTime.hour().minute())
                    .foregroundStyle(.secondary)
            }

            Text(reminder.isEnabled ? NutritionNotifications.previewBody(for: reminder, log: log, targets: targets) : "Paused")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .opacity(reminder.isEnabled ? 1 : 0.7)
    }
}

private struct ReminderEditorView: View {
    @Environment(\.dismiss) private var dismiss

    @Bindable var reminder: ReminderSchedule
    let log: DailyLog?
    let targets: DayTargets
    let onDuplicate: () -> Void
    let onDelete: () -> Void
    let onSync: () -> Void
    @State private var showEmojiPicker = false

    private var timeBinding: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(from: reminder.timeComponents) ?? .now
            },
            set: { newValue in
                let components = Calendar.current.dateComponents([.hour, .minute], from: newValue)
                let hours = components.hour ?? 20
                let minutes = components.minute ?? 0
                reminder.timeSeconds = (hours * 3600) + (minutes * 60)
            }
        )
    }

    var body: some View {
        Form {
            Section("Schedule") {
                Toggle("Enabled", isOn: $reminder.isEnabled)
                    .onChange(of: reminder.isEnabled, initial: false) { _, _ in
                        onSync()
                    }

                DatePicker("Time", selection: timeBinding, displayedComponents: .hourAndMinute)
                    .onChange(of: reminder.timeSeconds, initial: false) { _, _ in
                        onSync()
                    }
            }

            Section("Details") {
                TextField("Reminder title", text: $reminder.title)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .onChange(of: reminder.title, initial: false) { _, _ in
                        onSync()
                    }

                Button {
                    showEmojiPicker = true
                } label: {
                    LabeledContent("Emoji") {
                        Text(reminder.displayEmoji)
                            .font(.title3)
                    }
                }
                .buttonStyle(.plain)
            }

            Section("Preview") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(NutritionNotifications.previewTitle(for: reminder))
                        .bold()
                    Text(NutritionNotifications.previewBody(for: reminder, log: log, targets: targets))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            Section {
                Button("Duplicate Reminder", systemImage: "plus.square.on.square") {
                    onDuplicate()
                }

                Button("Delete Reminder", systemImage: "trash", role: .destructive) {
                    onDelete()
                    dismiss()
                }
            }
        }
        .navigationTitle(reminder.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showEmojiPicker) {
            EmojiPickerSheet { selectedEmoji in
                reminder.emoji = selectedEmoji
                onSync()
            }
        }
    }
}
