// RecoveryHorizon — A static shoreline and a single calibrated recovery dial.
// INVARIANT: No frames, timers or placeholder scores. The arc always uses the day's actual score.
// WHY: Sleep, strain and energy have different units and deserve separate controls.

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
        case .yellow: return dark ? .yellow : Color(red: 0.67, green: 0.37, blue: 0.04)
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
                        context.stroke(line, with: .color(.primary.opacity(tick.isMultiple(of: 5) ? 0.56 : 0.24)),
                                       style: .init(lineWidth: 1.3, lineCap: .round))
                    }
                    let style = StrokeStyle(lineWidth: 11, lineCap: .round)
                    context.stroke(arc(1), with: .color(.primary.opacity(0.12)), style: style)
                    if recovery != nil {
                        let end = point(fraction, r - 13)
                        context.stroke(arc(fraction), with: .linearGradient(
                            Gradient(colors: [accent.opacity(0.62), accent]), startPoint: point(0, r), endPoint: end), style: style)
                        context.fill(Path(ellipseIn: CGRect(x: end.x-3.5, y: end.y-3.5, width: 7, height: 7)),
                                     with: .color(scheme == .dark ? .black.opacity(0.75) : .white))
                    }
                }
                .frame(width: diameter, height: diameter)
                VStack(spacing: 2) {
                    Text("Recovery").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    Text(recovery.map { "\($0.score)%" } ?? "—")
                        .font(.system(size: diameter * 0.224, weight: .bold, design: .rounded))
                        .monospacedDigit().contentTransition(.numericText())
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recovery")
        .accessibilityValue(recovery.map { "\($0.score) percent, \(band)" } ?? band)
    }
}

struct Shoreline: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let dark = scheme == .dark
        let base = Color(uiColor: .systemGroupedBackground)
        Canvas { context, size in
            let w = size.width, h = size.height
            let ink = dark ? Color(red: 0.05, green: 0.10, blue: 0.17) : Color(red: 0.29, green: 0.51, blue: 0.58)
            let sky = dark ? Color(red: 0.065, green: 0.12, blue: 0.19) : Color(red: 0.81, green: 0.91, blue: 0.98)
            let mist = dark ? Color(red: 0.16, green: 0.29, blue: 0.36) : Color(red: 0.94, green: 0.97, blue: 0.98)
            let horizon = dark ? Color(red: 0.48, green: 0.38, blue: 0.36) : Color(red: 1, green: 0.89, blue: 0.74)
            let frame = Path(CGRect(origin: .zero, size: size))
            context.fill(frame, with: .linearGradient(Gradient(stops: [
                .init(color: sky, location: 0), .init(color: mist, location: 0.53),
                .init(color: horizon, location: 0.72), .init(color: mist, location: 0.75),
                .init(color: base, location: 1)
            ]), startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
            // The headlands sit below the arc and never encode a reading.
            func land(_ points: [CGPoint], _ opacity: Double) {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: h * 0.76))
                for point in points { path.addLine(to: CGPoint(x: w * point.x, y: h * point.y)) }
                path.addLine(to: CGPoint(x: w, y: h * 0.76))
                path.closeSubpath()
                context.fill(path, with: .color(ink.opacity(opacity)))
            }
            land([.init(x:0,y:0.51), .init(x:0.08,y:0.55), .init(x:0.14,y:0.62), .init(x:0.23,y:0.61),
                  .init(x:0.34,y:0.68), .init(x:0.46,y:0.73), .init(x:0.61,y:0.71), .init(x:0.73,y:0.64),
                  .init(x:0.81,y:0.59), .init(x:0.88,y:0.61), .init(x:1,y:0.52)], dark ? 0.46 : 0.17)
            land([.init(x:0,y:0.58), .init(x:0.12,y:0.65), .init(x:0.19,y:0.67), .init(x:0.31,y:0.74),
                  .init(x:0.47,y:0.76), .init(x:0.7,y:0.75), .init(x:0.81,y:0.70), .init(x:0.9,y:0.65),
                  .init(x:1,y:0.62)], dark ? 0.72 : 0.24)
            for i in 0..<14 {
                let x = w * (0.5 + 0.07 * sin(Double(i * 13)))
                let y = h * (0.766 + Double(i) * 0.007)
                let length = w * (0.04 + 0.11 * abs(cos(Double(i * 5))))
                context.fill(Path(CGRect(x: x - length / 2, y: y, width: length, height: 1)),
                             with: .color(.white.opacity(dark ? 0.15 : 0.6)))
            }
        }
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
                context.fill(Path(ellipseIn: .init(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}
