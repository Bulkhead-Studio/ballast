// DailyDetailSheet — One focused view of the same daily snapshot used by Today.
// INVARIANT: Scores, warnings and baselines come from BulkheadHealth without recomputing them.
// WHY: A quiet summary must never make the underlying observations harder to inspect.

import SwiftUI
import BulkheadHealth
import BulkheadUI

struct DailyDetailSheet: View {
    let detail: DailyDetail
    let cockpit: BallastCockpitSnapshot
    let explanation: RecoveryExplanation?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                switch detail {
                case .recovery: recovery
                case .strain: strain
                case .sleep: sleep
                case .vitals: vitals
                case .dayLog: log
                }
            }
            .navigationTitle(detail.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder private var recovery: some View {
        Section {
            RecoveryHorizon(recovery: cockpit.recovery, interactive: false)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 6, trailing: 0))
                .allowsHitTesting(false)
        }
        Section("Overnight readings") {
            if let recovery = cockpit.recovery {
                if let metric = recovery.hrvMetricUsed {
                    LabeledContent("Heart rate variability", value: metric.uppercased())
                }
                LabeledContent("Confidence", value: recovery.confidence.rawValue.capitalized)
            }
            LabeledContent("Baseline", value: "\(cockpit.baselineDaysUsed) days")
            if let references = cockpit.vitalsBaselines, references.contains(where: { $0.withheldCount > 0 }) {
                DisclosureGroup("Readings held out") {
                    ForEach(references.filter { $0.withheldCount > 0 }) { reference in
                        LabeledContent(metricName(reference.metric),
                                       value: "\(reference.withheldCount) of \(reference.sampleCount + reference.withheldCount)")
                    }
                    Text("Pending and temporary changes stay in your history and alerts.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if cockpit.recovery == nil {
                Text("Waiting for overnight readings.")
            }
        }
        let drivers = explanation?.drivers ?? cockpit.recovery?.drivers ?? []
        if !drivers.isEmpty {
            Section("What changed") {
                ForEach(drivers) { driver in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(metricName(driver.metric)).font(.headline)
                            Spacer()
                            Text(String(format: "%+.1f pts", driver.impactPoints))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(driver.impactPoints < 0 ? Color.orange : BulkheadPalette.gaugeEmerald)
                        }
                        Text(driver.summary).font(.subheadline).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
            }
        }
    }

    @ViewBuilder private var strain: some View {
        let strain = cockpit.strain
        let energy = cockpit.energyBank
        Section("Strain") {
            LabeledContent("Cardio", value: String(format: "%.1f / 21 (%d/100)", strain.whoopScale, strain.score))
            LabeledContent("Target", value: String(format: "%.1f–%.1f / 21", strain.targetRange.minWhoopScale, strain.targetRange.maxWhoopScale))
            Text(strain.targetRange.guidance).font(.subheadline)
        }
        Section("Energy Bank") {
            LabeledContent(cockpit.recovery == nil && cockpit.sleep == nil ? "Estimated start" : "Morning", value: "\(energy.morningStartLevel)%")
            LabeledContent("Strain", value: "−\(energy.strainDrain)")
            LabeledContent("Stress", value: "−\(energy.stressDrain)")
            LabeledContent("Remaining", value: "\(energy.currentLevel)%")
        }
        if let load = strain.acwr {
            TrainingLoadDetails(load: load)
        }
    }

    @ViewBuilder private var sleep: some View {
        if let sleep = cockpit.sleep {
            Section("Sleep") {
                LabeledContent("Score", value: "\(sleep.score)%")
                LabeledContent("Duration", value: String(format: "%.1f h / %.1f h needed", sleep.totalHours, sleep.targetNeedHours))
                LabeledContent("Rolling debt", value: String(format: "%+.1f h", sleep.sleepDebtHours))
                if let rest = sleep.restorativePercent {
                    LabeledContent("Deep + REM", value: String(format: "%.1f%%", rest))
                }
                if let efficiency = sleep.efficiencyPercent {
                    LabeledContent("Efficiency", value: String(format: "%.1f%%", efficiency))
                }
                if let drift = sleep.bedtimeConsistencyMinutes {
                    LabeledContent("Bedtime drift (14 days)", value: String(format: "±%.0f min", drift))
                }
                if let nap = sleep.napHours, nap > 0 {
                    LabeledContent("Naps", value: String(format: "%.1f h", nap))
                }
            }
            if let regularity = sleep.sleepRegularityIndex {
                SleepRegularityDetails(score: regularity)
            }
        } else {
            ContentUnavailableView("No sleep recorded", systemImage: "bed.double")
        }
    }

    @ViewBuilder private var vitals: some View {
        let monitor = cockpit.healthMonitor
        Section(monitor.headline) {
            ForEach(monitor.checks) { check in
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent(metricName(check.metric), value: "\(check.value.formatted()) \(check.unit)")
                        .font(.headline)
                    Text(check.note).font(.subheadline)
                    if let baseline = check.baselineMedian, let delta = check.deltaFromBaseline {
                        Text(String(format: "Baseline %.2f · Change %+.2f", baseline, delta))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 3)
            }
        }
        if let stress = cockpit.stress {
            Section("Daytime stress") {
                LabeledContent(stress.band.capitalized, value: "\(stress.score) / 100")
                Text(stress.detail).font(.subheadline)
            }
        }
    }

    private func metricName(_ metric: String) -> String {
        switch metric {
        case "hrv_native_rmssd": "HRV (native RMSSD)"
        case "hrv_rmssd": "HRV (RMSSD)"
        case "hrv_sdnn": "HRV (SDNN)"
        case "spo2": "Blood oxygen"
        case "sleeping_breathing_disturbances": "Breathing disturbances"
        default: metric.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private var log: some View {
        Section(cockpit.day) {
            if cockpit.timeline.isEmpty { Text("No events recorded.") }
            ForEach(cockpit.timeline) { entry in
                let icon = switch entry.kind {
                case .sleep: "bed.double.fill"
                case .workout: "figure.mixed.cardio"
                case .weighIn: "scalemass.fill"
                case .nutrition: "fork.knife"
                case .journal: "book.closed.fill"
                }
                Label {
                    VStack(alignment: .leading, spacing: 5) {
                        LabeledContent(entry.title, value: entry.timestamp.formatted(date: .omitted, time: .shortened))
                            .font(.subheadline.weight(.semibold))
                        Text(entry.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                } icon: { Image(systemName: icon) }
            }
        }
    }
}

struct TrainingLoadDetails: View {
    let load: EWMAACWRAssessment

    var body: some View {
        Section("Training Load") {
            LabeledContent(load.status.displayLabel, value: String(format: "%.2f×", load.ratio))
            LabeledContent("7-day load", value: load.acuteLoadEWMA.formatted())
            LabeledContent("28-day load", value: load.chronicLoadEWMA.formatted())
            LabeledContent("Days recorded", value: "\(load.calibratedDays)")
            Text(load.guidance)
            Text("The acute-to-chronic workload ratio (ACWR) compares 7-day and 28-day exponentially weighted averages (Williams et al., 2017). Ballast uses at least 20 for the denominator and waits for 14 days of data to classify the ratio.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct SleepRegularityDetails: View {
    let score: Double

    var body: some View {
        Section("Sleep Regularity") {
            LabeledContent("14-day index", value: String(format: "%.1f / 100", score))
            Text("The Sleep Regularity Index (Phillips et al., 2017) compares whether you were asleep or awake at the same minute on consecutive days. More matches mean a more consistent schedule.")
            Text("Ballast uses up to 14 days, requires four day pairs and scales twice the match percentage minus 100 to a range of 0–100.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
