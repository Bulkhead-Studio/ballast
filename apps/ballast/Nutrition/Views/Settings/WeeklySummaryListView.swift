import SwiftData
import SwiftUI

struct WeeklySummaryListView: View {
    @Environment(\.modelContext) private var context
    @Environment(HealthKitService.self) private var healthKit

    @Query(sort: \WeeklySummary.weekStartDate, order: .reverse) private var summaries: [WeeklySummary]
    @Query private var allLogs: [DailyLog]
    @Query private var goalsArray: [UserGoals]

    var body: some View {
        List {
            if summaries.isEmpty {
                Text("No summaries yet. Check back after your first full week.")
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
            } else {
                ForEach(summaries) { summary in
                    NavigationLink {
                        WeeklySummaryView(summary: summary)
                    } label: {
                        summaryRow(summary)
                    }
                }
            }
        }
        .navigationTitle("Weekly Summaries")
        .task {
            await healthKit.syncWeightHistory()
            generateIfNeeded()
        }
    }

    private func summaryRow(_ summary: WeeklySummary) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(weekLabel(summary))
                    .font(.subheadline.weight(.medium))
                Text("\(summary.averageCalories) kcal avg")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(String(repeating: "★", count: summary.starRating))
                    .foregroundStyle(.orange)
                Text("\(Int(summary.adherenceScore * 100))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func weekLabel(_ summary: WeeklySummary) -> String {
        guard let start = Date.fromISODateString(summary.weekStartDate) else { return summary.weekStartDate }
        let end = Calendar.current.date(byAdding: .day, value: 6, to: start) ?? start
        return "\(start.formatted(.dateTime.month(.abbreviated).day())) – \(end.formatted(.dateTime.month(.abbreviated).day()))"
    }

    private func generateIfNeeded() {
        guard WeeklySummaryService.needsGeneration(existing: summaries),
              let goals = goalsArray.first,
              let weekStart = WeeklySummaryService.lastCompletedWeekStart() else { return }

        let summary = WeeklySummaryService.generateSummary(
            for: weekStart,
            logs: allLogs,
            goals: goals,
            weights: healthKit.weightSamples
        )
        context.insert(summary)
    }
}
