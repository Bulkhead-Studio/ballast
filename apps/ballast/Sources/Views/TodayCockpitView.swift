// TodayCockpitView — Energy, daily scores and exceptions at a glance.
// INVARIANT: Every score opens its own explanation. Missing readings stay visibly unavailable.
// WHY: Routine details belong in the day log and workout history, leaving room for what changed.

import SwiftUI
import BulkheadUI
import BulkheadHealth

extension HealthMonitorReport {
    var flaggedChecks: [BiomarkerCheck] {
        checks.filter { $0.status == .elevated || $0.status == .depressed }
    }

    var vitalsTitle: String {
        if checks.isEmpty { return "No vitals recorded" }
        if outOfRangeCount > 0 { return "\(outOfRangeCount) out of range" }
        return "\(checks.count) of \(checks.count) in range"
    }
}

struct TodayCockpitView: View {
    @Bindable var state: BallastAppState
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .largeTitle) private var horizonSize: CGFloat = 222

    var body: some View {
        NavigationStack {
            Group {
                if let cockpit = state.cockpit, state.hasDailyData {
                    dailySummary(cockpit)
                } else {
                    HealthPlaceholder(state: state)
                }
            }
            .navigationTitle("Today")
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text("Today").font(.headline)
                        Text(Date.now, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Sync Apple Health", systemImage: "arrow.clockwise") {
                        Task { await state.retryHealth() }
                    }
                    .symbolEffect(.rotate, isActive: state.isSyncing)
                    .disabled(state.isSyncing || state.healthSetup == nil)
                }
                if state.features.scale {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Smart scale", systemImage: "scalemass") {
                            state.scaleTrends = false
                            state.showScale = true
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { state.sheet = .settings }
                }
            }
            .sensoryFeedback(.success, trigger: state.syncFeedbackTick)
        }
    }

    private func dailySummary(_ cockpit: BallastCockpitSnapshot) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                Button {
                    state.sheet = .daily(.recovery)
                } label: {
                    RecoveryHorizon(recovery: cockpit.recovery)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 8)
                scores(cockpit)
                if let date = BulkheadHealthCodec.date(fromDayString: cockpit.day), !Calendar.current.isDateInToday(date) {
                    Label("Latest data · \(date.formatted(date: .abbreviated, time: .omitted))", systemImage: "calendar")
                        .font(.subheadline.weight(.medium))
                }
                if let warning = cockpit.limitedAccessWarning {
                    Label(warning, systemImage: "clock.badge.exclamationmark")
                        .font(.callout)
                        .padding(12)
                        .background(.orange.opacity(0.12), in: .rect(cornerRadius: 14))
                }

                if state.features.training {
                    VStack(spacing: 0) {
                        let nextSession = state.trainingSchedule.first { $0.isUpcoming(at: .now) }
                        Button {
                            state.trainingFocus = nextSession?.slot
                            state.selectedTab = .train
                        } label: {
                            HStack(spacing: 12) {
                                if let next = nextSession,
                                   let date = next.id.minute {
                                    Image(systemName: trainingIcon(for: next.activity))
                                        .font(.title3.weight(.semibold))
                                        .foregroundStyle(BulkheadPalette.gaugeEmerald)
                                        .frame(width: 42, height: 42)
                                        .background(BulkheadPalette.gaugeEmerald.opacity(0.13), in: .circle)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(next.title).font(.headline).foregroundStyle(.primary)
                                        Text("Up next · \(date.formatted(date: .abbreviated, time: next.slot?.time == nil ? .omitted : .shortened))")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                } else {
                                    Label("Start a workout", systemImage: "figure.mixed.cardio")
                                }
                                Spacer()
                                chevron
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens your schedule and workout history in Train")
                        .padding(.vertical, 14)
                    }
                    .padding(.horizontal, 16)
                    .background(.regularMaterial, in: .rect(cornerRadius: BulkheadMetrics.cardCornerRadius))
                }
                if state.inAppAgentEnabled, let review = state.lastReview {
                    Button { state.sheet = .brief } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Workout review", systemImage: "checklist").font(.headline)
                            Text(review.answer).lineLimit(3).multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(.regularMaterial, in: .rect(cornerRadius: BulkheadMetrics.cardCornerRadius))
                    }.buttonStyle(.plain)
                }

                if (state.hrvHistory.last ?? nil) != nil || (state.restingHistory.last ?? nil) != nil {
                    adaptiveRow {
                        vitalTile("Resting HRV", unit: "ms", values: state.hrvHistory, color: .teal, icon: "waveform.path.ecg")
                        vitalTile("Resting HR", unit: "bpm", values: state.restingHistory, color: .pink, icon: "heart.fill")
                    }
                }
                VStack(spacing: 0) {
                    brief(cockpit)
                    Divider()
                    vitals(cockpit)
                }
                .padding(.horizontal, 16)
                .background(.regularMaterial, in: .rect(cornerRadius: BulkheadMetrics.cardCornerRadius))

                VStack(spacing: 0) {
                    Button {
                        state.sheet = .daily(.dayLog)
                    } label: {
                        HStack {
                            Label("Day Log", systemImage: "clock")
                            Spacer()
                            Text(cockpit.day)
                            chevron
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Day Log")
                    .padding(.vertical, 14)
                }
                .font(.subheadline)
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .background(.regularMaterial, in: .rect(cornerRadius: BulkheadMetrics.cardCornerRadius))
                bodyAndNutrition(cockpit)
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 18)
            .background(alignment: .top) {
                Shoreline().frame(height: 450 + max(0, min(308, horizonSize) - 222)).offset(y: -136)
            }
        }
        .refreshable { await state.syncNow() }
    }

    private var adaptiveRow: AnyLayout {
        textSize >= .xxLarge ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
    }

    private func scores(_ cockpit: BallastCockpitSnapshot) -> some View {
        let sleep = cockpit.sleep
        let strain = cockpit.strain
        let energy = cockpit.energyBank
        let minutes = Int(((sleep?.totalHours ?? 0) * 60).rounded())
        return adaptiveRow {
            score(.sleep, "Sleep", icon: "moon.fill", sleep == nil ? "—" : "\(minutes / 60)h \(minutes % 60)m",
                  cue: sleep.map { "\($0.score)% score" } ?? "No reading", color: .indigo)
            score(.strain, "Strain", icon: "flame.fill", String(format: "%.1f", strain.whoopScale),
                  cue: String(format: "Aim %.1f–%.1f", strain.targetRange.minWhoopScale, strain.targetRange.maxWhoopScale),
                  color: .orange)
            score(.strain, "Energy", icon: "bolt.fill", "\(energy.currentLevel)%",
                  cue: cockpit.recovery == nil && sleep == nil ? "Estimated" : energy.stateLabel, color: BulkheadPalette.gaugeEmerald)
        }
    }

    private func score(_ detail: DailyDetail, _ title: String, icon: String, _ number: String,
                       cue: String, color: Color) -> some View {
        Button { state.sheet = .daily(detail) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: icon).foregroundStyle(color)
                    Text(title)
                }.font(.subheadline.weight(.semibold))
                Text(number).font(.system(.title2, design: .rounded, weight: .bold)).monospacedDigit()
                Text(cue).font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.72)
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: .rect(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(number), \(cue)")
    }

    @ViewBuilder private func vitalTile(_ label: String, unit: String, values: [Double?], color: Color, icon: String) -> some View {
        if let last = values.last ?? nil {
            Button { state.sheet = .daily(.vitals) } label: {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 6) {
                        Image(systemName: icon).foregroundStyle(color)
                        Text(label).foregroundStyle(.secondary)
                    }.font(.subheadline.weight(.medium))
                    HStack(alignment: .lastTextBaseline, spacing: 4) {
                        Text(last, format: .number.precision(.fractionLength(1)))
                            .font(.system(.title2, design: .rounded, weight: .bold))
                        Text(unit).font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    if values.compactMap({ $0 }).count > 1 {
                        NightTrace(values: values, color: color).frame(height: 32)
                    }
                }
                .padding(15)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows measured vitals and baseline differences")
        }
    }

    private func brief(_ cockpit: BallastCockpitSnapshot) -> some View {
        let strain = cockpit.strain
        let range = strain.targetRange
        let cue: String = if let load = strain.acwr, load.status == .spike || load.status == .overreaching {
            load.status == .spike ? "Training load has spiked" : "Training load is high"
        } else if let sleep = cockpit.sleep, sleep.sleepDebtHours >= 1.5 {
            String(format: "%.1f h of sleep debt", sleep.sleepDebtHours)
        } else if cockpit.recovery == nil {
            "Waiting for overnight readings"
        } else if strain.whoopScale > range.maxWhoopScale {
            "Above your strain target"
        } else if strain.whoopScale >= range.minWhoopScale {
            "Within your strain target"
        } else {
            "Below your strain target"
        }
        return Button {
            state.sheet = .brief
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "sun.horizon.fill").foregroundStyle(BulkheadPalette.marineBrass)
                VStack(alignment: .leading, spacing: 3) {
                    Text(cue).font(.subheadline.weight(.semibold))
                    Text(state.inAppAgentEnabled ? "Morning brief · Ask Ballast" : "Morning brief")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                chevron
            }
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the full brief")
    }

    private func vitals(_ cockpit: BallastCockpitSnapshot) -> some View {
        let monitor = cockpit.healthMonitor
        let color: Color = monitor.checks.isEmpty ? .secondary : monitorColor(monitor.status)
        return Button {
            state.sheet = .daily(.vitals)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Image(systemName: "waveform.path.ecg").foregroundStyle(color)
                    let layout = textSize >= .xxLarge
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                        : AnyLayout(HStackLayout(spacing: 10))
                    layout {
                        Text("Vitals").font(.subheadline.weight(.semibold))
                        Text(monitor.vitalsTitle)
                        if textSize < .xxLarge { Spacer(minLength: 0) }
                        if let stress = cockpit.stress { Text("Stress \(stress.score)") }
                    }
                    if textSize >= .xxLarge { Spacer(minLength: 0) }
                    chevron
                }
                .font(.caption)
                ForEach(monitor.flaggedChecks) { check in
                    Label(check.note, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.medium))
                        .symbolRenderingMode(.hierarchical)
                        .tint(color)
                }
            }
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func monitorColor(_ status: HealthMonitorStatus) -> Color {
        switch status {
        case .nominal: BulkheadPalette.gaugeEmerald
        case .watch: BulkheadPalette.marineBrass
        case .alert: .red
        }
    }

    private func bodyAndNutrition(_ cockpit: BallastCockpitSnapshot) -> some View {
        adaptiveRow {
            if state.showsBody {
                let body = cockpit.bodyComposition
                let trend = cockpit.bodyTrends?.trendWeightKg.map { String(format: "Trend %.2f kg", $0) }
                sibling("Body Mass", icon: "scalemass.fill", app: state.features.scale ? "Body trends" : "Apple Health",
                        value: body?.weightKg.map { String(format: "%.1f kg", $0) },
                        detail: trend ?? body?.bodyFatPercent.map { String(format: "%.1f%% body fat", $0) } ?? body?.sourceName,
                        open: { Task { await state.openBodyTrends() } })
            }
            if state.showsNutrition {
                let food = cockpit.nutrition
                sibling("Nutrition", icon: "fork.knife", app: "Nutrition",
                        value: food?.energyKcal.map { "\(Int($0.rounded())) kcal" },
                        detail: food?.proteinGrams.map { "\(Int($0.rounded())) g protein" })
            }
        }
    }

    @ViewBuilder private func sibling(_ title: String, icon: String, app: String?, value: String?, detail: String?, open: (() -> Void)? = nil) -> some View {
        let card = VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(title, systemImage: icon)
                Spacer(minLength: 2)
                if app != nil { Image(systemName: "arrow.up.right") }
            }
            .font(.caption.weight(.semibold))
            Text(value ?? "—").font(.title3.bold().monospacedDigit())
            Text(detail ?? app.map { "Open \($0)" } ?? "Apple Health").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.regularMaterial, in: .rect(cornerRadius: BulkheadMetrics.cardCornerRadius))
        if let app {
            Button(action: open ?? { state.selectedTab = .nutrition }) { card }
                .buttonStyle(.plain)
                .accessibilityHint("Opens \(app)")
        } else {
            card
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
    }
}
