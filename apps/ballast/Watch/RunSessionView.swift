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

                if record.plan != nil {
                    structuredTargetPage(record: record)
                        .tag(1)
                }

                splitsAndEffortPage()
                    .tag(2)

                if hasRunningFormMetrics {
                    runningFormPage()
                        .tag(3)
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
        VStack(alignment: .leading, spacing: 2) {
            // Elapsed clock row
            HStack(alignment: .firstTextBaseline) {
                if metrics.paused || isLuminanceReduced {
                    Text(RunMetrics.durationClock(metrics.seconds))
                        .foregroundStyle(metrics.paused ? .orange : .yellow)
                } else {
                    let start = Date.now.addingTimeInterval(-metrics.seconds)
                    Text(timerInterval: start...Date.distantFuture, countsDown: false)
                        .foregroundStyle(.yellow)
                }
                Spacer(minLength: 2)
                if metrics.paused {
                    Text(metrics.autoPaused == true ? "AUTO" : "PAUSED")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.orange)
                } else if !isLuminanceReduced {
                    Image(systemName: metrics.symbolName)
                        .font(.caption)
                        .foregroundStyle(.mint)
                }
            }
            .font(.system(.title3, design: .rounded).weight(.semibold))

            // Hero Distance
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                if metrics.resolvedActivity == "swimming" {
                    Text("\(Int(metrics.metres.rounded()))")
                        .font(.system(.largeTitle, design: .rounded).bold())
                    Text("m").font(.headline).foregroundStyle(.secondary)
                } else {
                    Text(metrics.distance)
                        .font(.system(.largeTitle, design: .rounded).bold())
                    Text("km").font(.headline).foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(.mint)

            // Current Pace / Speed + Average
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if metrics.resolvedActivity == "cycling" {
                    Text(metrics.speedKmh).font(.system(.title2, design: .rounded).bold())
                    Text("km/h").font(.caption).foregroundStyle(.secondary)
                    if metrics.avgSpeed != nil {
                        Spacer(minLength: 2)
                        Text("Avg \(metrics.avgSpeedKmh)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else if metrics.resolvedActivity != "swimming" {
                    Text(metrics.pace).font(.system(.title2, design: .rounded).bold())
                    Text("/km").font(.caption).foregroundStyle(.secondary)
                    if metrics.avgSpeed != nil {
                        Spacer(minLength: 2)
                        Text("Avg \(metrics.avgPace)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Heart Rate + 5-Zone Bar
            HStack(spacing: 6) {
                if let bpm = metrics.bpm {
                    HStack(spacing: 2) {
                        Text(bpm.formatted(.number.precision(.fractionLength(0))))
                            .font(.system(.title3, design: .rounded).bold())
                        Image(systemName: "heart.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                } else {
                    Text("–– ♥").font(.title3).foregroundStyle(.secondary)
                }

                if let zone = metrics.hrZone {
                    Text("Z\(zone)")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Self.zoneColor(zone).opacity(isLuminanceReduced ? 0.15 : 0.28), in: Capsule())
                        .foregroundStyle(Self.zoneColor(zone))

                    if !isLuminanceReduced {
                        zoneStrip(activeZone: zone)
                    }
                }
            }
            .padding(.top, 2)

            // Compact Interval / Target Strip
            if let stepTitle = metrics.stepTitle {
                HStack(spacing: 4) {
                    if let guidance = metrics.guidance {
                        Circle()
                            .fill(Self.guidanceColor(guidance))
                            .frame(width: 6, height: 6)
                    }
                    Text(stepTitle).lineLimit(1)
                    Spacer(minLength: 2)
                    if let remaining = metrics.stepRemaining {
                        Text(remaining).fontWeight(.semibold)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            } else if record.plan != nil {
                Label("Goal reached", systemImage: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.mint)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.72)
    }

    private func structuredTargetPage(record: WatchRunRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let step = record.current {
                HStack {
                    Text(step.displayName ?? "Step \(record.index + 1)")
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(record.index + 1)/\(max(1, record.totalSteps))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if let remaining = metrics.stepRemaining {
                    Text(remaining)
                        .font(.system(.title, design: .rounded).bold())
                        .foregroundStyle(.mint)
                } else {
                    Text("Open step")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.mint)
                }

                if let range = metrics.targetRange {
                    targetGaugeView(
                        range: range,
                        guidance: metrics.guidance ?? "inZone",
                        position: metrics.gaugePosition ?? 0.5
                    )
                } else if let fallbackTarget = Self.staticTargetLabel(for: step) {
                    Text("Target \(fallbackTarget)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 2)

                if let next = record.nextStep {
                    Text("Next: \(next.displayName ?? Self.stepDurationHint(next))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("Final step")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                Spacer()
                Label("Goal Reached", systemImage: "checkmark.seal.fill")
                    .font(.headline)
                    .foregroundStyle(.mint)
                Text("Swipe right to end & save, or keep going.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .monospacedDigit()
    }

    private func targetGaugeView(range: String, guidance: String, position: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(Self.guidanceTitle(guidance))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Self.guidanceColor(guidance))
                Spacer(minLength: 2)
                Text(range)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            GeometryReader { geo in
                let w = max(20, geo.size.width)
                let clamped = max(0.04, min(0.96, position))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.25))
                        .frame(height: 8)
                    Capsule()
                        .fill(Color.mint.opacity(isLuminanceReduced ? 0.35 : 0.65))
                        .frame(width: w * 0.50, height: 8)
                        .offset(x: w * 0.25)
                    Circle()
                        .fill(Self.guidanceColor(guidance))
                        .frame(width: 12, height: 12)
                        .offset(x: w * clamped - 6)
                }
            }
            .frame(height: 14)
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
        return metricGridPage(
            title: "Splits & Effort",
            emptyMessage: "Live splits, cadence, calories, and elevation appear as you move.",
            items: items
        )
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
                    .fill(Self.zoneColor(z).opacity(z == activeZone ? 1.0 : 0.22))
                    .frame(height: z == activeZone ? 6 : 4)
            }
        }
        .frame(maxWidth: 56)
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

    private static func zoneColor(_ zone: Int) -> Color {
        switch zone {
        case 1: .blue
        case 2: .mint
        case 3: .yellow
        case 4: .orange
        default: .red
        }
    }

    private static func guidanceColor(_ guidance: String) -> Color {
        switch guidance {
        case "speedUp": .cyan
        case "slowDown": .orange
        default: .mint
        }
    }

    private static func guidanceTitle(_ guidance: String) -> String {
        switch guidance {
        case "speedUp": "Speed Up"
        case "slowDown": "Slow Down"
        default: "In Zone"
        }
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
