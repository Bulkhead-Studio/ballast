// BarbellPlateCalculator — Deterministic per-side Olympic barbell plate breakdown for Watch & iPhone.
// INVARIANT: Pure math with zero UI dependencies; returns nil at or below empty bar weight.
// WHY: Lets lifters see per-side weight and color-coded plates directly from the wrist without mental math.

import Foundation

public enum BarbellPlateColor: String, Codable, Equatable, Sendable {
    case red
    case blue
    case yellow
    case green
    case white
    case black
    case silver
}

public struct BarbellPlate: Codable, Equatable, Sendable, Identifiable {
    public let weight: Double
    public let count: Int
    public let color: BarbellPlateColor

    public var id: Double { weight }

    public init(weight: Double, count: Int, color: BarbellPlateColor) {
        self.weight = weight
        self.count = count
        self.color = color
    }
}

public struct BarbellPlateLoad: Codable, Equatable, Sendable {
    public let totalLoad: Double
    public let barWeight: Double
    public let perSideLoad: Double
    public let unit: String
    public let plates: [BarbellPlate]
    public let remainderPerSide: Double

    public var perSideLabel: String {
        "\(Self.formatWeight(perSideLoad)) \(unit) / side"
    }

    public static func formatWeight(_ value: Double) -> String {
        guard value.isFinite, abs(value) < 1_000_000 else { return "–" }
        if abs(value.rounded() - value) < 0.001 {
            return "\(Int(value.rounded()))"
        }
        let oneDecimal = (value * 10).rounded() / 10
        if abs(oneDecimal - value) < 0.001 {
            return String(format: "%.1f", value)
        }
        return String(format: "%.2f", value)
    }

    public init(
        totalLoad: Double,
        barWeight: Double,
        perSideLoad: Double,
        unit: String,
        plates: [BarbellPlate],
        remainderPerSide: Double
    ) {
        self.totalLoad = totalLoad
        self.barWeight = barWeight
        self.perSideLoad = perSideLoad
        self.unit = unit
        self.plates = plates
        self.remainderPerSide = remainderPerSide
    }
}

public enum BarbellPlateCalculator {
    private static let kgSpec: [(weight: Double, color: BarbellPlateColor)] = [
        (25.0, .red),
        (20.0, .blue),
        (15.0, .yellow),
        (10.0, .green),
        (5.0, .white),
        (2.5, .red),
        (1.25, .silver)
    ]

    private static let lbSpec: [(weight: Double, color: BarbellPlateColor)] = [
        (45.0, .blue),
        (35.0, .yellow),
        (25.0, .green),
        (10.0, .white),
        (5.0, .black),
        (2.5, .silver)
    ]

    public static func defaultBarWeight(unit: String) -> Double {
        let lower = unit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (lower == "lb" || lower == "lbs") ? 45.0 : 20.0
    }

    public static func calculate(
        totalLoad: Double,
        unit: String,
        barWeight: Double? = nil
    ) -> BarbellPlateLoad? {
        guard totalLoad.isFinite else { return nil }
        let lower = unit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isPounds = lower == "lb" || lower == "lbs"
        let normalizedUnit = isPounds ? "lb" : "kg"
        let bar = barWeight ?? (isPounds ? 45.0 : 20.0)
        guard bar.isFinite, bar >= 0, bar <= 1_000, totalLoad <= 10_000, totalLoad > bar + 0.02 else { return nil }

        let perSide = (totalLoad - bar) / 2.0
        var remaining = perSide
        let spec = isPounds ? lbSpec : kgSpec
        var plates: [BarbellPlate] = []

        for item in spec {
            let count = Int(floor((remaining + 1e-4) / item.weight))
            if count > 0 {
                plates.append(BarbellPlate(weight: item.weight, count: count, color: item.color))
                remaining = max(0, remaining - Double(count) * item.weight)
            }
        }

        let cleanRemainder = remaining < 0.01 ? 0 : remaining
        guard !plates.isEmpty || cleanRemainder > 0 else { return nil }
        return BarbellPlateLoad(
            totalLoad: totalLoad,
            barWeight: bar,
            perSideLoad: perSide,
            unit: normalizedUnit,
            plates: plates,
            remainderPerSide: cleanRemainder
        )
    }
}
