// WatchDials — Bevel-inspired OLED dials, Hevy Crown editors, Liftin' barbell plate sheets, and sparklines.
// INVARIANT: Pure black OLED base with subtle tinted halo only (no white haze); respects Always-On luminance reduction.
// WHY: Keeps live cardio and strength screens legible at a glance with zero pager-dot overlap or polling timers.

import BulkheadHealth
import SwiftUI
import WatchKit

enum WatchPalette {
    static let warmBrass = Color(red: 0.78, green: 0.62, blue: 0.36)
    static let surface = Color(white: 0.11)
    static let surfaceBorder = Color(white: 0.22)

    static func zoneColor(_ zone: Int) -> Color {
        switch zone {
        case 1: .blue
        case 2: .mint
        case 3: .yellow
        case 4: .orange
        default: .red
        }
    }

    static func guidanceColor(_ guidance: String) -> Color {
        switch guidance {
        case "speedUp": .cyan
        case "slowDown": .orange
        default: .mint
        }
    }

    static func guidanceTitle(_ guidance: String) -> String {
        switch guidance {
        case "speedUp": "SPEED UP"
        case "slowDown": "SLOW DOWN"
        default: "IN ZONE"
        }
    }

    static func plateColor(_ color: BarbellPlateColor) -> Color {
        switch color {
        case .red: Color(red: 0.90, green: 0.23, blue: 0.23)
        case .blue: Color(red: 0.18, green: 0.50, blue: 0.96)
        case .yellow: Color(red: 0.96, green: 0.76, blue: 0.14)
        case .green: Color(red: 0.16, green: 0.72, blue: 0.38)
        case .white: Color(white: 0.92)
        case .black: Color(white: 0.28)
        case .silver: Color(white: 0.68)
        }
    }
}

/// Deep OLED black backdrop with a subtle edge-only colored glow so white numerals retain peak contrast.
struct WatchAmbientBackground: View {
    let tint: Color
    var ringHalo: Bool = false
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        ZStack {
            Color.black
            if !isLuminanceReduced {
                if ringHalo {
                    RadialGradient(
                        stops: [
                            .init(color: Color.black, location: 0.0),
                            .init(color: Color.black, location: 0.34),
                            .init(color: tint.opacity(0.18), location: 0.58),
                            .init(color: tint.opacity(0.05), location: 0.80),
                            .init(color: Color.clear, location: 1.0)
                        ],
                        center: .center,
                        startRadius: 2,
                        endRadius: 96
                    )
                } else {
                    RadialGradient(
                        stops: [
                            .init(color: tint.opacity(0.16), location: 0.0),
                            .init(color: tint.opacity(0.06), location: 0.45),
                            .init(color: Color.clear, location: 0.95)
                        ],
                        center: .top,
                        startRadius: 4,
                        endRadius: 115
                    )
                }
            }
        }
        .ignoresSafeArea()
    }
}

private struct WatchArcShape: Shape {
    let startAngle: Angle
    let endAngle: Angle

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        var path = Path()
        path.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        return path
    }
}

/// 250-degree 5-segment radial heart-rate zone dial with live indicator dot.
struct HeartRateZoneDial: View {
    let bpm: Double?
    let zone: Int?
    let zoneProgress: Double?
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    private let startDeg: Double = 145
    private let totalSweep: Double = 250
    private let gapDeg: Double = 5

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let radius = max(1, (side - 14) / 2)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let segSweep = (totalSweep - gapDeg * 4) / 5

            ZStack {
                ForEach(1...5, id: \.self) { z in
                    let segStart = startDeg + Double(z - 1) * (segSweep + gapDeg)
                    let segEnd = segStart + segSweep
                    let isActive = zone == z
                    WatchArcShape(startAngle: .degrees(segStart), endAngle: .degrees(segEnd))
                        .stroke(
                            WatchPalette.zoneColor(z).opacity(isActive ? 1.0 : (isLuminanceReduced ? 0.14 : 0.24)),
                            style: StrokeStyle(lineWidth: isActive ? 9 : 6, lineCap: .round)
                        )
                        .frame(width: radius * 2, height: radius * 2)
                }

                if let zone, (1...5).contains(zone) {
                    let segStart = startDeg + Double(zone - 1) * (segSweep + gapDeg)
                    let clamped = max(0.05, min(0.95, zoneProgress ?? 0.5))
                    let dotDeg = segStart + segSweep * clamped
                    let rad = dotDeg * .pi / 180
                    let x = center.x + cos(rad) * radius
                    let y = center.y + sin(rad) * radius
                    Circle()
                        .fill(Color.white)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().stroke(Color.black, lineWidth: 1.8))
                        .position(x: x, y: y)
                }

                VStack(spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(bpm.map { "\(Int($0.rounded()))" } ?? "––")
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .monospacedDigit()
                        Image(systemName: "heart.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                    Text(zone.map { "ZONE \($0)" } ?? "HEART RATE")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .tracking(0.6)
                        .foregroundStyle(zone.map(WatchPalette.zoneColor) ?? .secondary)
                }
                .offset(y: 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// 210-degree 3-zone speedometer dial (Slow / In Zone / Fast) for structured run/ride targets.
struct TargetPaceDial: View {
    let remaining: String
    let guidance: String?
    let rangeLabel: String?
    let gaugePosition: Double?
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    private let startDeg: Double = 165
    private let totalSweep: Double = 210
    private let gapDeg: Double = 5

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let radius = max(1, (side - 14) / 2)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let usable = totalSweep - gapDeg * 2
            let slowSweep = usable * 0.25
            let inZoneSweep = usable * 0.50
            let fastSweep = usable * 0.25

            let slowStart = startDeg
            let inZoneStart = slowStart + slowSweep + gapDeg
            let fastStart = inZoneStart + inZoneSweep + gapDeg
            let activeGuidance = guidance ?? "inZone"

            ZStack {
                WatchArcShape(startAngle: .degrees(slowStart), endAngle: .degrees(slowStart + slowSweep))
                    .stroke(
                        Color.cyan.opacity(activeGuidance == "speedUp" ? 1.0 : (isLuminanceReduced ? 0.16 : 0.28)),
                        style: StrokeStyle(lineWidth: activeGuidance == "speedUp" ? 9 : 6, lineCap: .round)
                    )
                    .frame(width: radius * 2, height: radius * 2)

                WatchArcShape(startAngle: .degrees(inZoneStart), endAngle: .degrees(inZoneStart + inZoneSweep))
                    .stroke(
                        Color.mint.opacity(activeGuidance == "inZone" ? 1.0 : (isLuminanceReduced ? 0.18 : 0.34)),
                        style: StrokeStyle(lineWidth: activeGuidance == "inZone" ? 9 : 6, lineCap: .round)
                    )
                    .frame(width: radius * 2, height: radius * 2)

                WatchArcShape(startAngle: .degrees(fastStart), endAngle: .degrees(fastStart + fastSweep))
                    .stroke(
                        Color.orange.opacity(activeGuidance == "slowDown" ? 1.0 : (isLuminanceReduced ? 0.16 : 0.28)),
                        style: StrokeStyle(lineWidth: activeGuidance == "slowDown" ? 9 : 6, lineCap: .round)
                    )
                    .frame(width: radius * 2, height: radius * 2)

                if let pos = gaugePosition {
                    let clamped = max(0.03, min(0.97, pos))
                    let dotDeg: Double = {
                        if clamped < 0.25 {
                            return slowStart + (clamped / 0.25) * slowSweep
                        } else if clamped <= 0.75 {
                            return inZoneStart + ((clamped - 0.25) / 0.50) * inZoneSweep
                        } else {
                            return fastStart + ((clamped - 0.75) / 0.25) * fastSweep
                        }
                    }()
                    let rad = dotDeg * .pi / 180
                    Circle()
                        .fill(Color.white)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().stroke(Color.black, lineWidth: 1.8))
                        .position(x: center.x + cos(rad) * radius, y: center.y + sin(rad) * radius)
                }

                VStack(spacing: 1) {
                    Text(remaining)
                        .font(.system(size: 27, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if let guidance {
                        Text(WatchPalette.guidanceTitle(guidance))
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .tracking(0.5)
                            .foregroundStyle(WatchPalette.guidanceColor(guidance))
                    }
                    if let rangeLabel {
                        Text(rangeLabel)
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }
                .padding(.horizontal, 14)
                .offset(y: 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Full-screen Bevel-style rest timer on pure OLED black with subtle emerald ring halo (zero white haze).
struct RestCountdownDial: View {
    let deadline: Date
    let totalDuration: Double
    let bpm: Double?
    let nextPreview: String?
    let onSkip: () -> Void
    let onAdjust: (Int) -> Void

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    private var safeDuration: Double { max(15, totalDuration) }

    var body: some View {
        ZStack {
            WatchAmbientBackground(tint: .mint, ringHalo: true)

            VStack(spacing: 4) {
                HStack {
                    Button(action: onSkip) {
                        Text("Skip")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.mint)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    if let bpm {
                        HStack(spacing: 3) {
                            Image(systemName: "heart.fill")
                                .font(.caption2)
                                .foregroundStyle(.red)
                            Text("\(Int(bpm.rounded()))")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                        }
                    }
                }
                .padding(.horizontal, 6)

                TimelineView(.periodic(from: .now, by: isLuminanceReduced ? 10 : 1)) { context in
                    let remaining = max(0, deadline.timeIntervalSince(context.date))
                    let progress = max(0, min(1, remaining / max(safeDuration, remaining)))
                    segmentedRing(progress: progress, now: context.date)
                        .frame(width: 96, height: 96)
                }

                if let nextPreview, !nextPreview.isEmpty {
                    Text("Next: \(nextPreview)")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 4)
                }

                HStack(spacing: 6) {
                    Button {
                        WKInterfaceDevice.current().play(.click)
                        onAdjust(-15)
                    } label: {
                        Text("-15s")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(WatchPalette.surface, in: Capsule())
                            .overlay(Capsule().stroke(WatchPalette.surfaceBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        WKInterfaceDevice.current().play(.click)
                        onAdjust(15)
                    } label: {
                        Text("+15s")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(WatchPalette.surface, in: Capsule())
                            .overlay(Capsule().stroke(WatchPalette.surfaceBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 2)
            }
            .padding(.top, 2)
        }
    }

    private func segmentedRing(progress: Double, now: Date) -> some View {
        ZStack {
            // Subtle tick track for elapsed portion
            ForEach(0..<36, id: \.self) { i in
                Rectangle()
                    .fill(Color.white.opacity(isLuminanceReduced ? 0.12 : 0.20))
                    .frame(width: 2, height: 6)
                    .offset(y: -44)
                    .rotationEffect(.degrees(Double(i) * 10))
            }

            // Remaining progress arc in vibrant mint
            Circle()
                .trim(from: 0, to: progress)
                .stroke(
                    Color.mint,
                    style: StrokeStyle(lineWidth: 7, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .padding(4)

            VStack(spacing: 0) {
                Text(timerInterval: min(now, deadline)...deadline, countsDown: true)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text("REST")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(1.1)
                    .foregroundStyle(.mint)
            }
        }
    }
}

/// Liftin'-inspired Olympic barbell plate breakdown sheet.
struct BarbellPlateSheet: View {
    let plateLoad: BarbellPlateLoad
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 8) {
                    VStack(spacing: 1) {
                        Text(plateLoad.perSideLabel)
                            .font(.system(.headline, design: .rounded).bold())
                            .foregroundStyle(.mint)
                        Text("Bar \(BarbellPlateLoad.formatWeight(plateLoad.barWeight)) \(plateLoad.unit) · Total \(BarbellPlateLoad.formatWeight(plateLoad.totalLoad)) \(plateLoad.unit)")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    }

                    // Visual barbell sleeve
                    HStack(spacing: 2) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color(white: 0.45))
                            .frame(width: 18, height: 6)

                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color(white: 0.72))
                            .frame(width: 4, height: 14)

                        ForEach(expandedPlates.indices, id: \.self) { idx in
                            let plate = expandedPlates[idx]
                            RoundedRectangle(cornerRadius: 2.5)
                                .fill(WatchPalette.plateColor(plate.color))
                                .frame(width: plateWidth(plate.weight), height: plateHeight(plate.weight))
                        }

                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color(white: 0.62))
                            .frame(width: 16, height: 8)
                    }
                    .frame(height: 54)
                    .padding(.vertical, 2)

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)], spacing: 4) {
                        ForEach(plateLoad.plates) { plate in
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(WatchPalette.plateColor(plate.color))
                                    .frame(width: 7, height: 7)
                                Text("\(plate.count)×\(BarbellPlateLoad.formatWeight(plate.weight)) \(plateLoad.unit)")
                                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .padding(.horizontal, 4)
                            .background(WatchPalette.surface, in: Capsule())
                        }
                    }

                    if plateLoad.remainderPerSide > 0 {
                        Text("+\(BarbellPlateLoad.formatWeight(plateLoad.remainderPerSide)) \(plateLoad.unit) micro-load / side")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Button("Done") { dismiss() }
                        .buttonStyle(.bordered)
                        .tint(.mint)
                        .padding(.top, 2)
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private var expandedPlates: [(weight: Double, color: BarbellPlateColor)] {
        var list: [(Double, BarbellPlateColor)] = []
        for plate in plateLoad.plates {
            for _ in 0..<min(plate.count, 6) {
                list.append((plate.weight, plate.color))
            }
        }
        return Array(list.prefix(10))
    }

    private func plateHeight(_ weight: Double) -> CGFloat {
        let maxWeight = plateLoad.unit == "lb" ? 45.0 : 25.0
        let ratio = min(1.0, max(0.38, weight / maxWeight))
        return CGFloat(22 + ratio * 30)
    }

    private func plateWidth(_ weight: Double) -> CGFloat {
        let maxWeight = plateLoad.unit == "lb" ? 45.0 : 25.0
        return weight >= maxWeight * 0.7 ? 9 : (weight >= maxWeight * 0.35 ? 7 : 5.5)
    }
}

/// Bevel-style bottom set-progress segmented bar (`[■][■][ Set 3 of 4 ][ ]`).
struct SetProgressBar: View {
    let currentIndex: Int
    let totalCount: Int
    let label: String
    let accent: Color

    var body: some View {
        let safeTotal = max(1, totalCount)
        let safeCurrent = max(1, min(safeTotal, currentIndex))
        HStack(spacing: 3) {
            if safeTotal <= 6 {
                ForEach(1...safeTotal, id: \.self) { idx in
                    if idx == safeCurrent {
                        Text(label)
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(WatchPalette.surface, in: Capsule())
                            .overlay(Capsule().stroke(accent.opacity(0.75), lineWidth: 1))
                    } else {
                        Capsule()
                            .fill(idx < safeCurrent ? accent : Color.white.opacity(0.20))
                            .frame(maxWidth: .infinity)
                            .frame(height: 5)
                    }
                }
            } else {
                Capsule()
                    .fill(accent)
                    .frame(width: 18, height: 5)
                Text(label)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(WatchPalette.surface, in: Capsule())
                    .overlay(Capsule().stroke(accent.opacity(0.75), lineWidth: 1))
                Capsule()
                    .fill(Color.white.opacity(0.20))
                    .frame(width: 18, height: 5)
            }
        }
    }
}

enum LiftCrownField: Hashable {
    case load
    case count
}

/// Hevy-style inline Digital Crown focus box for fast weight or rep edits right on the main lift screen.
struct CrownNumberBox: View {
    let caption: String
    let formattedValue: String
    let isFocused: Bool
    let accent: Color

    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: 3) {
                Text(caption)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(0.5)
                    .foregroundStyle(isFocused ? accent : .secondary)
                if isFocused {
                    Circle()
                        .fill(accent)
                        .frame(width: 4, height: 4)
                }
            }
            Text(formattedValue)
                .font(.system(size: 21, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(isFocused ? accent.opacity(0.14) : WatchPalette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(isFocused ? accent : WatchPalette.surfaceBorder, lineWidth: isFocused ? 1.5 : 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

/// Shared Bevel x Hevy x Liftin' active set editor used by both iPhone-mirrored and offline Watch lifts.
struct WatchActiveLiftEditor: View {
    let targetKey: String
    let startedAt: Date?
    let bpm: Double?
    let exerciseName: String
    let setLabel: String
    let setKind: LiftSetKind
    let exerciseSetIndex: Int
    let exerciseSetTotal: Int
    let initialLoad: Double?
    let unit: String
    let initialCount: Int
    let isTimed: Bool
    let isLoaded: Bool
    let isBarbell: Bool
    let disabled: Bool
    let onLog: (_ load: Double?, _ count: Int, _ edited: Bool) -> Void
    let onMore: () -> Void

    @FocusState private var focusedField: LiftCrownField?
    @State private var crownLoad: Double
    @State private var crownCount: Double
    @State private var hasExplicitLoad: Bool
    @State private var didEdit = false
    @State private var showPlates = false

    init(
        targetKey: String,
        startedAt: Date?,
        bpm: Double?,
        exerciseName: String,
        setLabel: String,
        setKind: LiftSetKind,
        exerciseSetIndex: Int,
        exerciseSetTotal: Int,
        initialLoad: Double?,
        unit: String,
        initialCount: Int,
        isTimed: Bool,
        isLoaded: Bool,
        isBarbell: Bool,
        disabled: Bool,
        onLog: @escaping (_ load: Double?, _ count: Int, _ edited: Bool) -> Void,
        onMore: @escaping () -> Void
    ) {
        self.targetKey = targetKey
        self.startedAt = startedAt
        self.bpm = bpm
        self.exerciseName = exerciseName
        self.setLabel = setLabel
        self.setKind = setKind
        self.exerciseSetIndex = exerciseSetIndex
        self.exerciseSetTotal = exerciseSetTotal
        self.initialLoad = initialLoad
        self.unit = unit
        self.initialCount = initialCount
        self.isTimed = isTimed
        self.isLoaded = isLoaded
        self.isBarbell = isBarbell
        self.disabled = disabled
        self.onLog = onLog
        self.onMore = onMore
        _crownLoad = State(initialValue: initialLoad ?? 0)
        _crownCount = State(initialValue: Double(max(1, initialCount)))
        _hasExplicitLoad = State(initialValue: initialLoad != nil)
    }

    private var maxCrownLoad: Double {
        let base: Double = unit.lowercased().hasPrefix("lb") ? 1500.0 : 700.0
        return max(base, initialLoad ?? 0)
    }

    private var kindAccent: Color {
        switch setKind {
        case .warmup: .orange
        case .failure: .red
        case .dropSet: .blue
        case .normal: .mint
        }
    }

    private var currentPlateLoad: BarbellPlateLoad? {
        guard isBarbell, isLoaded, hasExplicitLoad else { return nil }
        return BarbellPlateCalculator.calculate(totalLoad: crownLoad, unit: unit)
    }

    private var formattedLoad: String {
        if !hasExplicitLoad && crownLoad == 0 { return "–" }
        return BarbellPlateLoad.formatWeight(crownLoad)
    }

    var body: some View {
        ZStack {
            WatchAmbientBackground(tint: WatchPalette.warmBrass)

            VStack(spacing: 5) {
                // Top status strip: elapsed time + HR
                HStack {
                    if let startedAt {
                        Text(startedAt, style: .timer)
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(WatchPalette.warmBrass)
                    } else {
                        Text("Live Lift")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(WatchPalette.warmBrass)
                    }
                    Spacer()
                    if let bpm {
                        HStack(spacing: 3) {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.red)
                            Text("\(Int(bpm.rounded()))")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                        }
                    }
                }
                .padding(.horizontal, 4)

                // Exercise title + optional tappable barbell plate chip
                VStack(spacing: 3) {
                    Text(exerciseName)
                        .font(.system(.footnote, design: .rounded).bold())
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.82)

                    if let plateLoad = currentPlateLoad {
                        Button {
                            WKInterfaceDevice.current().play(.click)
                            showPlates = true
                        } label: {
                            HStack(spacing: 3) {
                                Text(plateLoad.perSideLabel)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8, weight: .bold))
                            }
                            .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.mint)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(Color.mint.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Hevy-style Digital Crown inline boxes
                HStack(spacing: 6) {
                    if isLoaded {
                        CrownNumberBox(
                            caption: unit.uppercased(),
                            formattedValue: formattedLoad,
                            isFocused: focusedField == .load,
                            accent: .mint
                        )
                        .focusable(true)
                        .focused($focusedField, equals: .load)
                        .digitalCrownRotation(
                            $crownLoad,
                            from: 0.0,
                            through: maxCrownLoad,
                            by: 2.5,
                            sensitivity: .medium,
                            isContinuous: false,
                            isHapticFeedbackEnabled: true
                        )
                        .onTapGesture {
                            focusedField = .load
                            WKInterfaceDevice.current().play(.click)
                        }
                    }

                    CrownNumberBox(
                        caption: isTimed ? "SEC" : "REPS",
                        formattedValue: "\(max(1, Int(crownCount.rounded())))",
                        isFocused: focusedField == .count,
                        accent: .mint
                    )
                    .focusable(true)
                    .focused($focusedField, equals: .count)
                    .digitalCrownRotation(
                        $crownCount,
                        from: 1.0,
                        through: isTimed ? 3600.0 : 200.0,
                        by: isTimed ? 5.0 : 1.0,
                        sensitivity: .medium,
                        isContinuous: false,
                        isHapticFeedbackEnabled: true
                    )
                    .onTapGesture {
                        focusedField = .count
                        WKInterfaceDevice.current().play(.click)
                    }
                }

                // Bevel-style set progress bar
                SetProgressBar(
                    currentIndex: exerciseSetIndex,
                    totalCount: exerciseSetTotal,
                    label: setLabel,
                    accent: kindAccent
                )
                .padding(.top, 1)

                Spacer(minLength: 0)

                // Action row: [...] menu + prominent mint Log pill
                HStack(spacing: 6) {
                    Button {
                        WKInterfaceDevice.current().play(.click)
                        onMore()
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 34)
                            .background(WatchPalette.surface, in: Capsule())
                            .overlay(Capsule().stroke(WatchPalette.surfaceBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        let resolvedLoad: Double? = isLoaded && hasExplicitLoad ? crownLoad : nil
                        let resolvedCount = max(1, Int(crownCount.rounded()))
                        onLog(resolvedLoad, resolvedCount, didEdit)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark")
                                .font(.footnote.weight(.heavy))
                            Text("Log")
                                .font(.system(.callout, design: .rounded).bold())
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(Color.mint, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(disabled)
                    .opacity(disabled ? 0.55 : 1.0)
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 2)
            .padding(.bottom, 4)
        }
        .onChange(of: targetKey) { _, _ in
            crownLoad = initialLoad ?? 0
            crownCount = Double(max(1, initialCount))
            hasExplicitLoad = initialLoad != nil
            didEdit = false
            focusedField = nil
            showPlates = false
        }
        .onChange(of: currentPlateLoad == nil) { _, unavailable in
            if unavailable { showPlates = false }
        }
        .onChange(of: crownLoad) { _, newValue in
            let baseline = initialLoad ?? 0
            if abs(newValue - baseline) > 0.001 {
                hasExplicitLoad = true
                didEdit = true
            }
        }
        .onChange(of: crownCount) { _, newValue in
            if max(1, Int(newValue.rounded())) != max(1, initialCount) {
                didEdit = true
            }
        }
        .sheet(isPresented: $showPlates) {
            if let plateLoad = currentPlateLoad {
                BarbellPlateSheet(plateLoad: plateLoad)
            }
        }
    }
}

/// Compact vector sparkline for live Power (W) or Elevation (m) trends on the Splits & Effort page.
struct MiniSparkline: View {
    let title: String
    let currentLabel: String
    let values: [Double]
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer(minLength: 2)
                Text(currentLabel)
                    .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(tint)
            }

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let h = max(1, geo.size.height)
                let minV = values.min() ?? 0
                let maxV = values.max() ?? 1
                let span = max(1.0, maxV - minV)

                let points: [CGPoint] = values.enumerated().map { idx, val in
                    let x = values.count > 1 ? w * CGFloat(idx) / CGFloat(values.count - 1) : w / 2
                    let norm = (val - minV) / span
                    let y = h - CGFloat(norm) * (h - 4) - 2
                    return CGPoint(x: x, y: y)
                }

                ZStack {
                    Path { path in
                        guard let first = points.first, let last = points.last else { return }
                        path.move(to: CGPoint(x: first.x, y: h))
                        for pt in points { path.addLine(to: pt) }
                        path.addLine(to: CGPoint(x: last.x, y: h))
                        path.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [tint.opacity(0.28), tint.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    Path { path in
                        guard let first = points.first else { return }
                        path.move(to: first)
                        for pt in points.dropFirst() { path.addLine(to: pt) }
                    }
                    .stroke(tint, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(height: 24)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(WatchPalette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
