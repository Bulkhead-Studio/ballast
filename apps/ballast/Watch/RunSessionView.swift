// RunSessionView — Phone-less cardio launcher and Apple-Fitness-style Watch workout cockpit.
// INVARIANT: Selecting a goal never starts recording silently without a tap. Finish is a separate confirmed action.
// WHY: Full live run metrics, zones, target coaching, splits, controls, and media stay on wrist with zero phone dependency.
import SwiftUI
import HealthKit
import WatchKit
import BulkheadHealth

struct RunStartView: View {
    let state: WatchState
    @AppStorage("run.route") private var route = false
    @AppStorage("run.autoPause") private var autoPause = true
    @AppStorage("run.voiceCues") private var voiceCues = false
    @State private var showSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !state.runs.isEmpty {
                Text("Today")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .padding(.horizontal, 4)

                ForEach(state.runs) { plan in
                    Button {
                        Task { await state.startRun(plan: plan, includeRoute: route) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: plan.symbolName)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.mint)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(plan.title)
                                    .font(.headline)
                                    .lineLimit(2)
                                Text(plan.shortSummary)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.mint.opacity(0.24))
                }
            }

            Text("Quick Start")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .padding(.horizontal, 4)
                .padding(.top, state.runs.isEmpty ? 0 : 4)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                quickTile("Run", symbol: "figure.run", tint: .mint) {
                    await state.startCardio(plan: nil, includeRoute: route, activityType: .running, locationType: .outdoor)
                }
                quickTile("Treadmill", symbol: "figure.run.treadmill", tint: .green) {
                    await state.startCardio(plan: nil, includeRoute: false, activityType: .running, locationType: .indoor)
                }
                quickTile("Ride", symbol: "bicycle", tint: .cyan) {
                    await state.startCardio(plan: nil, includeRoute: route, activityType: .cycling, locationType: .outdoor)
                }
                quickTile("Walk", symbol: "figure.walk", tint: .teal) {
                    await state.startCardio(plan: nil, includeRoute: route, activityType: .walking, locationType: .outdoor)
                }
            }

            Button {
                Task { await state.startCardio(plan: nil, includeRoute: false, activityType: .swimming, locationType: .indoor) }
            } label: {
                Label("Pool Swim", systemImage: "figure.pool.swim")
                    .font(.footnote.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.blue)

            if !state.upcomingPlans.isEmpty {
                Text("This Week")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .padding(.horizontal, 4)
                    .padding(.top, 4)

                ForEach(state.upcomingPlans.prefix(4)) { plan in
                    Button {
                        Task { await state.startRun(plan: plan, includeRoute: route) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: plan.symbolName)
                                .font(.caption)
                                .foregroundStyle(.mint)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(plan.title).font(.footnote.weight(.medium)).lineLimit(1)
                                Text(Self.upcomingSubtitle(plan))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }

            Button {
                showSettings.toggle()
            } label: {
                HStack {
                    Text("Run Options")
                        .font(.caption.weight(.medium))
                    Spacer(minLength: 0)
                    Image(systemName: showSettings ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 4)
            .padding(.top, 2)

            if showSettings {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Save GPS route", isOn: $route).font(.caption)
                    Toggle("Auto-pause", isOn: $autoPause).font(.caption)
                    Toggle("Voice cues", isOn: $voiceCues).font(.caption)
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private func quickTile(_ label: String, symbol: String, tint: Color, action: @escaping () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(tint)
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .buttonStyle(.bordered)
        .tint(tint)
    }

    private static func upcomingSubtitle(_ plan: WatchRunPlan) -> String {
        let dayLabel: String
        switch plan.dayOffset() {
        case 1: dayLabel = "Tomorrow"
        default: dayLabel = String(plan.day.suffix(5))
        }
        return "\(dayLabel) · \(plan.shortSummary)"
    }
}

struct RunSessionView: View {
    let recorder: RunRecorder
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @State private var horizontalPage = 1
    @State private var metricPage = 0
    @State private var confirmFinish = false
    @State private var confirmDiscard = false

    private var metrics: RunMetrics { recorder.metrics }

    var body: some View {
        Group {
            if let record = recorder.record {
                if recorder.busy {
                    ProgressView(record.saving ? "Saving…" : "Starting…")
                } else {
                    TabView(selection: $horizontalPage) {
                        controlsPage(record: record)
                            .tag(0)

                        metricsPager(record: record)
                            .tag(1)

                        NowPlayingView()
                            .tag(2)
                    }
                    .tabViewStyle(.page(indexDisplayMode: isLuminanceReduced ? .never : .automatic))
                }
            } else {
                ProgressView()
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
    }

    // MARK: - Page 0: Controls (Apple Fitness 2x2 Grid)

    private func controlsPage(record: WatchRunRecord) -> some View {
        ScrollView {
            VStack(spacing: 8) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    controlTile(
                        title: metrics.paused ? "Resume" : "Pause",
                        symbol: metrics.paused ? "play.fill" : "pause.fill",
                        tint: metrics.paused ? .mint : .orange
                    ) {
                        recorder.togglePause()
                    }

                    controlTile(title: "End", symbol: "xmark", tint: .red) {
                        confirmFinish = true
                    }

                    controlTile(title: "Lap", symbol: "flag.fill", tint: .blue) {
                        recorder.markSegment()
                        horizontalPage = 1
                    }
                    .disabled(metrics.paused)

                    controlTile(title: "Lock", symbol: "drop.fill", tint: .cyan) {
                        recorder.enableWaterLock()
                        horizontalPage = 1
                    }
                }

                if record.current != nil {
                    Button {
                        recorder.advance(manual: true)
                        horizontalPage = 1
                    } label: {
                        Label("Next Step", systemImage: "forward.end.fill")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(metrics.paused)
                }

                if recorder.routeIssue {
                    Label("GPS route off", systemImage: "location.slash")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Button("Discard", role: .destructive) { confirmDiscard = true }
                    .font(.caption2)
            }
            .padding(.horizontal, 4)
        }
        .confirmationDialog("Finish and save workout?", isPresented: $confirmFinish) {
            Button("Save to Apple Health") { Task { await recorder.finish() } }
            Button("Discard Workout", role: .destructive) { recorder.discard() }
        }
        .confirmationDialog("Delete this workout?", isPresented: $confirmDiscard) {
            Button("Discard Workout", role: .destructive) { recorder.discard() }
        }
    }

    private func controlTile(title: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.title3.weight(.bold))
                Text(title)
                    .font(.caption2.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 54)
        }
        .buttonStyle(.borderedProminent)
        .tint(tint)
    }

    // MARK: - Page 1: Vertical Crown Metric Pages

    private func metricsPager(record: WatchRunRecord) -> some View {
        ZStack(alignment: .top) {
            TabView(selection: $metricPage) {
                primaryCockpitPage(record: record)
                    .tag(0)

                heartRateZonePage()
                    .tag(1)

                if record.plan != nil {
                    structuredTargetPage(record: record)
                        .tag(2)
                }

                splitsAndEffortPage()
                    .tag(3)

                if hasRunningFormMetrics {
                    runningFormPage()
                        .tag(4)
                }
            }
            .tabViewStyle(.verticalPage)

            if let split = recorder.splitBanner, !isLuminanceReduced {
                splitToast(split)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: recorder.splitBanner?.index)
    }

    private func primaryCockpitPage(record: WatchRunRecord) -> some View {
        ZStack {
            WatchAmbientBackground(tint: metrics.paused ? .orange : .mint)

            VStack(alignment: .leading, spacing: 4) {
                // Elapsed clock + activity pill
                HStack(alignment: .center) {
                    if metrics.paused || isLuminanceReduced {
                        Text(RunMetrics.durationClock(metrics.seconds))
                            .foregroundStyle(metrics.paused ? .orange : .yellow)
                    } else {
                        let start = Date.now.addingTimeInterval(-metrics.seconds)
                        Text(timerInterval: start...Date.distantFuture, countsDown: false)
                            .foregroundStyle(.yellow)
                    }
                    Spacer(minLength: 4)
                    if metrics.paused {
                        Text(metrics.autoPaused == true ? "AUTO" : "PAUSED")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.22), in: Capsule())
                            .foregroundStyle(.orange)
                    } else if !isLuminanceReduced {
                        Image(systemName: metrics.symbolName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.mint)
                            .padding(5)
                            .background(Color.mint.opacity(0.16), in: Circle())
                    }
                }
                .font(.system(.title3, design: .rounded).weight(.semibold))

                // Hero Distance
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    if metrics.resolvedActivity == "swimming" {
                        Text("\(Int(metrics.metres.rounded()))")
                            .font(.system(size: 36, weight: .bold, design: .rounded))
                        Text("m").font(.headline).foregroundStyle(.secondary)
                    } else {
                        Text(metrics.distance)
                            .font(.system(size: 36, weight: .bold, design: .rounded))
                        Text("km").font(.headline).foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.mint)

                // Symmetrical 2-column Pace / Avg grid
                if metrics.resolvedActivity == "cycling" {
                    HStack(spacing: 8) {
                        cockpitMetricCol(label: "SPEED", value: metrics.speedKmh, unit: "km/h")
                        cockpitMetricCol(label: "AVG", value: metrics.avgSpeedKmh, unit: "km/h")
                    }
                } else if metrics.resolvedActivity != "swimming" {
                    HStack(spacing: 8) {
                        cockpitMetricCol(label: "PACE", value: metrics.pace, unit: "/km")
                        cockpitMetricCol(label: "AVG", value: metrics.avgPace, unit: "/km")
                    }
                }

                // Rounded HR + Zone pill
                HStack(spacing: 6) {
                    HStack(spacing: 3) {
                        Text(metrics.bpm.map { "\(Int($0.rounded()))" } ?? "––")
                            .font(.system(.callout, design: .rounded).bold())
                            .foregroundStyle(.white)
                        Image(systemName: "heart.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }

                    if let zone = metrics.hrZone {
                        Rectangle()
                            .fill(Color.white.opacity(0.18))
                            .frame(width: 1, height: 12)
                        Text("ZONE \(zone)")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(WatchPalette.zoneColor(zone))
                        Spacer(minLength: 2)
                        if !isLuminanceReduced {
                            zoneStrip(activeZone: zone)
                        }
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(WatchPalette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                // Compact Interval / Target Strip
                if let stepTitle = metrics.stepTitle {
                    HStack(spacing: 4) {
                        if let guidance = metrics.guidance {
                            Circle()
                                .fill(WatchPalette.guidanceColor(guidance))
                                .frame(width: 6, height: 6)
                        }
                        Text(stepTitle).lineLimit(1)
                        Spacer(minLength: 2)
                        if let remaining = metrics.stepRemaining {
                            Text(remaining).fontWeight(.semibold).foregroundStyle(.white)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 2)
                } else if record.plan != nil {
                    Label("Goal reached", systemImage: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.mint)
                        .padding(.horizontal, 2)
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 14)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.72)
        }
    }

    private func cockpitMetricCol(label: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label)
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(.title3, design: .rounded).bold())
                    .foregroundStyle(.white)
                Text(unit)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func heartRateZonePage() -> some View {
        let activeZone = metrics.hrZone
        let accent = activeZone.map(WatchPalette.zoneColor) ?? .mint
        return ZStack {
            WatchAmbientBackground(tint: accent, ringHalo: true)

            VStack(spacing: 4) {
                HeartRateZoneDial(
                    bpm: metrics.bpm,
                    zone: activeZone,
                    zoneProgress: metrics.hrZoneProgress
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack(spacing: 0) {
                    VStack(spacing: 1) {
                        Text("IN ZONE")
                            .font(.system(size: 8.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.secondary)
                        Text(metrics.currentZoneSeconds.map(RunMetrics.durationClock) ?? "0:00")
                            .font(.system(.footnote, design: .rounded).bold())
                            .foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity)

                    Rectangle()
                        .fill(Color.white.opacity(0.16))
                        .frame(width: 1, height: 22)

                    VStack(spacing: 1) {
                        Text("AVG HR")
                            .font(.system(size: 8.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.secondary)
                        Text(metrics.avgBPM.map { "\(Int($0.rounded()))" } ?? "––")
                            .font(.system(.footnote, design: .rounded).bold())
                            .foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.vertical, 6)
                .background(WatchPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 14)
            .monospacedDigit()
        }
    }

    private func structuredTargetPage(record: WatchRunRecord) -> some View {
        let accent = metrics.guidance.map(WatchPalette.guidanceColor) ?? .mint
        return ZStack {
            WatchAmbientBackground(tint: accent, ringHalo: true)

            VStack(spacing: 4) {
                if let step = record.current {
                    HStack {
                        Text(step.displayName ?? "Step \(record.index + 1)")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("\(record.index + 1)/\(max(1, record.totalSteps))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    TargetPaceDial(
                        remaining: metrics.stepRemaining ?? "Open",
                        guidance: metrics.guidance,
                        rangeLabel: metrics.targetRange ?? Self.staticTargetLabel(for: step),
                        gaugePosition: metrics.gaugePosition
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    HStack(spacing: 4) {
                        Text(record.nextStep != nil ? "Next:" : "Final step")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                        if let next = record.nextStep {
                            Text(next.displayName ?? Self.stepDurationHint(next))
                                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 8)
                    .background(WatchPalette.surface, in: Capsule())
                } else {
                    Spacer()
                    Label("Goal Reached", systemImage: "checkmark.seal.fill")
                        .font(.headline)
                        .foregroundStyle(.mint)
                    Text("Swipe right to end & save, or keep going.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 14)
            .monospacedDigit()
        }
    }

    private var hasRunningFormMetrics: Bool {
        metrics.resolvedActivity == "running" && (
            metrics.powerWatts != nil || metrics.strideLengthMeters != nil ||
                metrics.groundContactTimeMs != nil || metrics.verticalOscillationCm != nil
        )
    }

    private func splitsAndEffortPage() -> some View {
        let items = splitsEffortItems()
        let powerSeries = metrics.powerHistory ?? []
        let elevSeries = metrics.elevationHistory ?? []
        return ZStack {
            Color.black.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Splits & Effort")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)

                    if items.isEmpty && (isLuminanceReduced || (powerSeries.count < 3 && elevSeries.count < 3)) {
                        Text("Live splits, cadence, calories, and elevation appear as you move.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 16)
                    } else {
                        if !items.isEmpty {
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], alignment: .leading, spacing: 6) {
                                ForEach(items, id: \.label) { item in
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.label)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        Text(item.value)
                                            .font(.system(.callout, design: .rounded).bold())
                                            .foregroundStyle(item.tint)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.75)
                                    }
                                }
                            }
                        }

                        if !isLuminanceReduced, powerSeries.count >= 3, let watts = metrics.powerWatts {
                            MiniSparkline(
                                title: "Power",
                                currentLabel: "\(Int(watts.rounded())) W",
                                values: powerSeries,
                                tint: .orange
                            )
                        }

                        if !isLuminanceReduced, elevSeries.count >= 3 {
                            let gain = Int((metrics.elevationGainMeters ?? 0).rounded())
                            MiniSparkline(
                                title: "Elevation",
                                currentLabel: gain > 0 ? "+\(gain) m" : "\(Int((elevSeries.last ?? 0).rounded())) m",
                                values: elevSeries,
                                tint: .green
                            )
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .padding(.bottom, 16)
                .monospacedDigit()
            }
        }
    }

    private func runningFormPage() -> some View {
        var cells: [MetricCell] = []
        if let watts = metrics.powerWatts {
            cells.append(.init(label: "Power", value: "\(Int(watts.rounded())) W", tint: .orange))
        }
        if let cadence = metrics.cadenceSPM {
            let unit = metrics.resolvedActivity == "cycling" ? "rpm" : "spm"
            cells.append(.init(label: "Cadence", value: "\(Int(cadence.rounded())) \(unit)", tint: .mint))
        }
        if let stride = metrics.strideLengthMeters {
            cells.append(.init(label: "Stride", value: String(format: "%.2f m", stride), tint: .cyan))
        }
        if let gct = metrics.groundContactTimeMs {
            cells.append(.init(label: "GCT", value: "\(Int(gct.rounded())) ms", tint: .yellow))
        }
        if let osc = metrics.verticalOscillationCm {
            cells.append(.init(label: "Vert Osc", value: String(format: "%.1f cm", osc), tint: .primary))
        }
        return metricGridPage(
            title: "Running Form",
            emptyMessage: "Power, stride, ground contact time, and vertical oscillation appear while running.",
            items: cells
        )
    }

    private func metricGridPage(title: String, emptyMessage: String, items: [MetricCell]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            if items.isEmpty {
                Spacer()
                Text(emptyMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(items, id: \.label) { item in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.label)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(item.value)
                                .font(.system(.callout, design: .rounded).bold())
                                .foregroundStyle(item.tint)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .monospacedDigit()
    }

    private struct MetricCell {
        let label: String
        let value: String
        let tint: Color
    }

    private func splitsEffortItems() -> [MetricCell] {
        var cells: [MetricCell] = []
        if metrics.resolvedActivity == "cycling" {
            if metrics.avgSpeed != nil {
                cells.append(.init(label: "Avg Speed", value: "\(metrics.avgSpeedKmh) km/h", tint: .mint))
            }
            if let watts = metrics.powerWatts {
                cells.append(.init(label: "Power", value: "\(Int(watts.rounded())) W", tint: .orange))
            }
        } else if metrics.resolvedActivity != "swimming" {
            if metrics.avgSpeed != nil {
                cells.append(.init(label: "Avg Pace", value: "\(metrics.avgPace) /km", tint: .mint))
            }
            if metrics.currentLapPaceSecondsPerKm != nil {
                cells.append(.init(label: "Lap Pace", value: "\(metrics.lapPace) /km", tint: .yellow))
            }
        }
        if let splitIdx = metrics.lastSplitIndex {
            let label = metrics.lastSplitIsManual == true ? "Seg \(splitIdx)" : (metrics.resolvedActivity == "swimming" ? "Lap \(splitIdx)" : "Km \(splitIdx)")
            if metrics.resolvedActivity == "cycling", let mps = metrics.lastSplitSpeedMetersPerSecond, mps > 0.1 {
                cells.append(.init(label: label, value: String(format: "%.1f km/h", mps * 3.6), tint: .cyan))
            } else if metrics.resolvedActivity == "swimming", let dur = metrics.lastSplitDurationSeconds {
                cells.append(.init(label: label, value: RunMetrics.clock(dur), tint: .cyan))
            } else if let splitPace = metrics.lastSplitPaceSecondsPerKm {
                cells.append(.init(label: label, value: RunMetrics.clock(splitPace), tint: .cyan))
            }
        }
        if let cadence = metrics.cadenceSPM {
            let unit = metrics.resolvedActivity == "cycling" ? "rpm" : "spm"
            cells.append(.init(label: "Cadence", value: "\(Int(cadence.rounded())) \(unit)", tint: .primary))
        }
        if let kcal = metrics.activeKcal, kcal >= 1 {
            cells.append(.init(label: "Active", value: "\(Int(kcal.rounded())) kcal", tint: .pink))
        }
        if let elev = metrics.elevationGainMeters, elev >= 1 {
            cells.append(.init(label: "Elev Gain", value: "+\(Int(elev.rounded())) m", tint: .green))
        }
        return cells
    }

    private func zoneStrip(activeZone: Int) -> some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { z in
                Capsule()
                    .fill(WatchPalette.zoneColor(z).opacity(z == activeZone ? 1.0 : 0.22))
                    .frame(height: z == activeZone ? 6 : 4)
            }
        }
        .frame(maxWidth: 44)
    }

    private func splitToast(_ split: RunSplit) -> some View {
        let prefix = split.isManual ? "Seg \(split.index)" : (metrics.resolvedActivity == "swimming" ? "Lap \(split.displayNumber)" : "Km \(split.displayNumber)")
        return HStack(spacing: 6) {
            Text(prefix)
                .fontWeight(.bold)
                .foregroundStyle(.mint)
            if metrics.resolvedActivity == "cycling", let mps = split.speedMetersPerSecond, mps > 0.1 {
                Text(String(format: "%.1f km/h", mps * 3.6))
            } else if let pace = split.paceSecondsPerKm, metrics.resolvedActivity != "swimming" {
                Text(RunMetrics.clock(pace) + "/km")
            } else {
                Text(RunMetrics.clock(split.durationSeconds))
            }
            if let hr = split.averageBPM {
                Text("\(Int(hr.rounded()))♥").foregroundStyle(.red)
            }
        }
        .font(.caption2.monospacedDigit())
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.top, 2)
    }

    private static func staticTargetLabel(for step: PlannedWorkoutStep) -> String? {
        guard let kind = step.alertKind else { return nil }
        switch kind {
        case .heartRateZone:
            guard let raw = step.alertMin ?? step.alertMax else { return nil }
            return "Zone \(Int(raw.rounded()))"
        case .heartRateRange:
            guard let low = step.alertMin, let high = step.alertMax else { return nil }
            return "\(Int(low.rounded()))–\(Int(high.rounded())) bpm"
        case .paceRangeSecondsPerKm:
            guard let a = step.alertMin, let b = step.alertMax else { return nil }
            let fast = min(a, b), slow = max(a, b)
            return fast == slow ? "\(RunMetrics.clock(fast)) /km" : "\(RunMetrics.clock(fast))–\(RunMetrics.clock(slow)) /km"
        case .powerRangeWatts:
            guard let low = step.alertMin, let high = step.alertMax else { return nil }
            return "\(Int(low.rounded()))–\(Int(high.rounded())) W"
        case .cadenceRange:
            guard let low = step.alertMin, let high = step.alertMax else { return nil }
            return "\(Int(low.rounded()))–\(Int(high.rounded())) spm"
        }
    }

    private static func stepDurationHint(_ step: PlannedWorkoutStep) -> String {
        switch step.goalKind {
        case .timeSeconds: RunMetrics.clock(step.goalValue ?? 0)
        case .distanceMeters: "\(Int((step.goalValue ?? 0).rounded())) m"
        case .energyKcal: "\(Int((step.goalValue ?? 0).rounded())) kcal"
        case .open: "Open"
        }
    }
}
