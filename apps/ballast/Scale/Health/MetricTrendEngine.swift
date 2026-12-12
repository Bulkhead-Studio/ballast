// MetricTrendEngine.swift — Adapt Ballast's archive and present shared body metrics.
// INVARIANT: BulkheadSignals owns all aggregation, filtering, classification and projections.
// WHY: Labels, symbols and units stay local to Ballast's interface.

import BulkheadSignals
import Foundation

typealias ChartMetric = BodyMetric

extension HealthWeighIn {
    var measurement: BodyMeasurement {
        BodyMeasurement(date: date, weightKg: weightKg, bodyFatPercent: bodyFatPercent,
                        bmi: bmi, leanMassKg: leanMassKg, waistCm: waistCm)
    }
}

extension BodyMetric {
    func value(from entry: HealthWeighIn) -> Double? {
        value(from: entry.measurement)
    }

    var shortLabel: String {
        switch self {
        case .weight: return "Weight"
        case .bodyFat: return "Fat"
        case .leanMass: return "Lean"
        case .bmi: return "BMI"
        case .waist: return "Waist"
        }
    }

    var fullTitle: String {
        switch self {
        case .weight: return "Weight"
        case .bodyFat: return "Body Fat"
        case .leanMass: return "Lean Mass"
        case .bmi: return "BMI"
        case .waist: return "Waist"
        }
    }

    var lowercaseLabel: String {
        switch self {
        case .weight: return "weight"
        case .bodyFat: return "body fat"
        case .leanMass: return "lean mass"
        case .bmi: return "BMI"
        case .waist: return "waist"
        }
    }

    var unit: String {
        switch self {
        case .weight, .leanMass: return "kg"
        case .bodyFat: return "%"
        case .bmi: return ""
        case .waist: return "cm"
        }
    }

    var icon: String {
        switch self {
        case .weight: return "scalemass"
        case .bodyFat: return "percent"
        case .leanMass: return "figure.strengthtraining.traditional"
        case .bmi: return "figure.stand"
        case .waist: return "ruler"
        }
    }

    func formattedNumber(_ value: Double) -> String {
        let normalized = normalizedForDisplay(value)
        return String(format: "%.*f", precision, normalized)
    }

    func formattedValue(_ value: Double) -> String {
        appendUnit(to: formattedNumber(value))
    }

    func formattedSignedDelta(_ delta: Double) -> String {
        let normalized = normalizedForDisplay(delta)
        let number: String
        if normalized == 0 {
            number = String(format: "%.*f", precision, 0.0)
        } else {
            number = String(format: "%+.*f", precision, normalized)
        }
        return appendUnit(to: number)
    }

    func formattedWeeklyRate(_ ratePerWeek: Double) -> String {
        let normalized = normalizedForDisplay(ratePerWeek)
        let num = normalized == 0
            ? String(format: "%.*f", precision, 0.0)
            : String(format: "%+.*f", precision, normalized)
        switch self {
        case .bodyFat: return "\(num)%/wk"
        case .bmi: return "\(num)/wk"
        case .weight, .leanMass, .waist: return "\(num) \(unit)/wk"
        }
    }

    private func appendUnit(to number: String) -> String {
        switch self {
        case .bodyFat:
            return "\(number)%"
        case .bmi:
            return number
        case .weight, .leanMass, .waist:
            return "\(number) \(unit)"
        }
    }
}

extension TrendDirection {
    var label: String {
        switch self {
        case .decreasing: return "Decreasing"
        case .increasing: return "Increasing"
        case .steady: return "Steady"
        }
    }

    var symbolName: String {
        switch self {
        case .decreasing: return "arrow.down.circle.fill"
        case .increasing: return "arrow.up.circle.fill"
        case .steady: return "arrow.right.circle.fill"
        }
    }

    var chartTrendSymbol: String {
        switch self {
        case .decreasing: return "chart.line.downtrend.xyaxis"
        case .increasing: return "chart.line.uptrend.xyaxis"
        case .steady: return "chart.line.flattrend.xyaxis"
        }
    }
}

extension MomentumState {
    var label: String {
        switch self {
        case .accelerating: return "Accelerating"
        case .steadyPace: return "Steady Pace"
        case .slowing: return "Slowing"
        case .plateau: return "Plateau"
        case .reversing: return "Shifting"
        }
    }

    var symbolName: String {
        switch self {
        case .accelerating: return "bolt.fill"
        case .steadyPace: return "waveform.path.ecg"
        case .slowing: return "tortoise.fill"
        case .plateau: return "equal.circle.fill"
        case .reversing: return "arrow.triangle.2.circlepath"
        }
    }
}
