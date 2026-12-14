// BulkheadUI — Shared Precision Marine Instrument design tokens & typography metrics.
// INVARIANT: Pure SwiftUI semantic tokens; adapt cleanly to system Light and Dark modes and Dynamic Type.
// WHY: Gives all 5 Ballast tabs (Today, Train, Weight, Biology, Nutrition) one unmistakable hardware-grade visual language.

import SwiftUI

public enum BulkheadPalette {
    /// Machined gunmetal accent tint (gauge seafoam for live telemetry & active status).
    public static let gaugeEmerald = Color(red: 0.204, green: 0.827, blue: 0.600)
    /// Weathered marine brass accent for highlights, effort, and warnings.
    public static let marineBrass = Color(red: 0.886, green: 0.690, blue: 0.369)
    /// Signal coral for alerts, strain ceilings, and elevated drift.
    public static let signalCoral = Color(red: 0.941, green: 0.416, blue: 0.357)
    /// Steel blue for sleep, protein, and endurance telemetry.
    public static let steelBlue = Color(red: 0.365, green: 0.663, blue: 0.914)
    /// Hull steel neutral tint for secondary chrome.
    public static let hullSteel = Color(red: 0.435, green: 0.482, blue: 0.529)
}

/// Adaptive Light/Dark instrument tokens shared by every Ballast tab.
public enum BallastTheme {
    public static func canvas(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.035, green: 0.047, blue: 0.055) // Obsidian Deck #090C0E
            : Color(red: 0.957, green: 0.965, blue: 0.961) // Daylight Chart #F4F6F5
    }

    public static func card(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.071, green: 0.090, blue: 0.106) // Machined Slate #12171B
            : Color.white                                  // Pure Instrument White #FFFFFF
    }

    public static func well(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.051, green: 0.067, blue: 0.078) // Recessed Well #0D1114
            : Color(red: 0.914, green: 0.933, blue: 0.925) // Chart Well #E9EEEC
    }

    public static func hairline(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.08)
            : Color(red: 0.063, green: 0.125, blue: 0.141).opacity(0.08)
    }

    public static func seafoam(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.204, green: 0.827, blue: 0.600) // #34D399
            : Color(red: 0.086, green: 0.475, blue: 0.353) // #16795A (WCAG AA)
    }

    public static func brass(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.886, green: 0.690, blue: 0.369) // #E2B05E
            : Color(red: 0.651, green: 0.427, blue: 0.122) // #A66D1F (WCAG AA)
    }

    public static func coral(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.941, green: 0.416, blue: 0.357) // #F06A5B
            : Color(red: 0.788, green: 0.231, blue: 0.169) // #C93B2B (WCAG AA)
    }

    public static func steelBlue(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.365, green: 0.663, blue: 0.914) // #5DA9E9
            : Color(red: 0.118, green: 0.435, blue: 0.722) // #1E6FB8 (WCAG AA)
    }
}

public enum BulkheadMetrics {
    public static let cardCornerRadius: CGFloat = 20
    public static let glassGroupSpacing: CGFloat = 12
    public static let compactPadding: CGFloat = 14
}

public struct BallastInstrumentCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    public let cornerRadius: CGFloat
    public let padding: CGFloat

    public init(cornerRadius: CGFloat = BulkheadMetrics.cardCornerRadius, padding: CGFloat = 16) {
        self.cornerRadius = cornerRadius
        self.padding = padding
    }

    public func body(content: Content) -> some View {
        let dark = scheme == .dark
        content
            .padding(padding)
            .background(
                BallastTheme.card(for: scheme),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(BallastTheme.hairline(for: scheme), lineWidth: 1)
            )
            .shadow(
                color: dark ? .clear : Color(red: 0.063, green: 0.125, blue: 0.141).opacity(0.045),
                radius: 10, x: 0, y: 4
            )
    }
}

public extension View {
    /// Applies the unified Precision Marine Instrument card surface in Light and Dark mode.
    func ballastInstrumentCard(
        cornerRadius: CGFloat = BulkheadMetrics.cardCornerRadius,
        padding: CGFloat = 16
    ) -> some View {
        modifier(BallastInstrumentCardModifier(cornerRadius: cornerRadius, padding: padding))
    }
}
