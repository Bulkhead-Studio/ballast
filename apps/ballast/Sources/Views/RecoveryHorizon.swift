// RecoveryHorizon — Scroll-reactive atmospheric shoreline and calibrated recovery dial.
// INVARIANT: No polling timers or placeholder scores; scroll parallax responds purely to native ScrollView geometry.
// WHY: Gives Today organic depth and smooth Light/Dark card transitions without background CPU cost.

import BulkheadHealth
import SwiftUI

struct RecoveryHorizon: View {
    let recovery: RecoveryAssessment?
    var interactive = true
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 222

    private var accent: Color {
        let dark = scheme == .dark
        switch recovery?.band {
        case .green: return dark ? Color(red: 0.32, green: 0.94, blue: 0.78) : Color(red: 0.02, green: 0.45, blue: 0.37)
        case .yellow: return dark ? .yellow : Color(red: 0.784, green: 0.541, blue: 0.118)
        case .red: return dark ? Color(red: 1, green: 0.53, blue: 0.42) : .red
        case nil: return .secondary
        }
    }

    private var band: String {
        switch recovery?.band {
        case .green: "Good"
        case .yellow: "Fair"
        case .red: "Low"
        case nil: "No score"
        }
    }

    var body: some View {
        let diameter = min(size, 308)
        VStack(spacing: 4) {
            ZStack {
                Canvas { context, bounds in
                    let center = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
                    let r = bounds.width / 2 - 12
                    let fraction = Double(recovery?.score ?? 0) / 100
                    func point(_ progress: Double, _ radius: CGFloat) -> CGPoint {
                        let radians = (142 + progress * 256) * .pi / 180
                        return CGPoint(x: center.x + radius * cos(radians), y: center.y + radius * sin(radians))
                    }
                    func arc(_ progress: Double) -> Path {
                        var path = Path()
                        path.addArc(center: center, radius: r - 13, startAngle: .degrees(142),
                                    endAngle: .degrees(142 + progress * 256), clockwise: false)
                        return path
                    }
                    for tick in 0...50 {
                        let progress = Double(tick) / 50
                        var line = Path()
                        line.move(to: point(progress, r))
                        line.addLine(to: point(progress, r + (tick.isMultiple(of: 5) ? 8 : 4)))
                        context.stroke(line, with: .color(.primary.opacity(tick.isMultiple(of: 5) ? 0.52 : 0.22)),
                                       style: .init(lineWidth: 1.3, lineCap: .round))
                    }
                    let style = StrokeStyle(lineWidth: 11, lineCap: .round)
                    context.stroke(arc(1), with: .color(.primary.opacity(scheme == .dark ? 0.14 : 0.10)), style: style)
                    if recovery != nil {
                        let end = point(fraction, r - 13)
                        context.stroke(arc(fraction), with: .linearGradient(
                            Gradient(colors: [accent.opacity(0.62), accent]), startPoint: point(0, r), endPoint: end), style: style)
                        context.fill(Path(ellipseIn: CGRect(x: end.x - 5.5, y: end.y - 5.5, width: 11, height: 11)),
                                     with: .color(accent.opacity(0.32)))
                        context.fill(Path(ellipseIn: CGRect(x: end.x - 3.5, y: end.y - 3.5, width: 7, height: 7)),
                                     with: .color(scheme == .dark ? .black.opacity(0.85) : .white))
                    }
                }
                .frame(width: diameter, height: diameter)
                VStack(spacing: 2) {
                    Text("Recovery").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    Text(recovery.map { "\($0.score)%" } ?? "—")
                        .font(.system(size: diameter * 0.224, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(recovery?.score ?? 0)))
                    HStack(spacing: 5) {
                        Text(band)
                        if interactive { Image(systemName: "chevron.right").font(.caption2.bold()) }
                    }
                    .font(.subheadline.bold())
                    .foregroundStyle(.primary)
                }
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .offset(y: -3)
            }
            .frame(height: diameter * 0.84, alignment: .top)
        }
        .animation(.spring(duration: 0.55, bounce: 0.18), value: recovery?.score)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recovery")
        .accessibilityValue(recovery.map { "\($0.score) percent, \(band)" } ?? band)
    }
}

struct Shoreline: View {
    var scrollOffset: CGFloat = 0
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let base = Color(uiColor: .systemGroupedBackground)
        let pullDown = max(0, -scrollOffset)
        let scrollUp = max(0, scrollOffset)
        let parallaxY = -scrollUp * 0.28 + pullDown * 0.22
        let scale = 1.0 + min(0.14, pullDown / 900.0)
        let fade = max(0.0, 1.0 - scrollUp / 320.0)

        Canvas { context, size in
            let w = size.width, h = size.height
            let ink = dark ? Color(red: 0.06, green: 0.11, blue: 0.18) : Color(red: 0.26, green: 0.47, blue: 0.54)
            let sky = dark ? Color(red: 0.065, green: 0.125, blue: 0.195) : Color(red: 0.80, green: 0.90, blue: 0.97)
            let mist = dark ? Color(red: 0.15, green: 0.27, blue: 0.34) : Color(red: 0.92, green: 0.95, blue: 0.97)
            let horizon = dark ? Color(red: 0.42, green: 0.33, blue: 0.32) : Color(red: 0.99, green: 0.90, blue: 0.78)
            let frame = Path(CGRect(origin: .zero, size: size))
            context.fill(frame, with: .linearGradient(Gradient(stops: [
                .init(color: sky, location: 0),
                .init(color: mist, location: 0.46),
                .init(color: horizon, location: 0.64),
                .init(color: mist.opacity(0.65), location: 0.74),
                .init(color: base, location: 0.94),
                .init(color: base, location: 1.0)
            ]), startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))

            let farShift = scrollUp * 0.08
            let nearShift = scrollUp * 0.16

            func land(_ points: [CGPoint], _ opacity: Double, _ yShift: CGFloat) {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: h * 0.78))
                for point in points {
                    path.addLine(to: CGPoint(x: w * point.x, y: h * point.y + yShift))
                }
                path.addLine(to: CGPoint(x: w, y: h * 0.78))
                path.closeSubpath()
                context.fill(path, with: .color(ink.opacity(opacity)))
            }

            land([.init(x: 0, y: 0.48), .init(x: 0.08, y: 0.52), .init(x: 0.14, y: 0.58), .init(x: 0.23, y: 0.57),
                  .init(x: 0.34, y: 0.64), .init(x: 0.46, y: 0.68), .init(x: 0.61, y: 0.66), .init(x: 0.73, y: 0.60),
                  .init(x: 0.81, y: 0.56), .init(x: 0.88, y: 0.58), .init(x: 1, y: 0.49)], dark ? 0.42 : 0.14, farShift)
            land([.init(x: 0, y: 0.56), .init(x: 0.12, y: 0.62), .init(x: 0.19, y: 0.64), .init(x: 0.31, y: 0.70),
                  .init(x: 0.47, y: 0.72), .init(x: 0.70, y: 0.71), .init(x: 0.81, y: 0.66), .init(x: 0.90, y: 0.62),
                  .init(x: 1, y: 0.59)], dark ? 0.66 : 0.20, nearShift)

            // Smooth bottom feather into system grouped background so cards never collide with a harsh horizon seam.
            let feather = Path(CGRect(x: 0, y: h * 0.68, width: w, height: h * 0.32))
            context.fill(feather, with: .linearGradient(
                Gradient(colors: [base.opacity(0), base.opacity(0.85), base]),
                startPoint: CGPoint(x: 0, y: h * 0.68),
                endPoint: CGPoint(x: 0, y: h)
            ))
        }
        .scaleEffect(scale, anchor: .top)
        .offset(y: parallaxY)
        .opacity(fade)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// Missing observations break the line. The endpoint is the latest reading.
struct NightTrace: View {
    let values: [Double?]
    let color: Color

    var body: some View {
        Canvas { context, size in
            let available = values.compactMap { $0 }
            guard let low = available.min(), let high = available.max(), values.count > 1 else { return }
            let spread = max(1, high - low)
            let center = (low + high) / 2
            var path = Path()
            var previous: CGPoint?
            for (index, value) in values.enumerated() {
                guard let value else { previous = nil; continue }
                let x = 4 + CGFloat(index) * (size.width - 8) / CGFloat(values.count - 1)
                let y = size.height / 2 - (size.height - 10) * ((value - center) / spread)
                let point = CGPoint(x: x, y: y)
                if previous == nil { path.move(to: point) } else { path.addLine(to: point) }
                previous = point
            }
            context.stroke(path, with: .color(color), style: .init(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            if let p = previous {
                context.fill(Path(ellipseIn: .init(x: p.x - 6, y: p.y - 6, width: 12, height: 12)), with: .color(color.opacity(0.28)))
                context.fill(Path(ellipseIn: .init(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}
