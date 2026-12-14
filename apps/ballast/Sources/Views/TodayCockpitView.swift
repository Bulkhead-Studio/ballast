// TodayCockpitView — Scroll-reactive Recovery cockpit, Stress & Energy, Health Monitor grid, and Timeline.
// INVARIANT: Every score opens its own explanation. Missing readings stay visibly unavailable.
// WHY: High-contrast adaptive surfaces and visual range gauges make Today immediately scannable in Light and Dark modes.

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
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .largeTitle) private var horizonSize: CGFloat = 222
    @State private var scrollOffset: CGFloat = 0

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
            .background(BallastTheme.canvas(for: scheme))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text("Today").font(.headline)
                        Text(Date.now, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Sync Apple Health", systemImage: "arrow.clockwise") {
                        Task { await state.retryHealth() }
                    }
                    .symbolEffect(.rotate, isActive: state.isSyncing)
                    .disabled(state.isSyncing || state.healthSetup == nil)

                    Button("Settings", systemImage: "gearshape") { state.openSettings() }
                }
            }
            .sensoryFeedback(.success, trigger: state.syncFeedbackTick)
        }
    }

    private func dailySummary(_ cockpit: BallastCockpitSnapshot) -> some View {
        ZStack(alignment: .top) {
            Shoreline(scrollOffset: scrollOffset)
                .frame(height: 460 + max(0, min(308, horizonSize) - 222))
                .ignoresSafeArea(edges: .top)

            ScrollView {
                VStack(spacing: 16) {
                    Group {
                        if state.isSyncing {
                            SyncStatusPill(text: "Syncing Apple Health…")
                        }
                    }
                    .animation(.snappy, value: state.isSyncing)

                    Button {
                        state.sheet = .daily(.recovery)
                    } label: {
                        RecoveryHorizon(recovery: cockpit.recovery)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 4)

                    scores(cockpit)

                    if let date = BulkheadHealthCodec.date(fromDayString: cockpit.day), !Calendar.current.isDateInToday(date) {
                        Label("Latest data · \(date.formatted(date: .abbreviated, time: .omitted))", systemImage: "calendar")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    if let warning = cockpit.limitedAccessWarning {
                        Label(warning, systemImage: "clock.badge.exclamationmark")
                            .font(.callout)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.orange.opacity(0.14), in: .rect(cornerRadius: 14))
                    }

                    ActiveConditionBanner(conditions: state.conditionsSnapshot.activeConditions) {
                        if state.tabs.contains(.biology) { state.selectedTab = .biology }
                    }

                    if state.features.training {
                        upNextCard
                    }

                    stressAndEnergySection(cockpit)

                    if !cockpit.healthMonitor.checks.isEmpty {
                        healthMonitorGrid(cockpit)
                    }

                    if (state.hrvHistory.last ?? nil) != nil || (state.restingHistory.last ?? nil) != nil {
                        adaptiveRow {
                            vitalTile("Resting HRV", metricKey: "hrv", unit: "ms", values: state.hrvHistory, color: BallastTheme.seafoam(for: scheme), icon: "waveform.path.ecg")
                            vitalTile("Resting HR", metricKey: "resting_heart_rate", unit: "bpm", values: state.restingHistory, color: BallastTheme.coral(for: scheme), icon: "heart.fill")
                        }
                    }

                    timelineSection(cockpit)

                    morningBriefCard(cockpit)

                    bodyAndNutrition(cockpit)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top
            } action: { _, next in
                scrollOffset = next
            }
            .refreshable { await state.syncNow() }
        }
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
                  cue: sleep.map { "\($0.score)% score" } ?? "No reading", color: BallastTheme.steelBlue(for: scheme))
            score(.strain, "Strain", icon: "flame.fill", String(format: "%.1f", strain.whoopScale),
                  cue: String(format: "Aim %.1f–%.1f", strain.targetRange.minWhoopScale, strain.targetRange.maxWhoopScale),
                  color: BallastTheme.brass(for: scheme))
            score(.energy, "Energy", icon: "bolt.fill", "\(energy.currentLevel)%",
                  cue: cockpit.recovery == nil && sleep == nil ? "Estimated" : energy.stateLabel,
                  color: energyColor(energy.currentLevel))
        }
    }

    private func energyColor(_ level: Int) -> Color {
        if level >= 65 { return BallastTheme.seafoam(for: scheme) }
        if level >= 35 { return BallastTheme.brass(for: scheme) }
        return BallastTheme.coral(for: scheme)
    }

    private func score(_ detail: DailyDetail, _ title: String, icon: String, _ number: String,
                       cue: String, color: Color) -> some View {
        Button { state.sheet = .daily(detail) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: icon).foregroundStyle(color)
                    Text(title).foregroundStyle(.secondary)
                }.font(.caption.weight(.semibold))
                Text(number).font(.system(.title2, design: .rounded, weight: .bold)).monospacedDigit().foregroundStyle(.primary)
                Text(cue).font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.72)
            .frame(maxWidth: .infinity, alignment: .leading)
            .ballastCard(cornerRadius: 18, padding: 13)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(number), \(cue)")
    }

    // MARK: - Up Next Workout Card

    private var upNextCard: some View {
        let nextSession = state.trainingSchedule.first { $0.isUpcoming(at: .now) }
        let seafoam = BallastTheme.seafoam(for: scheme)
        let hevyURL = nextSession?.slot.flatMap { $0.isStrength ? state.hevyRoutineURL(for: $0.id) : nil }
        return HStack(spacing: 12) {
            Button {
                state.trainingFocus = nextSession?.slot
                state.selectedTab = .train
            } label: {
                HStack(spacing: 12) {
                    if let next = nextSession, let date = next.id.minute {
                        Image(systemName: trainingIcon(for: next.activity))
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(seafoam)
                            .frame(width: 44, height: 44)
                            .background(seafoam.opacity(0.14), in: .circle)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(next.title).font(.headline).foregroundStyle(.primary).lineLimit(1)
                            let timeLabel = date.formatted(date: .abbreviated, time: next.slot?.time == nil ? .omitted : .shortened)
                            let targetBadge: String = if next.slot?.isStrength == true {
                                hevyURL != nil ? " · Hevy Ready" : ""
                            } else if next.status == .scheduled {
                                " · On Watch"
                            } else {
                                ""
                            }
                            Text("Up next · \(timeLabel)\(targetBadge)")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    } else {
                        Image(systemName: "figure.strengthtraining.traditional")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(seafoam)
                            .frame(width: 44, height: 44)
                            .background(seafoam.opacity(0.14), in: .circle)
                        Text("Open Train").font(.headline).foregroundStyle(.primary)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let hevyURL {
                Link(destination: hevyURL) {
                    Label("Hevy", systemImage: "arrow.up.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(seafoam, in: Capsule())
                }
                .accessibilityLabel("Open routine in Hevy")
            } else {
                chevron
            }
        }
        .ballastCard(cornerRadius: 20, padding: 14)
        .accessibilityHint("Opens your schedule and workout history in Train")
    }

    // MARK: - Stress & Energy Section (Bevel-Inspired)

    private func stressAndEnergySection(_ cockpit: BallastCockpitSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Stress & Energy")
                .font(.headline.weight(.bold))
                .padding(.horizontal, 2)

            VStack(spacing: 10) {
                if let stress = cockpit.stress {
                    Button { state.sheet = .daily(.stress) } label: {
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(stressColor(stress.score))
                                        .frame(width: 8, height: 8)
                                    Text("Today’s stress")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                }

                                HStack(spacing: 12) {
                                    if let avgHR = stress.daytimeAverageHeartRateBPM {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text("\(Int(avgHR.rounded())) bpm")
                                                .font(.subheadline.weight(.bold).monospacedDigit())
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.75)
                                            Text("Daytime HR").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                    if let baseHR = stress.restingBaselineBPM {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text("\(Int(baseHR.rounded())) bpm")
                                                .font(.subheadline.weight(.bold).monospacedDigit())
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.75)
                                            Text("Baseline").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                    if let avgHR = stress.daytimeAverageHeartRateBPM, let baseHR = stress.restingBaselineBPM {
                                        let diff = Int((avgHR - baseHR).rounded())
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(String(format: "%+d", diff))
                                                .font(.subheadline.weight(.bold).monospacedDigit())
                                                .foregroundStyle(stressColor(stress.score))
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.75)
                                            Text("Delta").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                }
                            }
                            Spacer(minLength: 4)
                            stressDial(score: stress.score, band: stress.band)
                            chevron
                        }
                        .contentShape(Rectangle())
                        .ballastCard(cornerRadius: 20, padding: 15)
                    }
                    .buttonStyle(.plain)
                }

                Button { state.sheet = .daily(.energy) } label: {
                    HStack(spacing: 8) {
                        SegmentedEnergyBar(level: cockpit.energyBank.currentLevel)
                        chevron
                    }
                    .ballastCard(cornerRadius: 18, padding: 14)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func stressColor(_ score: Int) -> Color {
        if score < 35 { return BallastInk.emerald(for: scheme) }
        if score < 65 { return BallastInk.amber(for: scheme) }
        return .orange
    }

    private func stressDial(score: Int, band: String) -> some View {
        let tint = stressColor(score)
        let frac = Double(max(0, min(100, score))) / 100.0
        return VStack(spacing: -10) {
            ZStack {
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let radius = min(size.width, size.height) / 2 - 2
                    let ticks = 28
                    for i in 0..<ticks {
                        let f = Double(i) / Double(ticks - 1)
                        let rad = (150.0 + f * 240.0) * .pi / 180.0
                        var tick = Path()
                        tick.move(to: CGPoint(x: center.x + (radius - 4.5) * cos(rad), y: center.y + (radius - 4.5) * sin(rad)))
                        tick.addLine(to: CGPoint(x: center.x + radius * cos(rad), y: center.y + radius * sin(rad)))
                        let filled = f <= frac && score > 0
                        context.stroke(
                            tick,
                            with: .color(filled ? tint : Color.primary.opacity(scheme == .dark ? 0.14 : 0.10)),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round)
                        )
                    }
                }
                Text("\(score)")
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .offset(y: -2)
            }
            .frame(width: 66, height: 66)

            Text(band.capitalized)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(tint.opacity(0.14), in: Capsule())
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    // MARK: - Health Monitor 2x3 Grid (Vertical Normal-Range Gauges)

    private func healthMonitorGrid(_ cockpit: BallastCockpitSnapshot) -> some View {
        let checks = cockpit.healthMonitor.checks
        let useTwoColumns = textSize < .xxLarge
        let hasTrailingOdd = useTwoColumns && checks.count > 1 && !checks.count.isMultiple(of: 2)
        let gridChecks = hasTrailingOdd ? Array(checks.dropLast()) : checks
        let cols = Array(repeating: GridItem(.flexible(), spacing: 10), count: useTwoColumns ? 2 : 1)
        return VStack(alignment: .leading, spacing: 10) {
            Button { state.sheet = .daily(.vitals(metric: nil)) } label: {
                HStack {
                    Text("Health Monitor")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(cockpit.healthMonitor.vitalsTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(monitorColor(cockpit.healthMonitor.status))
                    chevron
                }
                .padding(.horizontal, 2)
            }
            .buttonStyle(.plain)

            LazyVGrid(columns: cols, spacing: 10) {
                ForEach(gridChecks) { check in
                    Button { state.sheet = .daily(.vitals(metric: check.metric)) } label: {
                        biomarkerTile(check)
                    }
                    .buttonStyle(.plain)
                }
            }

            if hasTrailingOdd, let lastCheck = checks.last {
                Button { state.sheet = .daily(.vitals(metric: lastCheck.metric)) } label: {
                    biomarkerTile(lastCheck)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func biomarkerTile(_ check: BiomarkerCheck) -> some View {
        let tint: Color = (check.status == .inRange || check.status == .cycleExpected)
            ? BallastInk.emerald(for: scheme) : BallastInk.amber(for: scheme)
        let statusLabel: String = switch check.status {
        case .inRange: "Normal"
        case .cycleExpected: "Cycle"
        case .elevated: "Higher"
        case .depressed: "Lower"
        }
        let statusIcon: String = switch check.status {
        case .inRange, .cycleExpected: "checkmark.circle.fill"
        case .elevated: "arrow.up.circle.fill"
        case .depressed: "arrow.down.circle.fill"
        }

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: biomarkerIcon(check.metric))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(biomarkerShortLabel(check.metric))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                let tightUnit = check.unit == "%" || check.unit == "°C" || check.unit == "°F"
                HStack(alignment: .lastTextBaseline, spacing: tightUnit ? 1 : 3) {
                    Text(check.value, format: .number.precision(.fractionLength(0...(check.metric == "wrist_temperature" ? 2 : 1))))
                        .font(.system(.title3, design: .rounded, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    if !check.unit.isEmpty {
                        Text(check.unit)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.75)

                HStack(spacing: 4) {
                    Image(systemName: statusIcon)
                        .font(.caption2)
                        .foregroundStyle(tint)
                    Text(statusLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint)
                }
            }

            Spacer(minLength: 2)

            VerticalRangeGauge(status: check.status, zScore: check.zScore)
        }
        .ballastCard(cornerRadius: 18, padding: 13)
    }

    private func biomarkerShortLabel(_ metric: String) -> String {
        switch metric {
        case "hrv_native_rmssd", "hrv_rmssd", "hrv_sdnn": "HRV"
        case "resting_heart_rate": "RHR"
        case "respiratory_rate": "RR"
        case "spo2": "SpO2"
        case "wrist_temperature": "Temp"
        case "sleeping_breathing_disturbances": "Breathing"
        default: metric.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private func biomarkerIcon(_ metric: String) -> String {
        switch metric {
        case "hrv_native_rmssd", "hrv_rmssd", "hrv_sdnn": "waveform.path.ecg"
        case "resting_heart_rate": "heart.fill"
        case "respiratory_rate", "sleeping_breathing_disturbances": "lungs.fill"
        case "spo2": "drop.fill"
        case "wrist_temperature": "thermometer.medium"
        default: "waveform.path.ecg"
        }
    }

    // MARK: - Timeline Card (Replaces raw "Day Log 2026-12-13")

    private func timelineSection(_ cockpit: BallastCockpitSnapshot) -> some View {
        let items = Array(cockpit.timeline.prefix(4))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Timeline")
                    .font(.headline.weight(.bold))
                Spacer()
                if !cockpit.timeline.isEmpty {
                    Text("\(cockpit.timeline.count) \(cockpit.timeline.count == 1 ? "event" : "events")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 2)

            VStack(spacing: 12) {
                if items.isEmpty {
                    Text("Sleep, workouts, and weigh-ins will appear here as they sync.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(items) { entry in
                        Button {
                            openTimelineEntry(entry)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: timelineIcon(entry))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(timelineColor(entry.kind))
                                    .frame(width: 36, height: 36)
                                    .background(timelineColor(entry.kind).opacity(0.14), in: .circle)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.timestamp.formatted(date: .omitted, time: .shortened))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Text(entry.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if !entry.subtitle.isEmpty {
                                        Text(entry.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 4)
                                chevron
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button {
                    state.sheet = .daily(.dayLog)
                } label: {
                    Text("View Timeline")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Day Log")
            }
            .ballastCard(cornerRadius: 20, padding: 15)
        }
    }

    private func timelineIcon(_ entry: TimelineEntry) -> String {
        switch entry.kind {
        case .sleep: return "moon.stars.fill"
        case .workout:
            if entry.id.hasPrefix("workout."),
               let wid = UUID(uuidString: String(entry.id.dropFirst("workout.".count))),
               let hw = state.recentWorkouts.first(where: { $0.externalUUID == wid }) {
                return trainingIcon(for: hw.activityType)
            }
            let lower = entry.title.lowercased()
            if lower.contains("run") || lower.contains("jog") { return "figure.run" }
            if lower.contains("cycl") || lower.contains("bike") || lower.contains("ride") { return "figure.outdoor.cycle" }
            if lower.contains("swim") { return "figure.pool.swim" }
            if lower.contains("walk") || lower.contains("hike") { return "figure.walk" }
            return "figure.strengthtraining.traditional"
        case .weighIn: return "scalemass.fill"
        case .nutrition: return "fork.knife"
        case .journal: return "note.text"
        }
    }

    private func timelineColor(_ kind: TimelineEntry.Kind) -> Color {
        switch kind {
        case .sleep: BallastTheme.steelBlue(for: scheme)
        case .workout: BallastTheme.brass(for: scheme)
        case .weighIn: BallastTheme.seafoam(for: scheme)
        case .nutrition: BallastTheme.coral(for: scheme)
        case .journal: .secondary
        }
    }

    private func openTimelineEntry(_ entry: TimelineEntry) {
        switch entry.kind {
        case .sleep:
            state.sheet = .daily(.sleep)
        case .workout:
            state.sheet = .daily(.dayLog)
        case .weighIn:
            if state.tabs.contains(.weight) { state.selectedTab = .weight } else { state.sheet = .daily(.dayLog) }
        case .nutrition:
            if state.tabs.contains(.nutrition) { state.selectedTab = .nutrition } else { state.sheet = .daily(.dayLog) }
        case .journal:
            state.sheet = .daily(.dayLog)
        }
    }

    // MARK: - HRV / RHR Tiles & Brief

    @ViewBuilder private func vitalTile(_ label: String, metricKey: String, unit: String, values: [Double?], color: Color, icon: String) -> some View {
        if let last = values.last ?? nil {
            Button { state.sheet = .daily(.vitals(metric: metricKey)) } label: {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 6) {
                        Image(systemName: icon).foregroundStyle(color)
                        Text(label).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        chevron
                    }.font(.subheadline.weight(.medium))
                    HStack(alignment: .lastTextBaseline, spacing: 4) {
                        Text(last, format: .number.precision(.fractionLength(1)))
                            .font(.system(.title2, design: .rounded, weight: .bold))
                            .monospacedDigit()
                        Text(unit).font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    if values.compactMap({ $0 }).count > 1 {
                        NightTrace(values: values, color: color).frame(height: 32)
                    }
                }
                .ballastCard(cornerRadius: 20, padding: 15)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows measured vitals and baseline differences")
        }
    }

    private func morningBriefCard(_ cockpit: BallastCockpitSnapshot) -> some View {
        let strain = cockpit.strain
        let range = strain.targetRange
        let cue: String = if let load = strain.acwr, load.status == .spike || load.status == .overreaching {
            load.status == .spike ? "Training load has spiked" : "Training load is high"
        } else if let sleep = cockpit.sleep, sleep.sleepDebtHours >= 1.5 {
            String(format: "%.1fh of sleep debt", sleep.sleepDebtHours)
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
                Image(systemName: "sun.horizon.fill")
                    .font(.title3)
                    .foregroundStyle(BulkheadPalette.marineBrass)
                VStack(alignment: .leading, spacing: 2) {
                    Text(cue).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text("Morning brief").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                chevron
            }
            .contentShape(Rectangle())
            .ballastCard(cornerRadius: 18, padding: 14)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the full brief")
    }

    private func monitorColor(_ status: HealthMonitorStatus) -> Color {
        switch status {
        case .nominal: BallastInk.emerald(for: scheme)
        case .watch: BallastInk.amber(for: scheme)
        case .alert: .red
        }
    }

    private func bodyAndNutrition(_ cockpit: BallastCockpitSnapshot) -> some View {
        adaptiveRow {
            if state.showsBody {
                let body = cockpit.bodyComposition
                let trend = cockpit.bodyTrends?.trendWeightKg.map { String(format: "Trend %.2f kg", $0) }
                sibling("Weight", icon: "scalemass.fill", app: state.features.scale ? "Weight" : "Apple Health",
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
                if app != nil { Image(systemName: "arrow.up.right").font(.caption2) }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            Text(value ?? "—").font(.title3.bold().monospacedDigit()).foregroundStyle(.primary)
            Text(detail ?? app.map { "Open \($0)" } ?? "Apple Health").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .ballastCard(cornerRadius: 18, padding: 14)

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
