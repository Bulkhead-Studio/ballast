// TodayCockpitView — Flagship iOS 26/27 Liquid Glass cockpit powered by BulkheadTelemetryDial & BulkheadTelemetryDeck.
// INVARIANT: Uses GlassEffectContainer + .glassEffect on hero dial/deck/controls only (never stacked on scroll rows);
// all scores read deterministically from BallastCommandRouter with optional bounded Apple Intelligence brief/Q&A.
// WHY: Delivers hardware-agnostic Bevel/Whoop readiness, strain, sleep, energy bank, and sibling handoffs in one glance.

import SwiftUI
import BulkheadUI
import BulkheadHealth

struct TodayCockpitView: View {
    @Bindable var state: BallastAppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var expandedWorkoutID: UUID?
    @State private var showReadinessSheet = false
    @State private var showAskSheet = false

    var body: some View {
        NavigationStack {
            Group {
                if let cockpit = state.cockpit, hasRenderableData(cockpit) {
                    cockpitScroll(cockpit)
                } else {
                    emptyCockpitView
                }
            }
            .navigationTitle("Ballast")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if state.cockpit != nil {
                        Button {
                            showAskSheet = true
                        } label: {
                            Image(systemName: state.config.aiMode == .off ? "info.circle" : "sparkles")
                        }
                        .accessibilityLabel(state.config.aiMode == .off ? "Explain Recovery" : "Ask Ballast")
                    }

                    Button {
                        Task { await state.syncNow() }
                    } label: {
                        Image(systemName: state.isSyncing ? "arrow.triangle.2.circlepath" : "arrow.clockwise")
                            .symbolEffect(.rotate, isActive: state.isSyncing)
                    }
                    .disabled(state.isSyncing)
                    .accessibilityLabel("Sync Apple Health")
                }
            }
            .sensoryFeedback(.success, trigger: state.syncFeedbackTick)
            .sheet(isPresented: $showReadinessSheet) {
                if let cockpit = state.cockpit {
                    ReadinessDetailSheet(cockpit: cockpit, explanation: state.recoveryExplanation)
                }
            }
            .sheet(isPresented: $showAskSheet) {
                AskBallastSheet(state: state)
            }
        }
    }

    private func hasRenderableData(_ cockpit: BallastCockpitSnapshot) -> Bool {
        cockpit.recovery != nil ||
            cockpit.sleep != nil ||
            cockpit.strain.score > 0 ||
            cockpit.bodyComposition != nil ||
            cockpit.nutrition != nil ||
            !state.recentWorkouts.isEmpty
    }

    private var emptyCockpitView: some View {
        VStack(spacing: 16) {
            if state.isSyncing {
                ProgressView()
                    .controlSize(.large)
                Text("Syncing Apple Health Baseline…")
                    .font(.headline)
                Text("Reading sleep, nocturnal RMSSD HRV, resting HR, and workouts.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            } else {
                ContentUnavailableView(
                    "Waiting for Apple Health Data",
                    systemImage: "gauge.with.dots.needle.67percent",
                    description: Text("Pull down to sync or open the Welcome Guide to connect Apple Health.")
                )

                Button {
                    state.showOnboarding = true
                } label: {
                    Label("Open Welcome Guide", systemImage: "sparkles")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.glass)
            }

            if let msg = state.statusMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
        }
        .padding()
    }

    private func cockpitScroll(_ cockpit: BallastCockpitSnapshot) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                heroHeaderBar(cockpit)

                if let warning = cockpit.limitedAccessWarning {
                    limitedAccessBanner(warning)
                }

                heroDial(cockpit)

                telemetryDeck(cockpit)

                if let brief = state.morningBrief {
                    morningBriefCard(brief, acwr: cockpit.strain.acwr)
                }

                healthMonitorCard(cockpit)

                siblingVesselsRow(cockpit)

                if !cockpit.timeline.isEmpty {
                    timelineSection(cockpit.timeline)
                }

                if !state.recentWorkouts.isEmpty {
                    recentWorkoutsSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 28)
        }
        .refreshable {
            await state.syncNow()
        }
    }

    // MARK: - Hero Status Strip & Dial

    private func heroHeaderBar(_ cockpit: BallastCockpitSnapshot) -> some View {
        HStack(spacing: 8) {
            Label(cockpit.day, systemImage: "calendar")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)

            if cockpit.baselineDaysUsed > 0 {
                Text("· \(cockpit.baselineDaysUsed)d baseline")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            if let status = state.syncStatus.lastSuccessAt {
                Label(status.formatted(date: .omitted, time: .shortened), systemImage: state.isICloudContainer ? "icloud.fill" : "internaldrive")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
    }

    private func heroDial(_ cockpit: BallastCockpitSnapshot) -> some View {
        let recoveryProgress = Double(cockpit.recovery?.score ?? 0) / 100.0
        let strainTargetMax = max(20.0, Double(cockpit.strain.targetRange.maxScore))
        let strainProgress = Double(cockpit.strain.score) / strainTargetMax
        let sleepProgress = Double(cockpit.sleep?.score ?? 0) / 100.0

        let recoveryPalette = paletteForBand(cockpit.recovery?.band)
        let strainPalette = BulkheadRingPalette.marineBrass(for: colorScheme)
        let sleepPalette = BulkheadRingPalette.cobalt(for: colorScheme)

        let rings: [BulkheadRingSpec] = [
            BulkheadRingSpec(id: "recovery", progress: recoveryProgress, glyph: "R", palette: recoveryPalette),
            BulkheadRingSpec(id: "strain", progress: strainProgress, glyph: "S", palette: strainPalette),
            BulkheadRingSpec(id: "sleep", progress: sleepProgress, glyph: "Z", palette: sleepPalette)
        ]

        return Button {
            showReadinessSheet = true
        } label: {
            BulkheadTelemetryDial(
                rings: rings,
                shellTint: recoveryPalette.color(at: 0.55)
            ) {
                VStack(spacing: 5) {
                    Text("ENERGY BANK")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .tracking(1.1)
                        .foregroundStyle(.secondary)

                    Text("\(cockpit.energyBank.currentLevel)%")
                        .font(.system(size: 38, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(cockpit.energyBank.currentLevel)))
                        .foregroundStyle(.primary)

                    BulkheadLinearMeter(
                        progress: Double(cockpit.energyBank.currentLevel) / 100.0,
                        fillColor: recoveryPalette.color(at: 0.65),
                        trackColor: Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
                    )
                    .frame(width: 84, height: 5)

                    HStack(spacing: 4) {
                        Circle()
                            .fill(monitorColor(cockpit.healthMonitor.status))
                            .frame(width: 6, height: 6)
                        Text(cockpit.energyBank.stateLabel)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Ballast Readiness Dial, Energy Bank \(cockpit.energyBank.currentLevel) percent")
        .accessibilityHint("Tap to inspect Recovery formula drivers and Health Monitor vitals")
    }

    // MARK: - Synced 3-Tile Telemetry Deck

    private func telemetryDeck(_ cockpit: BallastCockpitSnapshot) -> some View {
        let recScore = cockpit.recovery?.score ?? 0
        let recPalette = paletteForBand(cockpit.recovery?.band)
        let strainPalette = BulkheadRingPalette.marineBrass(for: colorScheme)
        let sleepPalette = BulkheadRingPalette.cobalt(for: colorScheme)

        let strainProgress = Double(cockpit.strain.score) / max(20.0, Double(cockpit.strain.targetRange.maxScore))
        let sleepScore = cockpit.sleep?.score ?? 0
        let sleepHours = cockpit.sleep?.totalHours ?? 0
        let sleepNeed = cockpit.sleep?.targetNeedHours ?? state.config.sleepGoalHours

        let items: [BulkheadTelemetryTileItem] = [
            BulkheadTelemetryTileItem(
                id: "recovery",
                badgeGlyph: "R",
                title: "Recovery",
                primaryValue: cockpit.recovery != nil ? "\(recScore)" : "—",
                primaryNumeric: Double(recScore),
                targetSuffix: "%",
                footerValue: cockpit.recovery?.hrvMetricUsed?.uppercased() ?? "Calib",
                footerNumeric: Double(recScore),
                progress: Double(recScore) / 100.0,
                palette: recPalette,
                accessibilityLabel: "Recovery \(recScore) percent",
                accessibilityHint: "Inspect recovery drivers"
            ),
            BulkheadTelemetryTileItem(
                id: "strain",
                badgeGlyph: "S",
                title: "Strain",
                primaryValue: String(format: "%.1f", cockpit.strain.whoopScale),
                primaryNumeric: cockpit.strain.whoopScale,
                targetSuffix: "/21",
                footerValue: String(format: "%.0f–%.0f", cockpit.strain.targetRange.minWhoopScale, cockpit.strain.targetRange.maxWhoopScale),
                footerNumeric: cockpit.strain.whoopScale,
                progress: strainProgress,
                palette: strainPalette,
                accessibilityLabel: String(format: "Strain %.1f out of 21", cockpit.strain.whoopScale),
                accessibilityHint: "Inspect strain target"
            ),
            BulkheadTelemetryTileItem(
                id: "sleep",
                badgeGlyph: "Z",
                title: "Sleep",
                primaryValue: cockpit.sleep != nil ? String(format: "%.1f", sleepHours) : "—",
                primaryNumeric: sleepHours,
                targetSuffix: "h",
                footerValue: String(format: "/ %.1fh", sleepNeed),
                footerNumeric: sleepNeed,
                progress: Double(sleepScore) / 100.0,
                palette: sleepPalette,
                accessibilityLabel: String(format: "Sleep %.1f hours, %d percent", sleepHours, sleepScore),
                accessibilityHint: "Inspect sleep performance and debt"
            )
        ]

        return BulkheadTelemetryDeck(items: items) { _ in
            showReadinessSheet = true
        }
    }

    private func limitedAccessBanner(_ warning: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.badge.exclamationmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(BulkheadPalette.marineBrass)
            Text(warning)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(BulkheadPalette.marineBrass.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Bounded Morning Brief Card

    private func morningBriefCard(_ brief: BallastMorningBrief, acwr: EWMAACWRAssessment?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label("Morning Brief", systemImage: brief.backend == .deterministic ? "waveform.path.ecg" : "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(BulkheadPalette.gaugeEmerald)
                Spacer(minLength: 4)
                if let acwr, acwr.calibratedDays >= 14 {
                    Text(String(format: "ACWR %.2f", acwr.ratio))
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(acwrColor(acwr.status).opacity(0.18), in: Capsule())
                        .foregroundStyle(acwrColor(acwr.status))
                }
                Text(brief.backend.rawValue)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .foregroundStyle(.secondary)
            }

            Text(brief.headline)
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)

            Text(brief.focusAction)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let caution = brief.caution {
                Label(caution, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(BulkheadPalette.marineBrass)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous))
    }

    // MARK: - Health Monitor & Daytime Stress

    private func healthMonitorCard(_ cockpit: BallastCockpitSnapshot) -> some View {
        let monitor = cockpit.healthMonitor
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Health Monitor", systemImage: "waveform.path.ecg.rectangle")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(monitor.status.rawValue.capitalized)
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(monitorColor(monitor.status).opacity(0.18), in: Capsule())
                    .foregroundStyle(monitorColor(monitor.status))
            }

            if !monitor.checks.isEmpty || cockpit.stress != nil {
                let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(monitor.checks) { check in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(checkColor(check.status))
                                    .frame(width: 6, height: 6)
                                Text(shortMetricLabel(check.metric))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Text(formattedCheckValue(check))
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            if let delta = check.deltaFromBaseline {
                                Text(String(format: "%+.1f", delta))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(checkColor(check.status))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    if let stress = cockpit.stress {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(stress.score >= 67 ? Color.red : (stress.score >= 34 ? BulkheadPalette.marineBrass : BulkheadPalette.gaugeEmerald))
                                    .frame(width: 6, height: 6)
                                Text("Stress")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            Text("\(stress.score)")
                                .font(.subheadline.weight(.bold).monospacedDigit())
                            Text(stress.band.capitalized)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous))
    }

    // MARK: - Smart Read-Only Sibling Vessels Row

    private func siblingVesselsRow(_ cockpit: BallastCockpitSnapshot) -> some View {
        HStack(spacing: 10) {
            siblingCard(
                icon: "scalemass.fill",
                tint: BulkheadPalette.gaugeEmerald,
                title: "Body Mass",
                value: cockpit.bodyComposition?.weightKg.map { String(format: "%.1f kg", $0) } ?? "—",
                detail: cockpit.bodyComposition?.bodyFatPercent.map { String(format: "%.1f%% BF", $0) }
                    ?? (cockpit.bodyComposition?.sourceName ?? "Apple Health"),
                siblingName: state.isTareInstalled ? "Tare" : nil,
                scheme: "tare"
            )

            siblingCard(
                icon: "fork.knife",
                tint: BulkheadPalette.marineBrass,
                title: "Nutrition",
                value: cockpit.nutrition?.energyKcal.map { "\(Int($0.rounded())) kcal" } ?? "—",
                detail: cockpit.nutrition?.proteinGrams.map { "\(Int($0.rounded()))g protein" } ?? "Apple Health",
                siblingName: state.isGramInstalled ? "Gram" : nil,
                scheme: "gram"
            )
        }
    }

    private func siblingCard(
        icon: String,
        tint: Color,
        title: String,
        value: String,
        detail: String,
        siblingName: String?,
        scheme: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let siblingName {
                    Button {
                        state.openSiblingVessel(scheme)
                    } label: {
                        Label(siblingName, systemImage: "arrow.up.right")
                            .font(.caption2.weight(.semibold))
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous))
    }

    // MARK: - Unified Timeline & Recent Workouts

    private func timelineSection(_ entries: [TimelineEntry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Timeline")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                    HStack(spacing: 12) {
                        Image(systemName: timelineIcon(entry.kind))
                            .font(.subheadline)
                            .foregroundStyle(timelineTint(entry.kind))
                            .frame(width: 26)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title)
                                .font(.subheadline.weight(.medium))
                            Text(entry.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Text(entry.timestamp.formatted(date: .omitted, time: .shortened))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)

                    if idx < entries.count - 1 {
                        Divider().padding(.leading, 50)
                    }
                }
            }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous))
        }
    }

    private var recentWorkoutsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recent Workouts")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                let items = Array(state.recentWorkouts.prefix(8))
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, workout in
                    CockpitWorkoutRow(
                        workout: workout,
                        isExpanded: expandedWorkoutID == workout.id,
                        onToggle: {
                            withAnimation(.snappy) {
                                expandedWorkoutID = (expandedWorkoutID == workout.id) ? nil : workout.id
                            }
                        }
                    )
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)

                    if idx < items.count - 1 {
                        Divider().padding(.leading, 48)
                    }
                }
            }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous))
        }
    }

    // MARK: - Formatting Helpers

    private func paletteForBand(_ band: ReadinessBand?) -> BulkheadRingPalette {
        switch band {
        case .green, nil: BulkheadRingPalette.gaugeEmerald(for: colorScheme)
        case .yellow: BulkheadRingPalette.marineBrass(for: colorScheme)
        case .red: BulkheadRingPalette.signalCoral(for: colorScheme)
        }
    }

    private func monitorColor(_ status: HealthMonitorStatus) -> Color {
        switch status {
        case .nominal: BulkheadPalette.gaugeEmerald
        case .watch: BulkheadPalette.marineBrass
        case .alert: .red
        }
    }

    private func checkColor(_ status: BiomarkerRangeStatus) -> Color {
        switch status {
        case .inRange: BulkheadPalette.gaugeEmerald
        case .cycleExpected: .indigo
        case .elevated, .depressed: BulkheadPalette.marineBrass
        }
    }

    private func acwrColor(_ status: ACWRStatus) -> Color {
        switch status {
        case .sweetSpot: BulkheadPalette.gaugeEmerald
        case .taper, .calibrating: .secondary
        case .overreaching: BulkheadPalette.marineBrass
        case .spike: .red
        }
    }

    private func shortMetricLabel(_ metric: String) -> String {
        switch metric {
        case "hrv_rmssd": "RMSSD"
        case "hrv_sdnn": "SDNN"
        case "resting_heart_rate": "RHR"
        case "respiratory_rate": "Resp"
        case "wrist_temperature": "Temp"
        case "spo2": "SpO2"
        case "sleeping_breathing_disturbances": "Breathing"
        case "hypertension_event": "BP Event"
        default: metric.uppercased()
        }
    }

    private func formattedCheckValue(_ check: BiomarkerCheck) -> String {
        switch check.metric {
        case "wrist_temperature": String(format: "%.2f°", check.value)
        case "spo2": String(format: "%.0f%%", check.value)
        case "respiratory_rate", "sleeping_breathing_disturbances": String(format: "%.1f", check.value)
        case "hypertension_event": "Alert"
        default: "\(Int(check.value.rounded())) \(check.unit)"
        }
    }

    private func timelineIcon(_ kind: TimelineEntry.Kind) -> String {
        switch kind {
        case .sleep: "bed.double.fill"
        case .workout: "figure.run"
        case .weighIn: "scalemass.fill"
        case .nutrition: "fork.knife"
        case .journal: "book.closed.fill"
        }
    }

    private func timelineTint(_ kind: TimelineEntry.Kind) -> Color {
        switch kind {
        case .sleep: .blue
        case .workout: BulkheadPalette.marineBrass
        case .weighIn: BulkheadPalette.gaugeEmerald
        case .nutrition: .orange
        case .journal: .purple
        }
    }
}

// MARK: - Expandable Workout Split Row

private struct CockpitWorkoutRow: View {
    let workout: WorkoutDeltaRecord
    let isExpanded: Bool
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onToggle) {
                HStack(spacing: 12) {
                    Image(systemName: activityIcon)
                        .font(.title3)
                        .foregroundStyle(BulkheadPalette.gaugeEmerald)
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(workout.brandName ?? workout.activityType.replacingOccurrences(of: "_", with: " ").capitalized)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(workout.start.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(formatDuration(workout.durationSeconds))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                        HStack(spacing: 6) {
                            if let dist = workout.distanceMeters, dist > 0 {
                                Text(String(format: "%.2f km", dist / 1000.0))
                            }
                            if let hr = workout.averageHeartRateBPM {
                                Text("\(Int(hr.rounded())) bpm")
                            }
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        if let pace = workout.paceSecondsPerKilometer {
                            Label(formatPace(pace), systemImage: "speedometer")
                        }
                        if let power = workout.runningPowerAvgWatts {
                            Label("\(Int(power.rounded())) W", systemImage: "bolt.fill")
                        }
                        if let effort = workout.effortScore {
                            Label(String(format: "RPE %.0f/10", effort), systemImage: "flame.fill")
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                    if !workout.heartRateZones.isEmpty {
                        Divider()
                        workoutZoneBars(workout.heartRateZones)
                    }

                    if !workout.segments.isEmpty {
                        Divider()
                        ForEach(Array(workout.segments.enumerated()), id: \.offset) { index, seg in
                            HStack {
                                Text("Lap \(index + 1)")
                                    .font(.caption2.weight(.semibold))
                                    .frame(width: 42, alignment: .leading)
                                Text(formatDuration(seg.durationSeconds))
                                    .font(.caption2.monospacedDigit())
                                Spacer()
                                if let dist = seg.distanceMeters, dist > 0 {
                                    Text(String(format: "%.2f km", dist / 1000.0))
                                        .font(.caption2.monospacedDigit())
                                }
                                if let pace = seg.paceSecondsPerKilometer {
                                    Text(formatPace(pace))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(BulkheadPalette.gaugeEmerald)
                                }
                            }
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    private func workoutZoneBars(_ zones: [WorkoutHeartRateZoneDuration]) -> some View {
        let total = max(1.0, zones.reduce(0.0) { $0 + $1.durationSeconds })
        return VStack(alignment: .leading, spacing: 5) {
            Text("Heart Rate Zones")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(zones, id: \.zoneIndex) { z in
                let fraction = min(1.0, max(0.0, z.durationSeconds / total))
                HStack(spacing: 8) {
                    Text("Z\(z.zoneIndex)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(zoneColor(z.zoneIndex))
                        .frame(width: 22, alignment: .leading)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.08))
                            Capsule()
                                .fill(zoneColor(z.zoneIndex))
                                .frame(width: max(4, geo.size.width * fraction))
                        }
                    }
                    .frame(height: 6)
                    Text(formatDuration(z.durationSeconds))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
            }
        }
    }

    private func zoneColor(_ zone: Int) -> Color {
        switch zone {
        case 1: .cyan
        case 2: BulkheadPalette.gaugeEmerald
        case 3: .yellow
        case 4: BulkheadPalette.marineBrass
        default: .red
        }
    }

    private var activityIcon: String {
        switch workout.activityType {
        case "running": "figure.run"
        case "cycling": "figure.outdoor.cycle"
        case "swimming": "figure.pool.swim"
        case "strength_training", "functional_strength": "dumbbell.fill"
        case "walking", "hiking": "figure.walk"
        default: "figure.mixed.cardio"
        }
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    private func formatPace(_ secondsPerKm: Double) -> String {
        let total = Int(secondsPerKm.rounded())
        return String(format: "%d:%02d/km", total / 60, total % 60)
    }
}

// MARK: - Transparent Formula & Driver Inspector Sheet

private struct ReadinessDetailSheet: View {
    let cockpit: BallastCockpitSnapshot
    let explanation: RecoveryExplanation?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let exp = explanation {
                    Section("Why \(exp.score.map { "\($0)%" } ?? "Unscored")") {
                        Text(exp.headline)
                            .font(.subheadline.weight(.medium))
                        ForEach(exp.drivers) { driver in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: driver.direction == .positive ? "arrow.up.circle.fill" : (driver.direction == .negative ? "arrow.down.circle.fill" : "minus.circle.fill"))
                                    .foregroundStyle(driver.direction == .positive ? BulkheadPalette.gaugeEmerald : (driver.direction == .negative ? BulkheadPalette.marineBrass : .secondary))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(driver.summary)
                                        .font(.caption)
                                    Text(String(format: "Impact %+.1f pts", driver.impactPoints))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if let sleep = cockpit.sleep {
                    Section("Sleep Breakdown") {
                        LabeledContent("Duration", value: String(format: "%.1fh / %.1fh need", sleep.totalHours, sleep.targetNeedHours))
                        LabeledContent("Rolling Sleep Debt", value: String(format: "%+.1fh", sleep.sleepDebtHours))
                        if let rest = sleep.restorativePercent {
                            LabeledContent("Restorative (Deep + REM)", value: String(format: "%.1f%%", rest))
                        }
                        if let eff = sleep.efficiencyPercent {
                            LabeledContent("Efficiency", value: String(format: "%.1f%%", eff))
                        }
                        if let drift = sleep.bedtimeConsistencyMinutes {
                            LabeledContent("Bedtime Drift (14d)", value: String(format: "±%.0f min", drift))
                        }
                    }
                }

                Section("Strain & Energy Bank") {
                    LabeledContent("Cardio Strain", value: String(format: "%.1f / 21 (%d/100)", cockpit.strain.whoopScale, cockpit.strain.score))
                    LabeledContent("Optimal Target", value: String(format: "%.1f–%.1f / 21", cockpit.strain.targetRange.minWhoopScale, cockpit.strain.targetRange.maxWhoopScale))
                    LabeledContent("Energy Bank", value: "\(cockpit.energyBank.currentLevel)% (start \(cockpit.energyBank.morningStartLevel)%, -\(cockpit.energyBank.strainDrain) strain, -\(cockpit.energyBank.stressDrain) stress)")
                }

                Section("Health Monitor") {
                    Text(cockpit.healthMonitor.headline)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(cockpit.healthMonitor.checks) { check in
                        LabeledContent(check.metric.replacingOccurrences(of: "_", with: " ").capitalized) {
                            Text("\(String(format: "%.1f", check.value)) \(check.unit) · \(check.status.rawValue)")
                                .font(.caption.monospacedDigit())
                        }
                    }
                }
            }
            .navigationTitle("Score Breakdown")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Ephemeral Single-Turn Ask Ballast Sheet (Zero Memory / Zero Harness)

private struct AskBallastSheet: View {
    @Bindable var state: BallastAppState
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var answer: BallastEphemeralAnswer?
    @State private var isThinking = false

    private let quickPrompts = [
        "Why is my recovery what it is today?",
        "How hard should I train today?",
        "Which journal habits hurt my HRV most?"
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("Ask about today's recovery, sleep, or habits", text: $question)
                            .submitLabel(.send)
                            .onSubmit { runAsk() }
                        Button {
                            runAsk()
                        } label: {
                            Image(systemName: isThinking ? "hourglass" : "arrow.up.circle.fill")
                                .font(.title3)
                        }
                        .disabled(isThinking || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } header: {
                    Text("Ephemeral Q&A · \(state.config.aiMode.displayName)")
                } footer: {
                    Text("Stateless single-turn check backed by Ballast tools (clears on close). For multi-month coaching with full life context, connect your own agent via Telegraph MCP.")
                }

                Section("Quick Checks") {
                    ForEach(quickPrompts, id: \.self) { prompt in
                        Button(prompt) {
                            question = prompt
                            runAsk()
                        }
                        .font(.subheadline)
                    }
                }

                if let answer {
                    Section("Answer · \(answer.backend.rawValue)") {
                        Text(answer.answer)
                            .font(.subheadline)
                    }
                }
            }
            .navigationTitle("Ask Ballast")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func runAsk() {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isThinking else { return }
        isThinking = true
        Task {
            answer = await state.askBoundedQuestion(q)
            isThinking = false
        }
    }
}
