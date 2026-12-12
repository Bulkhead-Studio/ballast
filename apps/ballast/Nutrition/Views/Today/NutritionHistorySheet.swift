import SwiftData
import SwiftUI
import WidgetKit

struct NutritionHistorySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(HealthKitService.self) private var healthKit
    @Query private var allLogs: [DailyLog]
    @Query private var goalsArray: [UserGoals]

    @State private var selectedDateString: String
    @State private var showDatePicker = false

    init(initialDateString: String = Date().isoDateString) {
        _selectedDateString = State(initialValue: initialDateString)
    }

    private var selectedLog: DailyLog? {
        allLogs.first { $0.dateString == selectedDateString }
    }

    private var availableDateStrings: [String] {
        Array(Set(allLogs.map(\.dateString) + [Date().isoDateString])).sorted().reversed()
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Button {
                        showDatePicker = true
                    } label: {
                        HStack(spacing: 6) {
                            Text(formattedDate)
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    if let log = selectedLog {
                        Text("\(Int(log.estimatedCalories.rounded())) kcal · \(log.entries.count) items")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)

                if let selectedLog, !selectedLog.entries.isEmpty {
                    DailyLogListView(
                        entries: selectedLog.entries,
                        onDelete: { entry in
                            deleteEntry(entry, from: selectedLog)
                        },
                        onUpdate: {
                            recalculateAndSync(selectedLog)
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else {
                    ContentUnavailableView(
                        "No entries for this day",
                        systemImage: "list.bullet.rectangle",
                        description: Text("Pick another date or tap P, C, or F on Today.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 48)
                    .padding(.horizontal, 20)
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showDatePicker) {
                DatePickerSheet(
                    selectedDateString: $selectedDateString,
                    availableDateStrings: availableDateStrings
                )
                .presentationDetents([.medium])
            }
        }
    }

    private var formattedDate: String {
        guard let date = Date.fromISODateString(selectedDateString) else { return selectedDateString }
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    private func deleteEntry(_ entry: PointEntry, from log: DailyLog) {
        log.entries.removeAll { $0.id == entry.id }
        context.delete(entry)
        recalculateAndSync(log)
    }

    private func recalculateAndSync(_ log: DailyLog) {
        log.recalculateTotals()
        healthKit.scheduleNutritionWrite(log: log)

        try? NutritionRuntime.syncWidget(in: context)
    }
}
