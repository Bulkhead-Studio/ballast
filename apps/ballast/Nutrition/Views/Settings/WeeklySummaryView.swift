import BulkheadUI
import SwiftUI

struct WeeklySummaryView: View {
    let summary: WeeklySummary

    @State private var showShareSheet = false
    @State private var shareImage: UIImage?

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                adherenceHeader
                dayBreakdownTable
                averagesSection
                weightTrendSection
                shareButton
            }
            .padding(.vertical)
        }
        .navigationTitle(weekRangeTitle)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showShareSheet) {
            if let image = shareImage {
                ShareLink(
                    item: Image(uiImage: image),
                    preview: SharePreview("Nutrition Weekly Summary", image: Image(uiImage: image))
                )
            }
        }
    }

    private var adherenceHeader: some View {
        VStack(spacing: 8) {
            Text(starsString)
                .font(.title)

            Text("\(Int(summary.adherenceScore * 100))%")
                .font(.system(size: 60, weight: .bold, design: .rounded))
                .foregroundStyle(adherenceColor)
                .contentTransition(.numericText())

            Text("Adherence")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Text("\(summary.averageCalories) kcal avg/day")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
    }

    private var dayBreakdownTable: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Day").frame(width: 80, alignment: .leading)
                Text("P").frame(maxWidth: .infinity)
                Text("C").frame(maxWidth: .infinity)
                Text("F").frame(maxWidth: .infinity)
                Text("kcal").frame(width: 60, alignment: .trailing)
                Text("").frame(width: 24)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal)
            .padding(.bottom, 4)

            Divider()

            ForEach(summary.days, id: \.dateString) { day in
                dayRow(day)
                Divider()
            }
        }
        .padding(.horizontal)
    }

    private func dayRow(_ day: DailySummarySnapshot) -> some View {
        HStack {
            Text(shortDate(day.dateString))
                .font(.subheadline)
                .frame(width: 80, alignment: .leading)

            macroCell(day.proteinPoints, met: day.metProtein, color: PointCategory.protein.color)
            macroCell(day.carbPoints, met: day.metCarb, color: PointCategory.carb.color)
            macroCell(day.fatPoints, met: day.metFat, color: PointCategory.fat.color)

            Text(Int(day.estimatedCalories).formatted())
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 60, alignment: .trailing)

            Image(systemName: day.metAllTargets ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(day.metAllTargets ? BulkheadPalette.gaugeEmerald : BulkheadPalette.marineBrass)
                .frame(width: 24)
        }
        .padding(.vertical, 8)
        .padding(.horizontal)
    }

    private func macroCell(_ value: Double, met: Bool, color: Color) -> some View {
        Text(value.pointString)
            .font(.subheadline)
            .foregroundStyle(met ? color : .secondary)
            .frame(maxWidth: .infinity)
    }

    private var averagesSection: some View {
        let days = summary.days
        let avgP = days.isEmpty ? 0 : days.map(\.proteinPoints).reduce(0, +) / Double(days.count)
        let avgC = days.isEmpty ? 0 : days.map(\.carbPoints).reduce(0, +) / Double(days.count)
        let avgF = days.isEmpty ? 0 : days.map(\.fatPoints).reduce(0, +) / Double(days.count)

        return VStack(alignment: .leading, spacing: 8) {
            Text("Weekly Averages")
                .font(.headline)
                .padding(.horizontal)

            HStack {
                avgCell("P", value: avgP, color: PointCategory.protein.color)
                avgCell("C", value: avgC, color: PointCategory.carb.color)
                avgCell("F", value: avgF, color: PointCategory.fat.color)
            }
            .padding(.horizontal)
        }
    }

    private func avgCell(_ letter: String, value: Double, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(value.formatted(.number.precision(.fractionLength(1))))
                .font(.title3.bold())
                .foregroundStyle(color)
            Text(letter)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(color.opacity(0.08))
        .clipShape(.rect(cornerRadius: 12))
    }

    @ViewBuilder
    private var weightTrendSection: some View {
        if let start = summary.weightStartKg, let end = summary.weightEndKg {
            HStack {
                VStack(spacing: 2) {
                    Text("\(start.formatted(.number.precision(.fractionLength(1)))) kg")
                        .font(.headline)
                    Text("Start").font(.caption).foregroundStyle(.secondary)
                }
                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)
                VStack(spacing: 2) {
                    Text("\(end.formatted(.number.precision(.fractionLength(1)))) kg")
                        .font(.headline)
                    Text("End").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let delta = summary.weightTrendDeltaKg {
                    VStack(spacing: 2) {
                        let sign = delta >= 0 ? "+" : ""
                        Text("\(sign)\(delta.formatted(.number.precision(.fractionLength(1)))) kg")
                            .font(.headline)
                            .foregroundStyle(delta <= 0 ? BulkheadPalette.gaugeEmerald : .red)
                        Text("Trend").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding()
            .background(Color(.secondarySystemBackground))
            .clipShape(.rect(cornerRadius: 14))
            .padding(.horizontal)
        }
    }

    private var shareButton: some View {
        Button {
            generateShareImage()
        } label: {
            Label("Share as Image", systemImage: "square.and.arrow.up")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(.glassProminent)
        .tint(BulkheadPalette.gaugeEmerald)
        .padding(.horizontal)
    }

    private func generateShareImage() {
        let renderer = ImageRenderer(content: SummaryShareCard(summary: summary))
        renderer.scale = 3
        renderer.proposedSize = .init(width: 360, height: 640)
        shareImage = renderer.uiImage
        showShareSheet = true
    }

    private var weekRangeTitle: String {
        guard let start = Date.fromISODateString(summary.weekStartDate) else { return summary.weekStartDate }
        let end = Calendar.current.date(byAdding: .day, value: 6, to: start) ?? start
        return "\(start.formatted(.dateTime.month(.abbreviated).day())) – \(end.formatted(.dateTime.month(.abbreviated).day()))"
    }

    private var starsString: String {
        String(repeating: "★", count: summary.starRating) +
        String(repeating: "☆", count: 5 - summary.starRating)
    }

    private var adherenceColor: Color {
        switch summary.adherenceScore {
        case 0.9...: BulkheadPalette.gaugeEmerald
        case 0.6...: BulkheadPalette.marineBrass
        default: .red
        }
    }

    private func shortDate(_ dateString: String) -> String {
        guard let date = Date.fromISODateString(dateString) else { return dateString }
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
}

struct SummaryShareCard: View {
    let summary: WeeklySummary

    var body: some View {
        VStack(spacing: 16) {
            Text("Nutrition · Weekly Summary")
                .font(.headline)
                .foregroundStyle(.secondary)

            Text("\(Int(summary.adherenceScore * 100))%")
                .font(.system(size: 72, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)

            Text(String(repeating: "★", count: summary.starRating))
                .font(.title)

            Text("\(summary.averageCalories) kcal avg/day")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(40)
        .background(Color(.systemBackground))
    }
}
