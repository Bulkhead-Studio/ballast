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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var textSize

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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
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
                                        .foregroundStyle(BulkheadPalette.gaugeEmerald)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(next.title).fontWeight(.semibold)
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

                dial(cockpit)
                scores(cockpit)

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
            .padding(.vertical, 12)
        }
        .refreshable { await state.syncNow() }
    }

    private func recoveryPalette(_ band: ReadinessBand?) -> BulkheadRingPalette {
        switch band {
        case .green, nil: .gaugeEmerald(for: colorScheme)
        case .yellow: .marineBrass(for: colorScheme)
        case .red: .signalCoral(for: colorScheme)
        }
    }

    private func dial(_ cockpit: BallastCockpitSnapshot) -> some View {
        let palette = recoveryPalette(cockpit.recovery?.band)
        let rings = [
            BulkheadRingSpec(id: "recovery", progress: Double(cockpit.recovery?.score ?? 0) / 100, glyph: "R", palette: palette),
            BulkheadRingSpec(id: "strain", progress: Double(cockpit.strain.score) / max(20, Double(cockpit.strain.targetRange.maxScore)), glyph: "S", palette: .marineBrass(for: colorScheme)),
            BulkheadRingSpec(id: "sleep", progress: Double(cockpit.sleep?.score ?? 0) / 100, glyph: "Z", palette: .cobalt(for: colorScheme))
        ]
        let energy = cockpit.energyBank
        let levelLabel = cockpit.recovery == nil && cockpit.sleep == nil ? "Estimated" : energy.stateLabel
        return Button {
            state.sheet = .daily(.strain)
        } label: {
            BulkheadTelemetryDial(rings: rings, shellTint: palette.color(at: 0.55), diameter: 252, lineWidth: 14) {
                VStack(spacing: 2) {
                    Text("ENERGY BANK")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .tracking(1)
                        .foregroundStyle(.secondary)
                    Text("\(energy.currentLevel)%")
                        .font(.system(size: 38, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text(levelLabel)
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Energy Bank \(energy.currentLevel) percent, \(levelLabel)")
        .accessibilityHint("Shows strain and changes in energy")
    }

    private var adaptiveRow: AnyLayout {
        textSize >= .xxLarge ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
    }

    private func scores(_ cockpit: BallastCockpitSnapshot) -> some View {
        let recovery = cockpit.recovery
        let band: String = switch recovery?.band {
        case .green: "Good"
        case .yellow: "Fair"
        case .red: "Low"
        case nil: "No score"
        }
        let sleep = cockpit.sleep
        let strain = cockpit.strain
        let target = strain.targetRange
        return GlassEffectContainer(spacing: 10) {
            adaptiveRow {
                score(.recovery, "Recovery", recovery.map { "\($0.score)%" } ?? "—", band, recoveryPalette(recovery?.band))
                score(.strain, "Strain", String(format: "%.1f", strain.whoopScale),
                      String(format: "Aim %.1f–%.1f", target.minWhoopScale, target.maxWhoopScale), .marineBrass(for: colorScheme))
                score(.sleep, "Sleep", sleep.map { String(format: "%.1f h", $0.totalHours) } ?? "—",
                      String(format: "Need %.1f h", sleep?.targetNeedHours ?? state.config.sleepGoalHours), .cobalt(for: colorScheme))
            }
        }
    }

    private func score(_ detail: DailyDetail, _ name: String, _ value: String, _ cue: String, _ palette: BulkheadRingPalette) -> some View {
        let color = palette.color(at: 0.5)
        return Button {
            state.sheet = .daily(detail)
        } label: {
            VStack(spacing: 4) {
                HStack(spacing: 5) {
                    Circle().fill(color).frame(width: 7, height: 7)
                    Text(name).font(.subheadline.weight(.medium))
                }
                Text(value)
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .contentTransition(.numericText())
                Text(cue).font(.caption).foregroundStyle(.secondary)
            }
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 4)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .glassEffect(.regular.tint(color.opacity(0.08)).interactive(), in: .rect(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name) \(value), \(cue)")
        .accessibilityHint("Shows details")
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
