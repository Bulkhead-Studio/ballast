// BodyCompositionTests.swift — Unit tests for BIA equations, barefoot impedance guards, OLS fitting, and chart downsampling.
// INVARIANT: Uses strictly synthetic fixture datasets (zero personal health records).
// WHY: Proves impedance bounds, formula continuity, OLS convergence/rejection gates, and multi-metric TrendBucket aggregation.

import Foundation
import Testing
@testable import Ballast

@Suite("BodyComposition & OLS Baseline")
struct BodyCompositionTests {
    @Test func barefootImpedanceGuardRejectsSocksAndOutOfRangeValues() {
        let profile = UserProfile(heightCm: 178, ageYears: 34, sex: .male, isAthlete: false, formula: .yolanda)

        // Socks / no impedance (< 200 Ohm) still returns BMI, never fabricates body fat or lean mass.
        let lowZ = BodyComposition.compute(weightKg: 76.0, impedanceOhm: 199, profile: profile)
        #expect(lowZ.bmi != nil)
        #expect(lowZ.bodyFatPercent == nil)
        #expect(lowZ.leanBodyMassKg == nil)

        // Nil impedance returns BMI only.
        let nilZ = BodyComposition.compute(weightKg: 76.0, impedanceOhm: nil, profile: profile)
        #expect(nilZ.bmi != nil)
        #expect(nilZ.bodyFatPercent == nil)
        #expect(nilZ.leanBodyMassKg == nil)

        // Above 1200 Ohm upper bound is rejected.
        let highZ = BodyComposition.compute(weightKg: 76.0, impedanceOhm: 1201, profile: profile)
        #expect(highZ.bmi != nil)
        #expect(highZ.bodyFatPercent == nil)
        #expect(highZ.leanBodyMassKg == nil)

        // Boundary values 200 Ohm and 1200 Ohm succeed.
        let minValid = BodyComposition.compute(weightKg: 76.0, impedanceOhm: 200, profile: profile)
        let maxValid = BodyComposition.compute(weightKg: 76.0, impedanceOhm: 1200, profile: profile)
        #expect(minValid.bodyFatPercent != nil)
        #expect(minValid.leanBodyMassKg != nil)
        #expect(maxValid.bodyFatPercent != nil)
        #expect(maxValid.leanBodyMassKg != nil)
    }

    @Test func invalidWeightOrHeightReturnsEmptyMetrics() {
        let validProfile = UserProfile(heightCm: 175, ageYears: 30, sex: .male)
        let tinyWeight = BodyComposition.compute(weightKg: 15.0, impedanceOhm: 500, profile: validProfile)
        #expect(tinyWeight == BodyMetrics(bmi: nil, bodyFatPercent: nil, leanBodyMassKg: nil))

        let shortProfile = UserProfile(heightCm: 99, ageYears: 30, sex: .male)
        let badHeight = BodyComposition.compute(weightKg: 70.0, impedanceOhm: 500, profile: shortProfile)
        #expect(badHeight == BodyMetrics(bmi: nil, bodyFatPercent: nil, leanBodyMassKg: nil))

        let tallProfile = UserProfile(heightCm: 241, ageYears: 30, sex: .female)
        let tooTall = BodyComposition.compute(weightKg: 70.0, impedanceOhm: 500, profile: tallProfile)
        #expect(tooTall == BodyMetrics(bmi: nil, bodyFatPercent: nil, leanBodyMassKg: nil))
    }

    @Test func formulasAndAthleteModesProduceConsistentMetrics() {
        let weight = 75.0
        let heightCm = 180.0
        let bmi = weight / (1.80 * 1.80)

        let stdMale = UserProfile(heightCm: heightCm, ageYears: 35, sex: .male, isAthlete: false, formula: .yolanda)
        let expectedStdMale = 1.524 * bmi + 0.103 * 35.0 - 21.992 - 500.0 / 500.0
        let rawStdMale = BodyComposition.rawFatPercent(weightKg: weight, impedanceOhm: 500, profile: stdMale)
        #expect(rawStdMale != nil)
        #expect(abs((rawStdMale ?? 0) - expectedStdMale) < 1e-6)

        let athMale = UserProfile(heightCm: heightCm, ageYears: 35, sex: .male, isAthlete: true, formula: .yolanda)
        let expectedAthMale = 0.757 * bmi + 0.032 * 35.0 - 6.350
        let rawAthMale = BodyComposition.rawFatPercent(weightKg: weight, impedanceOhm: 500, profile: athMale)
        #expect(abs((rawAthMale ?? 0) - expectedAthMale) < 1e-6)
        #expect((rawAthMale ?? 100) < (rawStdMale ?? 0))

        let stdFemale = UserProfile(heightCm: 165, ageYears: 30, sex: .female, isAthlete: false, formula: .yolanda)
        let athFemale = UserProfile(heightCm: 165, ageYears: 30, sex: .female, isAthlete: true, formula: .yolanda)
        let rawStdFemale = BodyComposition.rawFatPercent(weightKg: 60.0, impedanceOhm: 520, profile: stdFemale) ?? 0
        let rawAthFemale = BodyComposition.rawFatPercent(weightKg: 60.0, impedanceOhm: 520, profile: athFemale) ?? 0
        #expect(abs(rawAthFemale - rawStdFemale * 0.78) < 1e-6)

        let jebbStd = UserProfile(heightCm: heightCm, ageYears: 35, sex: .male, isAthlete: false, formula: .jebb)
        let jebbAth = UserProfile(heightCm: heightCm, ageYears: 35, sex: .male, isAthlete: true, formula: .jebb)
        let rawJebbStd = BodyComposition.rawFatPercent(weightKg: weight, impedanceOhm: 500, profile: jebbStd) ?? 0
        let rawJebbAth = BodyComposition.rawFatPercent(weightKg: weight, impedanceOhm: 500, profile: jebbAth) ?? 0
        #expect(abs(rawJebbAth - rawJebbStd * 0.85) < 1e-6)

        // Lean mass is strictly weight * (1 - fatPct / 100).
        let computed = BodyComposition.compute(weightKg: weight, impedanceOhm: 500, profile: stdMale)
        let expectedLean = weight * (1.0 - (computed.bodyFatPercent ?? 0) / 100.0)
        #expect(abs((computed.leanBodyMassKg ?? 0) - expectedLean) < 1e-6)
    }

    @Test func calibrationOffsetRoundsClampsAndMatchesTarget() {
        var profile = UserProfile(heightCm: 178, ageYears: 32, sex: .male, isAthlete: false, formula: .yolanda)
        let offset = BodyComposition.calibrationOffset(
            targetFatPercent: 14.5,
            weightKg: 78.0,
            impedanceOhm: 480,
            profile: profile
        )
        #expect(offset != nil)

        profile.bodyFatOffsetPercent = offset ?? 0
        let calibrated = BodyComposition.compute(weightKg: 78.0, impedanceOhm: 480, profile: profile)
        #expect(abs((calibrated.bodyFatPercent ?? 0) - 14.5) <= 0.1)

        // Extreme targets clamp cleanly to [-15, +15].
        let hugePositive = BodyComposition.calibrationOffset(targetFatPercent: 80.0, weightKg: 78.0, impedanceOhm: 480, profile: profile)
        let hugeNegative = BodyComposition.calibrationOffset(targetFatPercent: 1.0, weightKg: 78.0, impedanceOhm: 480, profile: profile)
        #expect(hugePositive == 15.0)
        #expect(hugeNegative == -15.0)

        // Invalid impedance returns nil offset.
        #expect(BodyComposition.calibrationOffset(targetFatPercent: 15.0, weightKg: 78.0, impedanceOhm: 100, profile: profile) == nil)
    }

    @Test func olsFitRecoversSyntheticLinearBaselineAndEnforcesImpedanceGuard() {
        let heightCm = 180.0
        let h2 = 1.80 * 1.80
        let trueSlope = 0.82
        let trueIntercept = -5.40

        // Pure synthetic dataset across 70.0 kg ... 81.5 kg (24 samples, 11.5 kg span).
        let samples: [(weightKg: Double, fatPercent: Double)] = (0..<24).map { idx in
            let kg = 70.0 + Double(idx) * 0.5
            let bmi = kg / h2
            let fat = trueSlope * bmi + trueIntercept
            return (kg, fat)
        }

        let fitted = BodyComposition.fitLearnedBaseline(
            sourceName: "SyntheticArchive",
            samples: samples,
            heightCm: heightCm
        )
        #expect(fitted != nil)
        #expect(fitted?.sourceName == "SyntheticArchive")
        #expect(fitted?.sampleCount == 24)
        #expect(abs((fitted?.bmiSlope ?? 0) - trueSlope) < 1e-6)
        #expect(abs((fitted?.intercept ?? 0) - trueIntercept) < 1e-6)
        #expect((fitted?.rSquared ?? 0) > 0.9999)
        #expect((fitted?.maePercent ?? 1) < 1e-6)

        // Learned formula predicts accurately with valid impedance and STILL rejects socks (< 200 Ohm).
        let learnedProfile = UserProfile(
            heightCm: heightCm,
            ageYears: 32,
            sex: .male,
            isAthlete: false,
            formula: .learned,
            learnedBaseline: fitted
        )
        let barefoot = BodyComposition.compute(weightKg: 75.0, impedanceOhm: 510, profile: learnedProfile)
        let expectedFat = trueSlope * (75.0 / h2) + trueIntercept
        #expect(abs((barefoot.bodyFatPercent ?? 0) - expectedFat) < 1e-6)

        let withSocks = BodyComposition.compute(weightKg: 75.0, impedanceOhm: 150, profile: learnedProfile)
        #expect(withSocks.bodyFatPercent == nil)
        #expect(withSocks.leanBodyMassKg == nil)
        #expect(withSocks.bmi != nil)
    }

    @Test func olsFitRejectsInsufficientNoisyOrOutOfBoundsHistories() {
        let heightCm = 175.0

        // Fewer than 15 samples -> nil.
        let tooFew = (0..<14).map { (70.0 + Double($0) * 0.5, 14.0 + Double($0) * 0.2) }
        #expect(BodyComposition.fitLearnedBaseline(sourceName: "Short", samples: tooFew, heightCm: heightCm) == nil)

        // Span < 2.0 kg -> nil.
        let narrowSpan = (0..<20).map { (75.0 + Double($0) * 0.05, 15.0 + Double($0) * 0.02) }
        #expect(BodyComposition.fitLearnedBaseline(sourceName: "Narrow", samples: narrowSpan, heightCm: heightCm) == nil)

        // Low R² (oscillating noise unrelated to BMI) -> nil.
        let noisy = (0..<24).map { idx -> (Double, Double) in
            let kg = 70.0 + Double(idx) * 0.5
            let fat = (idx % 2 == 0) ? 12.0 : 28.0
            return (kg, fat)
        }
        #expect(BodyComposition.fitLearnedBaseline(sourceName: "Noisy", samples: noisy, heightCm: heightCm) == nil)

        // Unphysiological slope (> 3.0) -> nil.
        let h2 = 1.75 * 1.75
        let steep = (0..<20).map { idx -> (Double, Double) in
            let kg = 65.0 + Double(idx) * 0.5
            let bmi = kg / h2
            return (kg, 4.0 * bmi - 60.0)
        }
        #expect(BodyComposition.fitLearnedBaseline(sourceName: "Steep", samples: steep, heightCm: heightCm) == nil)

        // Learned formula with nil learnedBaseline falls back cleanly to Yolanda.
        let fallbackProfile = UserProfile(heightCm: 175, ageYears: 32, sex: .male, formula: .learned, learnedBaseline: nil)
        let yolandaProfile = UserProfile(heightCm: 175, ageYears: 32, sex: .male, formula: .yolanda)
        #expect(
            BodyComposition.compute(weightKg: 74.0, impedanceOhm: 500, profile: fallbackProfile)
                == BodyComposition.compute(weightKg: 74.0, impedanceOhm: 500, profile: yolandaProfile)
        )
    }

    @Test func userProfileDecodesForwardCompatiblePartialJSON() throws {
        let minimalJSON = Data(#"{"heightCm": 182}"#.utf8)
        let decoded = try JSONDecoder().decode(UserProfile.self, from: minimalJSON)
        #expect(decoded.heightCm == 182)
        #expect(decoded.ageYears == UserProfile.default.ageYears)
        #expect(decoded.formula == .yolanda)
        #expect(decoded.learnedBaseline == nil)

        let full = UserProfile(
            heightCm: 176,
            ageYears: 38,
            sex: .female,
            isAthlete: true,
            formula: .learned,
            bodyFatOffsetPercent: -0.4,
            hasCalibratedBaseline: true,
            learnedBaseline: LearnedBaseline(
                sourceName: "Poise",
                bmiSlope: 0.9,
                intercept: -4.2,
                sampleCount: 40,
                rSquared: 0.98,
                maePercent: 0.12
            )
        )
        let encoded = try JSONEncoder().encode(full)
        let roundTripped = try JSONDecoder().decode(UserProfile.self, from: encoded)
        #expect(roundTripped == full)
    }
}
