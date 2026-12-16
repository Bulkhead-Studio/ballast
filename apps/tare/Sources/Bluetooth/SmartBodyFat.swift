// SmartBodyFat.swift — Pure Sendable tape-anchored BIA body fat calibration (U.S. Navy + Woolcott RFM).
// INVARIANT: Waist/Height/Weight/BodyFat remain strictly in Apple Health; optional Neck/Hip stay local calibration constants only.
// WHY: Foot-to-foot BIA scales are highly consistent day-to-day but biased in absolute terms; anchoring to anthropometric tape measures yields accurate daily tracking.

import Foundation

enum TapeBodyFatMethod: String, Codable, Equatable, Sendable {
    case usNavy
    case rfm

    var label: String {
        switch self {
        case .usNavy: return "U.S. Navy"
        case .rfm: return "RFM (Waist + Height)"
        }
    }
}

struct TapeBodyFatEstimate: Equatable, Sendable {
    let bodyFatPercent: Double
    let method: TapeBodyFatMethod
    let waistCm: Double
    let neckCm: Double?
    let hipCm: Double?
}

struct TapeFatAnchor: Codable, Equatable, Sendable {
    let date: Date
    let estimatedFatPercent: Double
    let method: TapeBodyFatMethod
    let waistCm: Double
    let appliedOffsetPercent: Double
}

enum SmartBodyFat {
    static let minFatPercent: Double = 3.0
    static let maxFatPercent: Double = 60.0
    /// Smoothing blend factor when re-anchoring an already calibrated scale offset (65% new tape anchor, 35% prior offset).
    static let reanchorBlendWeight: Double = 0.65

    /// Computes anthropometric body fat % using U.S. Navy (Hodgdon-Beckett 1984) when optional Neck (+ Hip for female)
    /// calibration values are valid, automatically falling back to Apple Health-native RFM (Woolcott & Bergman 2018).
    static func estimate(
        waistCm: Double,
        heightCm: Double,
        sex: BiologicalSexChoice,
        neckCm: Double? = nil,
        hipCm: Double? = nil
    ) -> TapeBodyFatEstimate? {
        guard waistCm.isFinite, heightCm.isFinite,
              (30.0...220.0).contains(waistCm),
              (100.0...240.0).contains(heightCm) else {
            return nil
        }

        if let navy = usNavyFatPercent(
            waistCm: waistCm,
            heightCm: heightCm,
            sex: sex,
            neckCm: neckCm,
            hipCm: hipCm
        ) {
            return TapeBodyFatEstimate(
                bodyFatPercent: round1(clampFat(navy)),
                method: .usNavy,
                waistCm: waistCm,
                neckCm: neckCm,
                hipCm: sex == .female ? hipCm : nil
            )
        }

        let rfm = rfmFatPercent(waistCm: waistCm, heightCm: heightCm, sex: sex)
        guard rfm.isFinite else { return nil }
        return TapeBodyFatEstimate(
            bodyFatPercent: round1(clampFat(rfm)),
            method: .rfm,
            waistCm: waistCm,
            neckCm: nil,
            hipCm: nil
        )
    }

    /// U.S. Navy (Hodgdon & Beckett 1984) metric circumference equation.
    static func usNavyFatPercent(
        waistCm: Double,
        heightCm: Double,
        sex: BiologicalSexChoice,
        neckCm: Double?,
        hipCm: Double?
    ) -> Double? {
        guard let neck = neckCm, neck.isFinite, (25.0...60.0).contains(neck) else { return nil }
        switch sex {
        case .male:
            let diff = waistCm - neck
            guard diff > 2.0 else { return nil }
            let denom = 1.0324 - 0.19077 * log10(diff) + 0.15456 * log10(heightCm)
            guard denom > 0.5 else { return nil }
            return (495.0 / denom) - 450.0
        case .female:
            guard let hip = hipCm, hip.isFinite, (60.0...160.0).contains(hip) else { return nil }
            let span = waistCm + hip - neck
            guard span > 2.0 else { return nil }
            let denom = 1.29579 - 0.35004 * log10(span) + 0.22100 * log10(heightCm)
            guard denom > 0.5 else { return nil }
            return (495.0 / denom) - 450.0
        }
    }

    /// Relative Fat Mass (Woolcott & Bergman 2018, Scientific Reports; NHANES DXA n=12,581).
    /// Requires strictly Apple Health native Height + Waist Circumference + Biological Sex.
    static func rfmFatPercent(waistCm: Double, heightCm: Double, sex: BiologicalSexChoice) -> Double {
        let base = (sex == .male) ? 64.0 : 76.0
        return base - 20.0 * (heightCm / waistCm)
    }

    /// Computes a damped BIA calibration offset that anchors scale impedance to the anthropometric estimate.
    /// First anchor locks directly; subsequent tape anchors blend (65/35) so a tight tape pull never whips daily trends.
    static func anchoredOffset(
        targetFatPercent: Double,
        weightKg: Double,
        impedanceOhm: Int,
        profile: UserProfile
    ) -> Double? {
        guard let ideal = BodyComposition.calibrationOffset(
            targetFatPercent: targetFatPercent,
            weightKg: weightKg,
            impedanceOhm: impedanceOhm,
            profile: profile
        ) else {
            return nil
        }

        let blended: Double
        if profile.lastTapeAnchor != nil {
            blended = reanchorBlendWeight * ideal + (1.0 - reanchorBlendWeight) * profile.bodyFatOffsetPercent
        } else {
            blended = ideal
        }
        let rounded = (blended * 10.0).rounded() / 10.0
        return min(max(rounded, -15.0), 15.0)
    }

    private static func clampFat(_ value: Double) -> Double {
        min(max(value, minFatPercent), maxFatPercent)
    }

    private static func round1(_ value: Double) -> Double {
        let r = (value * 10.0).rounded() / 10.0
        return r == 0 ? 0.0 : r
    }
}
