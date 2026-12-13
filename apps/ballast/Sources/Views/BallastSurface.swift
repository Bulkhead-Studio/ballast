// BallastSurface — Adaptive Light/Dark surfaces, branded launch/sync view, and tactile telemetry gauges.
// INVARIANT: Zero polling timers; all animations use native SwiftUI symbol/view transitions at 120Hz.
// WHY: Replaces flat material tiles and gray-boxed spinners with crisp, high-contrast depth in Light and Dark modes.

import SwiftUI
import BulkheadUI
import BulkheadHealth

// MARK: - Scheme-Adaptive Accessible Ink Colors (WCAG AA in Light & Dark Mode)

enum BallastInk {
    static func amber(for scheme: ColorScheme) -> Color {
        scheme == .dark ? BulkheadPalette.marineBrass : Color(red: 0.56, green: 0.37, blue: 0.05)
    }

    static func emerald(for scheme: ColorScheme) -> Color {
        scheme == .dark ? BulkheadPalette.gaugeEmerald : Color(red: 0.04, green: 0.45, blue: 0.30)
    }
}

// MARK: - Adaptive Card Surface (Crisp in Both Light & Dark Mode)

struct BallastCardSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    var cornerRadius: CGFloat = BulkheadMetrics.cardCornerRadius
    var padding: CGFloat = 16

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        content
            .padding(padding)
            .background(
                dark ? Color(red: 0.125, green: 0.133, blue: 0.152) : Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                        lineWidth: 0.8
                    )
            )
            .shadow(
                color: dark ? .clear : Color.black.opacity(0.045),
                radius: 10, x: 0, y: 4
            )
    }
}

extension View {
    func ballastCard(cornerRadius: CGFloat = BulkheadMetrics.cardCornerRadius, padding: CGFloat = 16) -> some View {
        modifier(BallastCardSurface(cornerRadius: cornerRadius, padding: padding))
    }
}

// MARK: - Branded Atmospheric Launch & Sync View

struct BallastLoadingView: View {
    let title: String
    var subtitle: String? = nil
    @Environment(\.colorScheme) private var scheme
    @State private var breathing = false
    @State private var spinning = false

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            LinearGradient(
                colors: dark
                    ? [Color(red: 0.055, green: 0.095, blue: 0.145), Color(red: 0.075, green: 0.085, blue: 0.105)]
                    : [Color(red: 0.86, green: 0.93, blue: 0.97), Color(uiColor: .systemGroupedBackground)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            Shoreline(scrollOffset: 0)
                .frame(height: 460)
                .frame(maxHeight: .infinity, alignment: .top)
                .opacity(0.75)
                .ignoresSafeArea()

            VStack(spacing: 22) {
                ZStack {
                    Circle()
                        .strokeBorder(BulkheadPalette.gaugeEmerald.opacity(0.22), lineWidth: 2)
                        .frame(width: 96, height: 96)
                        .scaleEffect(breathing ? 0.98 : 0.88)
                        .opacity(breathing ? 0.38 : 0.85)

                    Circle()
                        .strokeBorder(
                            AngularGradient(
                                colors: [
                                    BulkheadPalette.gaugeEmerald.opacity(0.15),
                                    BulkheadPalette.gaugeEmerald,
                                    BulkheadPalette.marineBrass.opacity(0.7),
                                    BulkheadPalette.gaugeEmerald.opacity(0.15)
                                ],
                                center: .center
                            ),
                            lineWidth: 4
                        )
                        .frame(width: 72, height: 72)
                        .rotationEffect(.degrees(spinning ? 360 : 0))

                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(BallastInk.emerald(for: scheme))
                        .symbolEffect(.pulse, isActive: true)
                }
                .glassEffect(.regular.tint(BulkheadPalette.gaugeEmerald.opacity(0.08)), in: .circle)

                VStack(spacing: 6) {
                    Text(title)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(28)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                breathing = true
            }
            withAnimation(.linear(duration: 2.0).repeatForever(autoreverses: false)) {
                spinning = true
            }
        }
    }
}

// MARK: - Subtle Animated Sync Pill

struct SyncStatusPill: View {
    let text: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.caption.weight(.semibold))
                .foregroundStyle(BulkheadPalette.gaugeEmerald)
                .symbolEffect(.rotate, isActive: true)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .glassEffect(.regular.tint(BulkheadPalette.gaugeEmerald.opacity(0.10)), in: .capsule)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

// MARK: - Floating Active Workout Resume Bubble (Persistent Across All Tabs)

struct ActiveLiftBubble: View {
    let state: BallastAppState
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let entry = state.activeLiftEntry,
           let lift = entry.lift,
           state.presentedLift == nil {
            let logged = lift.rows.count { $0.performance != nil }
            let remaining = lift.remaining.count
            let total = logged + remaining
            let recorder = LiftHealthRecorder.shared
            let pillFill = scheme == .dark ? Color(red: 0.07, green: 0.48, blue: 0.33) : Color(red: 0.04, green: 0.43, blue: 0.29)

            HStack {
                Spacer(minLength: 0)
                Button {
                    state.openActiveLift(entry.id)
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 7, height: 7)
                        Image(systemName: lift.owner == .watch ? "applewatch" : "play.fill")
                            .font(.caption.weight(.bold))
                        Text(lift.startedAt, style: .timer)
                            .font(.system(.subheadline, design: .rounded, weight: .bold))
                            .monospacedDigit()
                        if let bpm = recorder.liveHeartRateBPM, recorder.isWatchConnected(execution: lift.id) {
                            Text("·").opacity(0.8)
                            HStack(spacing: 3) {
                                Image(systemName: "heart.fill")
                                    .font(.caption2)
                                Text("\(Int(bpm.rounded()))")
                                    .font(.system(.caption, design: .rounded, weight: .bold))
                                    .monospacedDigit()
                            }
                        } else if total > 0 {
                            Text("·").opacity(0.8)
                            Text("\(logged)/\(total)")
                                .font(.system(.caption, design: .rounded, weight: .bold))
                                .monospacedDigit()
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(minHeight: 48)
                    .background(pillFill, in: Capsule())
                    .glassEffect(.regular.tint(pillFill.opacity(0.45)).interactive(), in: .capsule)
                    .shadow(color: pillFill.opacity(0.32), radius: 10, x: 0, y: 4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Resume \(entry.slot.title)")
                .accessibilityHint("Reopens your active workout session")
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 10)
        }
    }
}

// MARK: - Segmented Energy Battery Bar

struct SegmentedEnergyBar: View {
    let level: Int
    var segments: Int = 28
    @Environment(\.colorScheme) private var scheme

    private var fillColor: Color {
        if level >= 65 { return BulkheadPalette.gaugeEmerald }
        if level >= 35 { return BulkheadPalette.marineBrass }
        return .orange
    }

    var body: some View {
        let filled = Int((Double(max(0, min(100, level))) / 100.0 * Double(segments)).rounded())
        HStack(spacing: 10) {
            Image(systemName: "bolt.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(fillColor)

            HStack(spacing: 3) {
                ForEach(0..<segments, id: \.self) { index in
                    Capsule()
                        .fill(index < filled ? fillColor : Color.primary.opacity(scheme == .dark ? 0.14 : 0.10))
                        .frame(maxWidth: .infinity, minHeight: 14, maxHeight: 14)
                }
            }

            Text("\(level)%")
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(.primary)
                .frame(minWidth: 38, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Energy level")
        .accessibilityValue("\(level) percent")
    }
}

// MARK: - Vertical Health Monitor Normal-Range Capsule Gauge

struct VerticalRangeGauge: View {
    let status: BiomarkerRangeStatus
    let zScore: Double?
    @Environment(\.colorScheme) private var scheme

    private var accent: Color {
        switch status {
        case .inRange, .cycleExpected: BulkheadPalette.gaugeEmerald
        case .elevated, .depressed: .orange
        }
    }

    /// Normalized position in 0...1 aligned with the shaded normal band (0.24...0.76) so classification and visual band always agree.
    private var normalizedPosition: Double {
        let raw: Double = if let z = zScore {
            0.5 + (max(-2.6, min(2.6, z)) / 5.2)
        } else {
            switch status {
            case .elevated: 0.86
            case .depressed: 0.14
            case .inRange, .cycleExpected: 0.52
            }
        }
        switch status {
        case .inRange, .cycleExpected:
            return min(0.72, max(0.28, raw))
        case .elevated:
            return max(0.80, min(0.92, raw))
        case .depressed:
            return min(0.20, max(0.08, raw))
        }
    }

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            let width = geo.size.width
            let y = height * (1 - normalizedPosition)
            let clampedY = max(8, min(height - 8, y))

            ZStack {
                Capsule()
                    .fill(Color.primary.opacity(scheme == .dark ? 0.10 : 0.08))
                    .frame(width: 14)

                // Shaded normal band (middle 52%)
                Capsule()
                    .fill(accent.opacity(status == .inRange || status == .cycleExpected ? 0.36 : 0.22))
                    .frame(width: 10, height: height * 0.52)

                // Glowing reading marker
                Circle()
                    .fill(accent.opacity(0.32))
                    .frame(width: 16, height: 16)
                    .position(x: width / 2, y: clampedY)

                Circle()
                    .fill(accent)
                    .frame(width: 9, height: 9)
                    .overlay(Circle().strokeBorder(scheme == .dark ? .black : .white, lineWidth: 1.5))
                    .position(x: width / 2, y: clampedY)
            }
        }
        .frame(width: 22, height: 64)
        .accessibilityHidden(true)
    }
}

// MARK: - Semicircular Training Load Dial (Cardio / Muscular)

struct SemiCircularLoadGauge: View {
    let title: String
    let statusLabel: String
    let valueText: String
    let progress: Double
    let optimalStart: Double
    let optimalEnd: Double
    let rangeMinLabel: String
    let rangeMaxLabel: String
    let optimalCaption: String
    let tint: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption2.bold())
                    .foregroundStyle(.tertiary)
            }

            Text(statusLabel)
                .font(.headline.weight(.bold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            ZStack {
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height * 0.78)
                    let radius = min(size.width * 0.42, size.height * 0.66)
                    let startDeg = 165.0
                    let spanDeg = 210.0

                    func angle(_ frac: Double) -> Angle {
                        .degrees(startDeg + max(0, min(1, frac)) * spanDeg)
                    }

                    // Background ticks
                    for i in 0...28 {
                        let f = Double(i) / 28.0
                        let rad = angle(f).radians
                        let inner = radius - 10
                        let outer = radius
                        var tick = Path()
                        tick.move(to: CGPoint(x: center.x + inner * cos(rad), y: center.y + inner * sin(rad)))
                        tick.addLine(to: CGPoint(x: center.x + outer * cos(rad), y: center.y + outer * sin(rad)))
                        let filled = f <= progress
                        context.stroke(
                            tick,
                            with: .color(filled ? tint : Color.primary.opacity(scheme == .dark ? 0.14 : 0.10)),
                            style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                        )
                    }

                    // Optimal outer green arc
                    var optimalArc = Path()
                    optimalArc.addArc(
                        center: center,
                        radius: radius + 7,
                        startAngle: angle(optimalStart),
                        endAngle: angle(optimalEnd),
                        clockwise: false
                    )
                    context.stroke(
                        optimalArc,
                        with: .color(BulkheadPalette.gaugeEmerald.opacity(0.85)),
                        style: StrokeStyle(lineWidth: 3, lineCap: .round)
                    )

                    // Pointer orb
                    let pRad = angle(progress).radians
                    let pt = CGPoint(x: center.x + (radius - 5) * cos(pRad), y: center.y + (radius - 5) * sin(pRad))
                    context.fill(Path(ellipseIn: CGRect(x: pt.x - 6, y: pt.y - 6, width: 12, height: 12)), with: .color(tint.opacity(0.32)))
                    context.fill(Path(ellipseIn: CGRect(x: pt.x - 3.5, y: pt.y - 3.5, width: 7, height: 7)), with: .color(tint))
                }
                .frame(height: 112)

                VStack(spacing: 2) {
                    Text(valueText)
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                .offset(y: 14)
            }

            HStack {
                Text(rangeMinLabel)
                Spacer()
                Text(rangeMaxLabel)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 12)
            .padding(.top, -8)

            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(BulkheadPalette.gaugeEmerald)
                    .frame(width: 8, height: 3)
                Text(optimalCaption)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 2)
        }
        .ballastCard(cornerRadius: 20, padding: 14)
    }
}

// MARK: - Biology Biomarker Sparkline Row

struct BiomarkerSparklineRow: View {
    let title: String
    let valueText: String
    let statusText: String
    let statusIcon: String?
    let statusColor: Color
    let values: [Double]
    let lineColor: Color
    var normalBandFraction: ClosedRange<Double>? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if let statusIcon {
                        Image(systemName: statusIcon)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(statusColor)
                    }
                    Text(statusText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(statusColor)
                    Text("·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Text(valueText)
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.primary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.82)
            }

            Spacer(minLength: 4)

            if values.count >= 2 {
                SparklineCanvas(values: values, color: lineColor, normalBand: normalBandFraction, dark: scheme == .dark)
                    .frame(width: 98, height: 38)
            }
        }
        .ballastCard(cornerRadius: 18, padding: 14)
    }
}

private struct SparklineCanvas: View {
    let values: [Double]
    let color: Color
    let normalBand: ClosedRange<Double>?
    let dark: Bool

    var body: some View {
        Canvas { context, size in
            guard let low = values.min(), let high = values.max(), values.count > 1 else { return }
            let spread = max(0.001, high - low)
            let padY: CGFloat = 5
            let usableH = max(4, size.height - padY * 2)
            let usableW = max(4, size.width - 10)

            func point(at index: Int, value: Double) -> CGPoint {
                let x = 3 + CGFloat(index) * usableW / CGFloat(values.count - 1)
                let norm = (value - low) / spread
                let y = padY + usableH * (1 - CGFloat(norm))
                return CGPoint(x: x, y: y)
            }

            // Optional shaded normal band
            if let band = normalBand {
                let topY = padY + usableH * (1 - CGFloat(band.upperBound))
                let botY = padY + usableH * (1 - CGFloat(band.lowerBound))
                let rect = CGRect(x: 3, y: min(topY, botY), width: usableW, height: max(4, abs(botY - topY)))
                context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(color.opacity(dark ? 0.14 : 0.10)))
            }

            // Subtle baseline dotted line
            var baseline = Path()
            baseline.move(to: CGPoint(x: 3, y: size.height - 2))
            baseline.addLine(to: CGPoint(x: size.width - 6, y: size.height - 2))
            context.stroke(
                baseline,
                with: .color(Color.primary.opacity(dark ? 0.14 : 0.10)),
                style: StrokeStyle(lineWidth: 1, dash: [2, 3])
            )

            var strokePath = Path()
            var areaPath = Path()
            var lastPoint = CGPoint.zero
            for (idx, val) in values.enumerated() {
                let pt = point(at: idx, value: val)
                if idx == 0 {
                    strokePath.move(to: pt)
                    areaPath.move(to: CGPoint(x: pt.x, y: size.height - 2))
                    areaPath.addLine(to: pt)
                } else {
                    strokePath.addLine(to: pt)
                    areaPath.addLine(to: pt)
                }
                lastPoint = pt
            }
            areaPath.addLine(to: CGPoint(x: lastPoint.x, y: size.height - 2))
            areaPath.closeSubpath()

            context.fill(
                areaPath,
                with: .linearGradient(
                    Gradient(colors: [color.opacity(dark ? 0.24 : 0.16), color.opacity(0.0)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            context.stroke(strokePath, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

            // Glowing terminal dot
            context.fill(Path(ellipseIn: CGRect(x: lastPoint.x - 5.5, y: lastPoint.y - 5.5, width: 11, height: 11)), with: .color(color.opacity(0.28)))
            context.fill(Path(ellipseIn: CGRect(x: lastPoint.x - 3, y: lastPoint.y - 3, width: 6, height: 6)), with: .color(color))
        }
        .accessibilityHidden(true)
    }
}
