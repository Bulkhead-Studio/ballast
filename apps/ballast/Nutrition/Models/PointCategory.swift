// PointCategory — Core macro-point taxonomy, Naval Metal adaptive palette, and kcal/gram equivalents.
// INVARIANT: Energy formula (P*200 + C*200 + F*120 + A*200 + X*200) is the single source of truth.
// WHY: Aligns hero telemetry dial, widgets, goal wizard, and Apple Health Dietary* payloads without drift.

import BulkheadUI
import SwiftUI

/// The five point categories available in Nutrition.
enum PointCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case protein
    case carb
    case fat
    case alcohol
    case cheat

    var id: String { rawValue }

    var sortOrder: Int {
        switch self {
        case .protein: 0
        case .carb: 1
        case .fat: 2
        case .alcohol: 3
        case .cheat: 4
        }
    }

    var displayName: String {
        switch self {
        case .protein: "Protein"
        case .carb: "Carbs"
        case .fat: "Fat"
        case .alcohol: "Alcohol"
        case .cheat: "Cheat"
        }
    }

    /// Short single-character label used on rings, dock buttons, and widgets.
    var letter: String {
        switch self {
        case .protein: "P"
        case .carb: "C"
        case .fat: "F"
        case .alcohol: "A"
        case .cheat: "X"
        }
    }

    /// High-contrast Naval Metal instrument tints tuned for both obsidian dark and porcelain light canvases.
    var color: Color {
        switch self {
        case .protein: Color(red: 0.22, green: 0.58, blue: 0.96)
        case .carb: BulkheadPalette.marineBrass
        case .fat: BulkheadPalette.gaugeEmerald
        case .alcohol: Color(red: 0.68, green: 0.44, blue: 0.96)
        case .cheat: Color(red: 0.93, green: 0.35, blue: 0.34)
        }
    }

    var systemImage: String {
        switch self {
        case .protein: "p.circle.fill"
        case .carb: "c.circle.fill"
        case .fat: "f.circle.fill"
        case .alcohol: "wineglass"
        case .cheat: "flame.fill"
        }
    }

    /// Calories per point.
    var caloriesPerPoint: Double {
        switch self {
        case .protein: 200
        case .carb: 200
        case .fat: 120
        case .alcohol: 200
        case .cheat: 200
        }
    }

    /// Approximate grams represented by one point, when the category maps to a single nutrient.
    var gramsPerPoint: Double? {
        switch self {
        case .protein: 22.5
        case .carb: 50
        case .fat: 13
        case .alcohol: 14
        case .cheat: nil
        }
    }

    var equivalentDescription: String {
        switch self {
        case .protein: "~22.5g protein"
        case .carb: "~50g carbs"
        case .fat: "~13g fat"
        case .alcohol: "~1 standard drink"
        case .cheat: "~200 kcal mixed"
        }
    }

    func equivalentAmount(for points: Double) -> Double? {
        gramsPerPoint.map { points * $0 }
    }
}
