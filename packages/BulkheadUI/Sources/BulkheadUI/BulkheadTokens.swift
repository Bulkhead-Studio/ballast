// BulkheadUI — Shared Naval Metal + Liquid Glass design tokens & typography metrics.
// INVARIANT: Semantic tokens only; adapt cleanly to Dark and Light modes and Dynamic Type.
// WHY: Gives Ballast and its embedded modules one unmistakable hardware-grade visual language.

import SwiftUI

public enum BulkheadPalette {
    /// Machined gunmetal accent tint (gauge emerald for live telemetry & active status).
    public static let gaugeEmerald = Color(red: 0.247, green: 0.600, blue: 0.447)
    /// Weathered marine brass accent for highlights, effort, and warnings.
    public static let marineBrass = Color(red: 0.788, green: 0.616, blue: 0.329)
    /// Hull steel neutral tint for secondary chrome.
    public static let hullSteel = Color(red: 0.435, green: 0.482, blue: 0.529)
}

public enum BulkheadMetrics {
    public static let cardCornerRadius: CGFloat = 20
    public static let glassGroupSpacing: CGFloat = 12
    public static let compactPadding: CGFloat = 14
}
