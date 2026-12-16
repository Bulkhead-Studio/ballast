import Foundation

enum UnitConversion {
    static func kgToLbs(_ kg: Double) -> Double { kg * 2.20462 }
    static func lbsToKg(_ lbs: Double) -> Double { lbs / 2.20462 }
    static func cmToInches(_ cm: Double) -> Double { cm / 2.54 }
    static func inchesToCm(_ inches: Double) -> Double { inches * 2.54 }

    static func heightDisplay(_ cm: Double, imperial: Bool) -> String {
        if imperial {
            let totalInches = Int((cm / 2.54).rounded())
            let feet = totalInches / 12
            let inches = totalInches % 12
            return "\(feet)'\(inches)\""
        } else {
            return "\(Int(cm.rounded())) cm"
        }
    }

    static func weightDisplay(_ kg: Double, imperial: Bool, fractionLength: Int = 1) -> String {
        if imperial {
            let lbs = kgToLbs(kg)
            return "\(lbs.formatted(.number.precision(.fractionLength(fractionLength)))) lbs"
        } else {
            return "\(kg.formatted(.number.precision(.fractionLength(fractionLength)))) kg"
        }
    }

    static func weightUnit(_ imperial: Bool) -> String {
        imperial ? "lbs" : "kg"
    }
}
