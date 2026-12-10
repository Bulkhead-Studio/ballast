// WeighInGuard.swift — 3-zone wrong-person detector (Weight + Impedance + Adaptive BLE RSSI), hold expiry, and 2D deduplicator.
// INVARIANT: Pure Sendable value logic backed by UserDefaults baseline cache; never executes HKQuery (100% locked-screen safe).
// WHY: Separates close calls, ambiguous readings, and impossible >10% outliers without forcing foreground-only sync or multi-profile bloat.

import Foundation

enum WeighInGuardSensitivity: String, Codable, CaseIterable, Identifiable, Sendable {
    case strict
    case balanced
    case relaxed
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .strict: return "Strict"
        case .balanced: return "Balanced"
        case .relaxed: return "Relaxed"
        case .custom: return "Custom"
        }
    }

    func baseThresholdKg(forBaseline baselineKg: Double, customThresholdKg: Double) -> Double {
        switch self {
        case .strict:
            return max(2.0, baselineKg * 0.025)
        case .balanced:
            return max(2.5, baselineKg * 0.035)
        case .relaxed:
            return max(4.0, baselineKg * 0.06)
        case .custom:
            return WeighInGuardSettings.clampCustomThreshold(customThresholdKg)
        }
    }
}

struct WeighInGuardSettings: Codable, Equatable, Sendable {
    static let minCustomThresholdKg: Double = 1.5
    static let maxCustomThresholdKg: Double = 15.0
    static let defaultCustomThresholdKg: Double = 3.0
    static let minHoldExpiryHours: Int = 6
    static let maxHoldExpiryHours: Int = 168
    static let defaultHoldExpiryHours: Int = 48

    var isEnabled: Bool
    var sensitivity: WeighInGuardSensitivity
    var customThresholdKg: Double
    /// Silently ignore extreme background outliers (> max(8 kg, 10%) or < 15 kg) when baseline is fresh (<= 30 d).
    var ignoreExtremeOutliers: Bool
    /// Hold every background weigh-in for 1-tap Watch / Lock Screen confirmation while still auto-syncing when open.
    var confirmAllInBackground: Bool
    /// Demote same-weight readings to Hold when barefoot impedance (Ω) diverges from your learned baseline.
    var impedanceGuardEnabled: Bool
    /// Adaptive BLE proximity check: demote to Hold when your phone normally weighs nearby (>= -66 dBm) but is far away.
    var proximityGuardEnabled: Bool
    /// Auto-expire unapproved held weigh-ins after this many hours.
    var holdExpiryHours: Int

    static let `default` = WeighInGuardSettings()

    init(
        isEnabled: Bool = true,
        sensitivity: WeighInGuardSensitivity = .balanced,
        customThresholdKg: Double = WeighInGuardSettings.defaultCustomThresholdKg,
        ignoreExtremeOutliers: Bool = true,
        confirmAllInBackground: Bool = false,
        impedanceGuardEnabled: Bool = true,
        proximityGuardEnabled: Bool = true,
        holdExpiryHours: Int = WeighInGuardSettings.defaultHoldExpiryHours
    ) {
        self.isEnabled = isEnabled
        self.sensitivity = sensitivity
        self.customThresholdKg = Self.clampCustomThreshold(customThresholdKg)
        self.ignoreExtremeOutliers = ignoreExtremeOutliers
        self.confirmAllInBackground = confirmAllInBackground
        self.impedanceGuardEnabled = impedanceGuardEnabled
        self.proximityGuardEnabled = proximityGuardEnabled
        self.holdExpiryHours = Self.clampHoldExpiryHours(holdExpiryHours)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.default
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? d.isEnabled
        let rawSensitivity = try c.decodeIfPresent(String.self, forKey: .sensitivity)
        self.sensitivity = rawSensitivity.flatMap(WeighInGuardSensitivity.init(rawValue:)) ?? d.sensitivity
        let rawCustom = try c.decodeIfPresent(Double.self, forKey: .customThresholdKg) ?? d.customThresholdKg
        self.customThresholdKg = Self.clampCustomThreshold(rawCustom)
        self.ignoreExtremeOutliers = try c.decodeIfPresent(Bool.self, forKey: .ignoreExtremeOutliers) ?? d.ignoreExtremeOutliers
        self.confirmAllInBackground = try c.decodeIfPresent(Bool.self, forKey: .confirmAllInBackground) ?? d.confirmAllInBackground
        self.impedanceGuardEnabled = try c.decodeIfPresent(Bool.self, forKey: .impedanceGuardEnabled) ?? d.impedanceGuardEnabled
        self.proximityGuardEnabled = try c.decodeIfPresent(Bool.self, forKey: .proximityGuardEnabled) ?? d.proximityGuardEnabled
        let rawExpiry = try c.decodeIfPresent(Int.self, forKey: .holdExpiryHours) ?? d.holdExpiryHours
        self.holdExpiryHours = Self.clampHoldExpiryHours(rawExpiry)
    }

    static func clampCustomThreshold(_ value: Double) -> Double {
        guard value.isFinite else { return defaultCustomThresholdKg }
        return min(max(value, minCustomThresholdKg), maxCustomThresholdKg)
    }

    static func clampHoldExpiryHours(_ value: Int) -> Int {
        min(max(value, minHoldExpiryHours), maxHoldExpiryHours)
    }
}

enum WeighInHoldReason: String, Codable, Equatable, Sendable {
    case weightOutOfBand
    case impedanceMismatch
    case phoneFarAway
    case backgroundConfirmRequired
    case lightweightObject

    var shortLabel: String {
        switch self {
        case .weightOutOfBand: return "Unusual Weight"
        case .impedanceMismatch: return "Body Comp Mismatch"
        case .phoneFarAway: return "Phone Far"
        case .backgroundConfirmRequired: return "Confirm Weigh-In"
        case .lightweightObject: return "Light Object"
        }
    }

    var symbolName: String {
        switch self {
        case .weightOutOfBand: return "scalemass.fill"
        case .impedanceMismatch: return "waveform.path.ecg"
        case .phoneFarAway: return "dot.radiowaves.left.and.right"
        case .backgroundConfirmRequired: return "person.crop.circle.badge.questionmark"
        case .lightweightObject: return "shippingbox.fill"
        }
    }
}

struct BaselineWeightPoint: Codable, Equatable, Sendable {
    let date: Date
    let weightKg: Double
    let impedanceOhm: Int?
    let rssiDbm: Int?

    init(
        date: Date,
        weightKg: Double,
        impedanceOhm: Int? = nil,
        rssiDbm: Int? = nil
    ) {
        self.date = date
        self.weightKg = weightKg
        self.impedanceOhm = impedanceOhm
        self.rssiDbm = rssiDbm
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.date = try c.decode(Date.self, forKey: .date)
        self.weightKg = try c.decode(Double.self, forKey: .weightKg)
        self.impedanceOhm = try c.decodeIfPresent(Int.self, forKey: .impedanceOhm)
        self.rssiDbm = try c.decodeIfPresent(Int.self, forKey: .rssiDbm)
    }
}

struct WeighInGuardBand: Equatable, Sendable {
    let baselineKg: Double
    let thresholdKg: Double
    let hardIgnoreThresholdKg: Double
    let allowsSilentIgnore: Bool
    let medianImpedanceOhm: Int?
    let impedanceThresholdOhm: Int?
    let medianNearRSSIDbm: Int?
    let farRSSIThresholdDbm: Int?

    var minAcceptedKg: Double { max(0, baselineKg - thresholdKg) }
    var maxAcceptedKg: Double { baselineKg + thresholdKg }
}

enum WeighInGuardVerdict: Equatable, Sendable {
    case accept(baselineKg: Double?, thresholdKg: Double?)
    case hold(
        reason: WeighInHoldReason,
        baselineKg: Double,
        deltaKg: Double,
        thresholdKg: Double,
        baselineImpedanceOhm: Int? = nil,
        baselineRSSIDbm: Int? = nil
    )
    case ignore(
        reason: WeighInHoldReason,
        baselineKg: Double,
        deltaKg: Double,
        hardThresholdKg: Double
    )
}

struct HeldWeighIn: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let date: Date
    let weightKg: Double
    let impedanceOhm: Int?
    let rssiDbm: Int?
    let reason: WeighInHoldReason
    let baselineKg: Double
    let deltaKg: Double
    let thresholdKg: Double
    let baselineImpedanceOhm: Int?
    let baselineRSSIDbm: Int?
    let capturedInBackground: Bool

    init(
        id: UUID = UUID(),
        date: Date,
        weightKg: Double,
        impedanceOhm: Int?,
        rssiDbm: Int? = nil,
        reason: WeighInHoldReason = .weightOutOfBand,
        baselineKg: Double,
        deltaKg: Double,
        thresholdKg: Double,
        baselineImpedanceOhm: Int? = nil,
        baselineRSSIDbm: Int? = nil,
        capturedInBackground: Bool
    ) {
        self.id = id
        self.date = date
        self.weightKg = weightKg
        self.impedanceOhm = impedanceOhm
        self.rssiDbm = rssiDbm
        self.reason = reason
        self.baselineKg = baselineKg
        self.deltaKg = deltaKg
        self.thresholdKg = thresholdKg
        self.baselineImpedanceOhm = baselineImpedanceOhm
        self.baselineRSSIDbm = baselineRSSIDbm
        self.capturedInBackground = capturedInBackground
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let weight = try c.decode(Double.self, forKey: .weightKg)
        let baseline = try c.decodeIfPresent(Double.self, forKey: .baselineKg) ?? weight
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        self.weightKg = weight
        self.impedanceOhm = try c.decodeIfPresent(Int.self, forKey: .impedanceOhm)
        self.rssiDbm = try c.decodeIfPresent(Int.self, forKey: .rssiDbm)
        let rawReason = try c.decodeIfPresent(String.self, forKey: .reason)
        self.reason = rawReason.flatMap(WeighInHoldReason.init(rawValue:)) ?? .weightOutOfBand
        self.baselineKg = baseline
        self.deltaKg = try c.decodeIfPresent(Double.self, forKey: .deltaKg) ?? (weight - baseline)
        self.thresholdKg = try c.decodeIfPresent(Double.self, forKey: .thresholdKg) ?? WeighInGuardSettings.defaultCustomThresholdKg
        self.baselineImpedanceOhm = try c.decodeIfPresent(Int.self, forKey: .baselineImpedanceOhm)
        self.baselineRSSIDbm = try c.decodeIfPresent(Int.self, forKey: .baselineRSSIDbm)
        self.capturedInBackground = try c.decodeIfPresent(Bool.self, forKey: .capturedInBackground) ?? false
    }

    /// Concise badge text explaining why this reading was held (e.g. "+4.1 kg", "615 Ω vs 460 Ω", "Far -82 dBm").
    var reasonBadgeText: String {
        switch reason {
        case .weightOutOfBand:
            return String(format: "%+.1f kg", deltaKg)
        case .impedanceMismatch:
            if let z = impedanceOhm, let baseZ = baselineImpedanceOhm {
                return "\(z) vs \(baseZ) Ω"
            }
            return "Body Comp"
        case .phoneFarAway:
            if let rssi = rssiDbm {
                return "Far · \(rssi) dBm"
            }
            return "Phone Far"
        case .backgroundConfirmRequired:
            return "Confirm"
        case .lightweightObject:
            return "Light Object"
        }
    }

    /// Concise contextual detail line for both Held sheets and Watch/Lock Screen notifications.
    var reasonDetailText: String {
        switch reason {
        case .weightOutOfBand:
            return String(format: "%+.1f kg vs %.1f kg baseline (±%.1f kg)", deltaKg, baselineKg, thresholdKg)
        case .impedanceMismatch:
            if let z = impedanceOhm, let baseZ = baselineImpedanceOhm {
                return "Impedance \(z) Ω vs \(baseZ) Ω baseline · Possible other person"
            }
            return "Impedance differed from your baseline"
        case .phoneFarAway:
            if let rssi = rssiDbm, let baseRSSI = baselineRSSIDbm {
                return "Phone was far (\(rssi) dBm vs usual \(baseRSSI) dBm)"
            }
            return "Phone was far from the scale"
        case .backgroundConfirmRequired:
            return String(format: "Close to %.1f kg baseline · Confirm before syncing", baselineKg)
        case .lightweightObject:
            return "Under 15 kg · Likely an object or pet"
        }
    }
}

/// Snapshot persisted briefly after an automatic background/foreground sync so "Not Me · Remove" can roll back atomically.
struct AutoSyncedReceipt: Codable, Equatable, Sendable {
    let id: UUID
    let externalUUID: String
    let date: Date
    let weightKg: Double
    let sampleUUIDs: [UUID]
    let previousImpedanceWeightKg: Double?
    let previousImpedanceOhm: Int?
    let previousRSSIDbm: Int?
}

enum WeighInGuard {
    static let minimumDetectableWeightKg: Double = 2.0
    static let minimumBaselineWeightKg: Double = 15.0
    static let maxBaselineHistoryCount = 20
    static let maxHeldWeighInsCount = 50
    static let maxAutoSyncedReceiptsCount = 10

    static let recentWindowDays: Double = 14.0
    static let minRecentWindowPoints = 3
    static let fallbackRecentCount = 5
    static let gapWideningStartDays: Double = 7.0
    static let gapWideningRateKgPerDay: Double = 0.10
    static let maxGapWideningKg: Double = 2.5

    // Zone 3: physically impossible overnight outlier bounds (> max(8 kg, 10%)).
    static let hardIgnoreMinimumKg: Double = 8.0
    static let hardIgnoreFraction: Double = 0.10
    static let hardIgnoreGapRateKgPerDay: Double = 0.20
    static let maxHardIgnoreGapWideningKg: Double = 6.0
    static let maxSilentIgnoreGapDays: Double = 30.0

    // 2D Impedance guard bounds (barefoot 200...1200 Ω).
    static let validImpedanceRange = 200...1200
    static let minImpedanceBaselinePoints = 3
    static let maxSignalBaselineSamples = 10
    static let minImpedanceThresholdOhm = 65
    static let impedanceThresholdFraction: Double = 0.14

    // Adaptive BLE proximity bounds (dBm).
    static let validRSSIRange = -110 ... -15
    static let minProximityBaselinePoints = 3
    static let nearBaselineCutoffDbm = -66
    static let proximityDropMarginDbm = 15
    static let maxFarCutoffDbm = -72

    static func isValidImpedance(_ ohm: Int?) -> Bool {
        guard let ohm else { return false }
        return validImpedanceRange.contains(ohm)
    }

    static func isValidRSSI(_ rssiDbm: Int?) -> Bool {
        guard let rssiDbm else { return false }
        return validRSSIRange.contains(rssiDbm)
    }

    /// Combines multiple RSSI samples captured during a single 3–6 s weigh-in session.
    /// Uses strongest reading for 1–2 samples (resists brief body-shadow fades) and median for >= 3 samples.
    static func representativeRSSI(_ samples: [Int]) -> Int? {
        let valid = samples.filter { validRSSIRange.contains($0) }
        guard !valid.isEmpty else { return nil }
        if valid.count <= 2 {
            return valid.max()
        }
        guard let med = median(valid.map(Double.init)) else { return valid.max() }
        return Int(med.rounded())
    }

    /// Evaluates whether a stable BLE scale reading should be Auto-Accepted (Zone 1), Held (Zone 2), or Silently Ignored (Zone 3).
    static func evaluate(
        weightKg: Double,
        impedanceOhm: Int? = nil,
        rssiDbm: Int? = nil,
        sampleDate: Date = Date(),
        capturedInBackground: Bool = true,
        baselineHistory: [BaselineWeightPoint],
        settings: WeighInGuardSettings
    ) -> WeighInGuardVerdict {
        guard settings.isEnabled else {
            return .accept(baselineKg: nil, thresholdKg: nil)
        }

        let validZ = isValidImpedance(impedanceOhm) ? impedanceOhm : nil
        let validRSSI = isValidRSSI(rssiDbm) ? rssiDbm : nil

        guard let band = acceptedBand(
            baselineHistory: baselineHistory,
            referenceDate: sampleDate,
            settings: settings
        ) else {
            if weightKg < minimumBaselineWeightKg {
                if capturedInBackground && settings.ignoreExtremeOutliers {
                    return .ignore(
                        reason: .lightweightObject,
                        baselineKg: minimumBaselineWeightKg,
                        deltaKg: weightKg - minimumBaselineWeightKg,
                        hardThresholdKg: 0.0
                    )
                }
                return .hold(
                    reason: .lightweightObject,
                    baselineKg: minimumBaselineWeightKg,
                    deltaKg: weightKg - minimumBaselineWeightKg,
                    thresholdKg: 0.0
                )
            }
            if capturedInBackground && settings.confirmAllInBackground {
                return .hold(
                    reason: .backgroundConfirmRequired,
                    baselineKg: weightKg,
                    deltaKg: 0.0,
                    thresholdKg: 0.0
                )
            }
            return .accept(baselineKg: nil, thresholdKg: nil)
        }

        let deltaKg = weightKg - band.baselineKg

        // Zone 3: lightweight objects (< 15 kg) and physically impossible overnight jumps (> max(8 kg, 10%)).
        // Never silently ignored when Tare is open in foreground so deliberate testing remains visible.
        if weightKg < minimumBaselineWeightKg {
            if capturedInBackground && settings.ignoreExtremeOutliers {
                return .ignore(
                    reason: .lightweightObject,
                    baselineKg: band.baselineKg,
                    deltaKg: deltaKg,
                    hardThresholdKg: band.hardIgnoreThresholdKg
                )
            }
            return .hold(
                reason: .lightweightObject,
                baselineKg: band.baselineKg,
                deltaKg: deltaKg,
                thresholdKg: band.thresholdKg,
                baselineImpedanceOhm: band.medianImpedanceOhm,
                baselineRSSIDbm: band.medianNearRSSIDbm
            )
        }

        if capturedInBackground,
           settings.ignoreExtremeOutliers,
           band.allowsSilentIgnore,
           abs(deltaKg) > band.hardIgnoreThresholdKg + 1e-9 {
            return .ignore(
                reason: .weightOutOfBand,
                baselineKg: band.baselineKg,
                deltaKg: deltaKg,
                hardThresholdKg: band.hardIgnoreThresholdKg
            )
        }

        // Zone 2: ambiguous close calls -> Hold locally with auto-expiry.
        if abs(deltaKg) > band.thresholdKg + 1e-9 {
            return .hold(
                reason: .weightOutOfBand,
                baselineKg: band.baselineKg,
                deltaKg: deltaKg,
                thresholdKg: band.thresholdKg,
                baselineImpedanceOhm: band.medianImpedanceOhm,
                baselineRSSIDbm: band.medianNearRSSIDbm
            )
        }

        if settings.impedanceGuardEnabled,
           let z = validZ,
           let medZ = band.medianImpedanceOhm,
           let zThresh = band.impedanceThresholdOhm,
           abs(z - medZ) > zThresh {
            return .hold(
                reason: .impedanceMismatch,
                baselineKg: band.baselineKg,
                deltaKg: deltaKg,
                thresholdKg: band.thresholdKg,
                baselineImpedanceOhm: medZ,
                baselineRSSIDbm: band.medianNearRSSIDbm
            )
        }

        if capturedInBackground,
           settings.proximityGuardEnabled,
           let rssi = validRSSI,
           let farCutoff = band.farRSSIThresholdDbm,
           rssi < farCutoff {
            return .hold(
                reason: .phoneFarAway,
                baselineKg: band.baselineKg,
                deltaKg: deltaKg,
                thresholdKg: band.thresholdKg,
                baselineImpedanceOhm: band.medianImpedanceOhm,
                baselineRSSIDbm: band.medianNearRSSIDbm
            )
        }

        if capturedInBackground && settings.confirmAllInBackground {
            return .hold(
                reason: .backgroundConfirmRequired,
                baselineKg: band.baselineKg,
                deltaKg: deltaKg,
                thresholdKg: band.thresholdKg,
                baselineImpedanceOhm: band.medianImpedanceOhm,
                baselineRSSIDbm: band.medianNearRSSIDbm
            )
        }

        // Zone 1: close match on Weight + Impedance + Proximity -> Auto-Accept (with Not Me · Remove notification action).
        return .accept(baselineKg: band.baselineKg, thresholdKg: band.thresholdKg)
    }

    /// Computes the robust median baseline, auto-accept band, hard-ignore bound, and learned impedance/RSSI bands.
    static func acceptedBand(
        baselineHistory: [BaselineWeightPoint],
        referenceDate: Date = Date(),
        settings: WeighInGuardSettings
    ) -> WeighInGuardBand? {
        let valid = baselineHistory
            .filter { $0.weightKg > minimumBaselineWeightKg && $0.weightKg.isFinite }
            .sorted { $0.date > $1.date }
        guard !valid.isEmpty else { return nil }

        let priorOrEqual = valid.filter { $0.date <= referenceDate }
        let ordered = priorOrEqual.isEmpty ? valid : priorOrEqual

        let cutoff = referenceDate.addingTimeInterval(-recentWindowDays * 86_400.0)
        let recent14d = ordered.filter { $0.date >= cutoff }

        let window: [BaselineWeightPoint]
        if recent14d.count >= minRecentWindowPoints {
            window = recent14d
        } else {
            window = Array(ordered.prefix(fallbackRecentCount))
        }

        guard let baselineKg = median(window.map(\.weightKg)),
              let mostRecentDate = ordered.first?.date else {
            return nil
        }

        let baseThreshold = settings.sensitivity.baseThresholdKg(
            forBaseline: baselineKg,
            customThresholdKg: settings.customThresholdKg
        )
        let daysSinceMostRecent = max(0.0, referenceDate.timeIntervalSince(mostRecentDate) / 86_400.0)
        let gapBonus = daysSinceMostRecent > gapWideningStartDays
            ? min(maxGapWideningKg, (daysSinceMostRecent - gapWideningStartDays) * gapWideningRateKgPerDay)
            : 0.0
        let effectiveAutoThreshold = baseThreshold + gapBonus

        let hardBase = max(hardIgnoreMinimumKg, baselineKg * hardIgnoreFraction)
        let hardGapBonus = daysSinceMostRecent > gapWideningStartDays
            ? min(maxHardIgnoreGapWideningKg, (daysSinceMostRecent - gapWideningStartDays) * hardIgnoreGapRateKgPerDay)
            : 0.0
        let hardIgnoreThreshold = max(hardBase + hardGapBonus, effectiveAutoThreshold + 1.0)
        let allowsSilentIgnore = daysSinceMostRecent <= maxSilentIgnoreGapDays

        // Learned barefoot impedance baseline (requires >= 3 recent barefoot points).
        let recentImpedances = ordered
            .compactMap { pt -> Int? in
                guard let z = pt.impedanceOhm, validImpedanceRange.contains(z) else { return nil }
                return z
            }
            .prefix(maxSignalBaselineSamples)
        let medianImpedanceOhm: Int?
        let impedanceThresholdOhm: Int?
        if recentImpedances.count >= minImpedanceBaselinePoints,
           let medZ = median(recentImpedances.map(Double.init)) {
            let roundedMedZ = Int(medZ.rounded())
            medianImpedanceOhm = roundedMedZ
            impedanceThresholdOhm = max(
                minImpedanceThresholdOhm,
                Int((Double(roundedMedZ) * impedanceThresholdFraction).rounded())
            )
        } else {
            medianImpedanceOhm = nil
            impedanceThresholdOhm = nil
        }

        // Self-calibrating BLE proximity baseline: only activates if the user's normal weigh-in RSSI is near (>= -66 dBm).
        let recentRSSIs = ordered
            .compactMap { pt -> Int? in
                guard let rssi = pt.rssiDbm, validRSSIRange.contains(rssi) else { return nil }
                return rssi
            }
            .prefix(maxSignalBaselineSamples)
        let medianNearRSSIDbm: Int?
        let farRSSIThresholdDbm: Int?
        if recentRSSIs.count >= minProximityBaselinePoints,
           let medRSSI = median(recentRSSIs.map(Double.init)) {
            let roundedRSSI = Int(medRSSI.rounded())
            if roundedRSSI >= nearBaselineCutoffDbm {
                medianNearRSSIDbm = roundedRSSI
                farRSSIThresholdDbm = min(roundedRSSI - proximityDropMarginDbm, maxFarCutoffDbm)
            } else {
                medianNearRSSIDbm = nil
                farRSSIThresholdDbm = nil
            }
        } else {
            medianNearRSSIDbm = nil
            farRSSIThresholdDbm = nil
        }

        return WeighInGuardBand(
            baselineKg: baselineKg,
            thresholdKg: effectiveAutoThreshold,
            hardIgnoreThresholdKg: hardIgnoreThreshold,
            allowsSilentIgnore: allowsSilentIgnore,
            medianImpedanceOhm: medianImpedanceOhm,
            impedanceThresholdOhm: impedanceThresholdOhm,
            medianNearRSSIDbm: medianNearRSSIDbm,
            farRSSIThresholdDbm: farRSSIThresholdDbm
        )
    }

    /// Prunes unapproved held suggestions older than `expiryHours` so ignored roommate readings silently evaporate.
    static func pruningExpired(
        _ items: [HeldWeighIn],
        now: Date = Date(),
        expiryHours: Int
    ) -> (active: [HeldWeighIn], expiredIDs: [UUID]) {
        let ttlSeconds = Double(WeighInGuardSettings.clampHoldExpiryHours(expiryHours)) * 3600.0
        var active: [HeldWeighIn] = []
        var expiredIDs: [UUID] = []
        active.reserveCapacity(items.count)
        for item in items {
            if now.timeIntervalSince(item.date) >= ttlSeconds {
                expiredIDs.append(item.id)
            } else {
                active.append(item)
            }
        }
        return (active, expiredIDs)
    }

    /// Appends an accepted weight point into the bounded newest-first baseline ring buffer.
    static func appendingBaselinePoint(
        _ point: BaselineWeightPoint,
        to history: [BaselineWeightPoint],
        maxCount: Int = maxBaselineHistoryCount
    ) -> [BaselineWeightPoint] {
        guard point.weightKg > minimumBaselineWeightKg, point.weightKg.isFinite, maxCount > 0 else {
            return history
        }
        var updated = history
        updated.append(point)
        updated.sort { $0.date > $1.date }
        return Array(updated.prefix(maxCount))
    }

    /// Removes a rolled-back weigh-in point from the baseline buffer (used by Not Me · Remove undo).
    static func removingBaselinePoint(
        date: Date,
        weightKg: Double,
        from history: [BaselineWeightPoint]
    ) -> [BaselineWeightPoint] {
        var updated = history
        if let idx = updated.firstIndex(where: {
            abs($0.date.timeIntervalSince(date)) <= 5.0 && abs($0.weightKg - weightKg) < 0.02
        }) {
            updated.remove(at: idx)
        }
        return updated
    }

    /// Extracts a bounded newest-first baseline ring buffer from Apple Health entries while preserving
    /// locally captured BLE metadata (impedance Ω and RSSI dBm) that HealthKit does not store.
    static func baselinePoints(
        from weighIns: [HealthWeighIn],
        preservingMetadataFrom existing: [BaselineWeightPoint] = [],
        maxCount: Int = maxBaselineHistoryCount
    ) -> [BaselineWeightPoint] {
        guard maxCount > 0 else { return [] }
        let sorted = weighIns
            .filter { $0.weightKg > minimumBaselineWeightKg && $0.weightKg.isFinite }
            .sorted { $0.date > $1.date }
            .prefix(maxCount)

        return sorted.map { entry in
            let matched = existing.first {
                abs($0.date.timeIntervalSince(entry.date)) <= 120.0
                    && abs($0.weightKg - entry.weightKg) < 0.05
            }
            return BaselineWeightPoint(
                date: entry.date,
                weightKg: entry.weightKg,
                impedanceOhm: matched?.impedanceOhm,
                rssiDbm: matched?.rssiDbm
            )
        }
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return sorted[mid]
    }
}

enum WeighInDeduplicator {
    static let defaultWindowSeconds: TimeInterval = 25.0
    static let sameWeightToleranceKg: Double = 0.5
    static let differentImpedanceToleranceOhm: Int = 40

    /// Suppresses duplicate lock frames ONLY for the same person (< 0.5 kg and < 40 Ω apart) within the dedup window.
    /// WHY: If a same-weight partner with different body composition steps off, the owner stepping on 10s later is never dropped.
    static func shouldSuppress(
        weightKg: Double,
        impedanceOhm: Int? = nil,
        now: TimeInterval,
        lastCommitEpoch: TimeInterval,
        lastCommitWeightKg: Double,
        lastCommitImpedanceOhm: Int? = nil,
        windowSeconds: TimeInterval = defaultWindowSeconds
    ) -> Bool {
        guard lastCommitWeightKg > 0 else { return false }
        let elapsed = now - lastCommitEpoch
        guard elapsed >= 0, elapsed < windowSeconds else { return false }
        guard abs(weightKg - lastCommitWeightKg) < sameWeightToleranceKg else { return false }

        if let z1 = impedanceOhm,
           let z2 = lastCommitImpedanceOhm,
           WeighInGuard.validImpedanceRange.contains(z1),
           WeighInGuard.validImpedanceRange.contains(z2),
           abs(z1 - z2) >= differentImpedanceToleranceOhm {
            return false
        }
        return true
    }
}
