// OpenWater — Draw the edge-to-edge water behind the Health sync control.
// INVARIANT: The surface is still between syncs. Both ends of a sync match.
// WHY: A finite animation acknowledges the action without implying live telemetry.
import SwiftUI

struct OpenWater: View, Animatable {
    @Environment(\.colorScheme) private var scheme
    nonisolated var phase: CGFloat

    nonisolated var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }

    var body: some View {
        let surface = Surface(phase: phase, light: scheme == .light)
        Canvas { context, size in
            context.scaleBy(x: size.width / 390, y: size.height / 440)
            context.drawLayer { surface.draw(in: &$0) }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct Surface {
    let light: Bool
    let angle: CGFloat
    let swell: CGFloat
    let level: CGFloat
    let drift: CGFloat

    init(phase: CGFloat, light: Bool) {
        self.light = light
        let cycle = phase > 0 && phase < 1 ? phase : 0
        angle = cycle * 2 * .pi
        swell = sin(cycle * .pi)
        level = 188 - swell * 14
        drift = sin(angle * 1.5) * swell * 8
    }

    private func height(_ x: CGFloat, _ layer: Int) -> CGFloat {
        let t = angle, k = CGFloat(layer) * 0.9
        let y: CGFloat
        switch layer {
        case 0: y = -6 + 7 * sin(x * 0.024 + 1.35 + t) + 3.1 * sin(x * 0.038 + 1 - t)
        case 1: y = -2 + 6 * cos(x * 0.017 + 1.42 - t) + 3.75 * sin(x * 0.033 - 1 + t)
        case 2: y = 1 + 8.2 * sin(x * 0.019 - 2.2 + t) + 3.25 * cos(x * 0.0385 + 1 - t)
        default: y = 7 + 7 * sin(x * 0.022 + 0.25 - t) + 3 * cos(x * 0.012 + 1.5 + t)
        }
        let ripple = 0.32 * sin(x * 0.101 + k - t) + 0.16 * cos(x * 0.156 - k + t) + 0.08 * sin(x * 0.23 + k)
        return level + (y + ripple) * 1.55 + sin(x / 50 + 1) * drift
    }

    func draw(in context: inout GraphicsContext) {
        let bounds = Path(CGRect(x: 0, y: 0, width: 390, height: 440))
        let layers: [[UInt32]] = light ? [
            [0x70c7c066, 0x4bdbbf99, 0x08758aff],
            [0x9bfbe4b0, 0x3fd5bcdd, 0x22768cff],
            [0x65e4cdab, 0x22b5abf0, 0x0c8389ff, 0x136478ff],
            [0x30d9b883, 0x00ae9ca8, 0x0b8b94ff, 0x186a7fff]
        ] : [
            [0x5bebcf77, 0x178a8cff, 0x104b61ff],
            [0x5bead0aa, 0x138b89ff, 0x044955ff],
            [0x34f9cf99, 0x00c8a79c, 0x076e6cff, 0x08404eff, 0x0a2833ff],
            [0x51d6be44, 0x03ae92b0, 0x027970d6, 0x075350ff, 0x072e37ff]
        ]
        let crests: [(UInt32, CGFloat)] = [
            (light ? 0x53bcbde3 : 0x65fcca99, 0.9), (0xbaffecda, 1.12), (0xc2fff4dd, 1.35), (0xafffe9cc, 0.78)
        ]
        context.glow(at: CGPoint(x: 153, y: level + 35), radius: 114,
                     colors: light ? [0x49ead853, 0x26bcad00] : [0x1efbcc40, 0x11fffe00])
        var underwater = Path()
        for (index, colors) in layers.enumerated() {
            var edge = Path()
            edge.move(to: CGPoint(x: 0, y: height(0, index)))
            for x in stride(from: CGFloat(2), through: 390, by: 2) {
                edge.addLine(to: CGPoint(x: x, y: height(x, index)))
            }
            var water = edge
            water.addLine(to: CGPoint(x: 390, y: 440))
            water.addLine(to: CGPoint(x: 0, y: 440))
            water.closeSubpath()
            if index == 2 { underwater = water }
            context.fill(water, with: .linearGradient(
                Gradient(colors: colors.map(Color.init(rgba:))),
                startPoint: CGPoint(x: 0, y: level - 19), endPoint: CGPoint(x: 0, y: level + 250)
            ))
            let (color, width) = crests[index]
            context.stroke(edge, with: .color(Color(rgba: color)), lineWidth: width)
            if index == 0 || index == 2 {
                context.stroke(edge.offsetBy(dx: 0, dy: 2), with: .color(Color(rgba: index == 0 ? 0xe6fffcbd : 0xa2ffe6bf)),
                               lineWidth: index == 0 ? 0.43 : 0.81)
            }
        }
        reflections(in: context, below: underwater)
        context.blendMode = .destinationIn
        context.fill(bounds, with: .linearGradient(
            Gradient(colors: [.black, .black.opacity(0.73), .black.opacity(0.2), .clear]),
            startPoint: CGPoint(x: 0, y: level + 37), endPoint: CGPoint(x: 0, y: 425)
        ))
    }

    private func reflections(in context: GraphicsContext, below surface: Path) {
        // Seed each frame identically so particles travel with the water and never flicker.
        var seed = 15317
        func sample() -> CGFloat {
            seed = seed * 16807 % 2147483647
            return CGFloat(seed) / 2147483647
        }
        var depths = context
        depths.clip(to: surface)
        depths.blendMode = .screen
        let beam = Gradient(colors: [Color(rgba: 0x76ffdeff), Color(rgba: 0x00827400)])
        for _ in 0..<86 {
            let x = sample() * 405 - 6, y = height(x, 2)
            let radius = 2 + pow(sample(), 3) * 30
            let bottom = y + 40 + sample() * 225, foot = x + (x - 135) * 0.26 - 17
            var ray = Path()
            ray.move(to: CGPoint(x: x, y: y - 9))
            ray.addLine(to: CGPoint(x: x + radius * 0.43, y: y - 9))
            ray.addLine(to: CGPoint(x: foot + radius, y: bottom))
            ray.addLine(to: CGPoint(x: foot - radius, y: bottom))
            depths.opacity = sample() * 0.066
            depths.fill(ray, with: .linearGradient(beam, startPoint: CGPoint(x: 0, y: y - 6),
                                                    endPoint: CGPoint(x: 0, y: bottom)))
        }
        depths.opacity = 1
        depths.glow(at: CGPoint(x: 125, y: level - 8), radius: 102, colors: [0x65ffc941, 0x45ffc30d, 0x25e6bb00])
        depths.glow(at: CGPoint(x: 306, y: level + 6), radius: 71, colors: [0x09c4ed24, 0x00ced100])
        for _ in 0..<215 {
            let x = sample() * 390
            let y = height(x, 2) + pow(sample(), 1.65) * 250 - swell * sample() * 10
            let r = 0.27 + pow(sample(), 5) * 1.22
            let color = Color(rgba: 0xb0ffe8ff).opacity(0.08 + pow(sample(), 2) * 0.52)
            depths.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(color))
        }

        var sheen = context
        sheen.blendMode = .screen
        for layer in 0..<4 {
            for _ in 0..<18 {
                let x = sample() * 390, length = sample() * 14 + 1.5, offset = pow(sample(), 2) * 6
                var highlight = Path()
                highlight.move(to: CGPoint(x: x, y: height(x, layer) + offset))
                highlight.addLine(to: CGPoint(x: x + length, y: height(x + length, layer) + offset + length * 0.035))
                let width = sample() * 0.82 + 0.25
                sheen.stroke(highlight, with: .color(Color(rgba: 0xd9ffefff).opacity(sample() * 0.42)), lineWidth: width)
            }
        }
        for (layer, x) in [CGFloat(105), 222, 301].enumerated() {
            var glint = sheen
            glint.translateBy(x: x, y: height(x, layer))
            glint.scaleBy(x: 1.65, y: 0.5)
            glint.glow(at: .zero, radius: 13, colors: [0xbaffee52, 0x8ffff81a, 0x21d9c100])
            glint.scaleBy(x: 1 / 1.65, y: 0.16)
            glint.glow(at: .zero, radius: 22, colors: [0xffffffe3, 0xbcfff900])
        }
    }
}

private extension GraphicsContext {
    func glow(at center: CGPoint, radius: CGFloat, colors: [UInt32]) {
        let bounds = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        fill(Path(ellipseIn: bounds), with: .radialGradient(Gradient(colors: colors.map(Color.init(rgba:))),
                                                           center: center, startRadius: 0, endRadius: radius))
    }
}

private extension Color {
    init(rgba: UInt32) {
        func component(_ shift: Int) -> Double { Double((rgba >> shift) & 255) / 255 }
        self.init(.sRGB, red: component(24), green: component(16), blue: component(8), opacity: component(0))
    }
}
