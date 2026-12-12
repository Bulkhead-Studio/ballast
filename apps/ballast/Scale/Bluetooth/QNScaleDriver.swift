// QNScaleDriver.swift — Shenzhen Yolanda / Qingniu (QN-Scale) Type 1 & Type 2 BLE driver + BIA math & OLS baseline learning.
// INVARIANT: Type 1 routes 0x13/0x20 -> FFE3 and 0x02 time -> FFE4; Type 2 routes all writes -> FFF2 with response.
// WHY: Verified live on Yoleo V63.0 (Telink TLSR8266, FFE0-only) and Renpho/Libra CS20C1 (FFE0 adv -> FFF0 GATT).

import Foundation

struct QNScaleDriver: ScaleDriver {
    static let serviceT1 = "FFE0"
    static let charT1Notify = "FFE1"
    static let charT1Indicate = "FFE2"
    static let charT1WriteConfig = "FFE3"
    static let charT1WriteTime = "FFE4"

    static let serviceT2 = "FFF0"
    static let charT2Notify = "FFF1"
    static let charT2WriteShared = "FFF2"

    let id = "qn-scale"
    let displayName = "Qingniu / Yolanda (QN-Scale)"
    let discoveryServiceUUIDs = [serviceT1, serviceT2]
    let gattServiceUUIDs = [serviceT1, serviceT2]
    let supportsPendingConnect = true

    func matches(name: String?, advertisedServices: [String], manufacturerData: Data?) -> Bool {
        let upper = Set(advertisedServices.map { $0.uppercased() })
        if upper.contains(Self.serviceT1) || upper.contains(Self.serviceT2) {
            return true
        }
        let lowerName = (name ?? "").lowercased()
        return lowerName.contains("qn-scale") || lowerName.contains("renpho-scale") || lowerName.contains("seb-scale")
    }

    func makeSession() -> any ScaleSession {
        QNScaleSession()
    }
}

final class QNScaleSession: ScaleSession {
    let driverID = "qn-scale"
    private(set) var macAddress: String?

    private static let qnEpochOffset = 946_702_800
    private let now: @Sendable () -> Date
    private var configWriteUUID: String?
    private var timeWriteUUID: String?
    private var protocolVersion: UInt8 = 0x15
    private var scaleDivisor: Double = 100.0
    private var handshakeSent = false
    private var timeSyncSent = false

    init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    func onCharacteristicDiscovered(
        serviceUUID: String,
        characteristicUUID: String,
        supportsNotify: Bool,
        supportsIndicate: Bool
    ) -> Bool {
        let su = serviceUUID.uppercased()
        let cu = characteristicUUID.uppercased()

        if su == QNScaleDriver.serviceT1 {
            if cu == QNScaleDriver.charT1WriteConfig { configWriteUUID = cu }
            if cu == QNScaleDriver.charT1WriteTime { timeWriteUUID = cu }
            return (cu == QNScaleDriver.charT1Notify && supportsNotify)
                || (cu == QNScaleDriver.charT1Indicate && supportsIndicate)
        }
        if su == QNScaleDriver.serviceT2 {
            if cu == QNScaleDriver.charT2WriteShared {
                configWriteUUID = cu
                timeWriteUUID = cu
            }
            return cu == QNScaleDriver.charT2Notify && supportsNotify
        }
        return false
    }

    func onNotification(characteristicUUID: String, data: Data) -> ScaleSessionOutput {
        let bytes = [UInt8](data)
        guard let opcode = bytes.first else { return ScaleSessionOutput() }
        var out = ScaleSessionOutput()

        switch opcode {
        case 0x12:
            if bytes.count >= 11 {
                protocolVersion = bytes[2]
                macAddress = bytes[3...8].reversed().map { String(format: "%02X", $0) }.joined(separator: ":")
                scaleDivisor = (bytes[10] == 0x01) ? 100.0 : 10.0
                out.macAddress = macAddress
            }
            if !handshakeSent, let cfgUUID = configWriteUUID {
                handshakeSent = true
                out.writes.append(ScaleWriteCommand(
                    characteristicUUID: cfgUUID,
                    data: Self.makeUnitsKgFrame(version: protocolVersion),
                    preferResponse: true
                ))
                out.writes.append(ScaleWriteCommand(
                    characteristicUUID: timeWriteUUID ?? cfgUUID,
                    data: Self.makeTimeFrame(date: now()),
                    preferResponse: true
                ))
            }

        case 0x14:
            if !timeSyncSent, let cfgUUID = configWriteUUID {
                timeSyncSent = true
                out.writes.append(ScaleWriteCommand(
                    characteristicUUID: cfgUUID,
                    data: Self.makeTimeSyncFrame(version: protocolVersion, date: now()),
                    preferResponse: true
                ))
            }

        case 0x10:
            guard bytes.count >= 10 else { break }
            let rawW = (UInt16(bytes[3]) << 8) | UInt16(bytes[4])
            let weightKg = Double(rawW) / scaleDivisor
            let stable = bytes[5] == 0x01
            let imp1 = Int((UInt16(bytes[6]) << 8) | UInt16(bytes[7]))
            out.sample = ScaleSample(
                weightKg: weightKg,
                isStable: stable,
                impedanceOhm: imp1 > 0 ? imp1 : nil
            )

        default:
            break
        }

        return out
    }

    // MARK: - Frame Builders

    static func checksum(_ bytes: [UInt8]) -> UInt8 {
        var sum: UInt32 = 0
        for b in bytes { sum &+= UInt32(b) }
        return UInt8(sum & 0xFF)
    }

    static func epoch2000LE(_ date: Date = Date()) -> [UInt8] {
        let secs = UInt32(max(0, Int(date.timeIntervalSince1970) - qnEpochOffset))
        return [
            UInt8(secs & 0xFF),
            UInt8((secs >> 8) & 0xFF),
            UInt8((secs >> 16) & 0xFF),
            UInt8((secs >> 24) & 0xFF)
        ]
    }

    static func makeUnitsKgFrame(version: UInt8) -> Data {
        var frame: [UInt8] = [0x13, 0x09, version, 0x01, 0x10, 0x00, 0x00, 0x00]
        frame.append(checksum(frame))
        return Data(frame)
    }

    static func makeTimeFrame(date: Date = Date()) -> Data {
        let t = epoch2000LE(date)
        return Data([0x02, t[0], t[1], t[2], t[3]])
    }

    static func makeTimeSyncFrame(version: UInt8, date: Date = Date()) -> Data {
        let t = epoch2000LE(date)
        var frame: [UInt8] = [0x20, 0x08, version, t[0], t[1], t[2], t[3]]
        frame.append(checksum(frame))
        return Data(frame)
    }
}

// MARK: - Domain Profile & BIA Math (Yolanda/Feelfit Default + Athlete Mode + Jebb 2000)

enum BiologicalSexChoice: String, Codable, CaseIterable, Sendable {
    case male
    case female
}

enum BodyFatFormula: String, Codable, CaseIterable, Identifiable, Sendable {
    case learned
    case yolanda
    case jebb

    var id: String { rawValue }
    var label: String {
        switch self {
        case .learned: return "Matched to History"
        case .yolanda: return "Standard BIA"
        case .jebb: return "Jebb (2000)"
        }
    }
}

/// On-device OLS regression learned from multi-year Apple Health history (e.g. Feelfit / Renpho).
/// Locked-screen safe once cached in UserProfile; still requires real barefoot impedance (>= 200 Ohm) to fire.
struct LearnedBaseline: Codable, Equatable, Sendable {
    let sourceName: String
    let bmiSlope: Double
    let intercept: Double
    let sampleCount: Int
    let rSquared: Double
    let maePercent: Double
}

struct UserProfile: Codable, Equatable, Sendable {
    var heightCm: Double
    var ageYears: Int
    var sex: BiologicalSexChoice
    var isAthlete: Bool
    var formula: BodyFatFormula
    /// Percentage-point calibration offset to preserve longitudinal continuity (e.g. Feelfit / DXA).
    var bodyFatOffsetPercent: Double
    /// Prevents auto-calibration from overwriting a user's locked baseline more than once.
    var hasCalibratedBaseline: Bool
    /// Optional high-R² personal curve fitted on-device from prior Apple Health records.
    var learnedBaseline: LearnedBaseline?
    /// Opt-in Smart Body Fat mode: anchors daily scale BIA consistency to periodic anthropometric tape measurements.
    var smartBodyFatEnabled: Bool
    /// Optional local calibration neck circumference (cm) for U.S. Navy body fat anchor (Apple Health has no neck type).
    var calibrationNeckCm: Double?
    /// Optional local calibration hip circumference (cm) for female U.S. Navy body fat anchor (Apple Health has no hip type).
    var calibrationHipCm: Double?
    /// Most recent tape anchor applied to scale BIA calibration.
    var lastTapeAnchor: TapeFatAnchor?

    static let `default` = UserProfile(
        heightCm: 175,
        ageYears: 32,
        sex: .male,
        isAthlete: false,
        formula: .yolanda,
        bodyFatOffsetPercent: 0,
        hasCalibratedBaseline: false,
        learnedBaseline: nil,
        smartBodyFatEnabled: false,
        calibrationNeckCm: nil,
        calibrationHipCm: nil,
        lastTapeAnchor: nil
    )

    init(
        heightCm: Double,
        ageYears: Int,
        sex: BiologicalSexChoice,
        isAthlete: Bool = false,
        formula: BodyFatFormula = .yolanda,
        bodyFatOffsetPercent: Double = 0,
        hasCalibratedBaseline: Bool = false,
        learnedBaseline: LearnedBaseline? = nil,
        smartBodyFatEnabled: Bool = false,
        calibrationNeckCm: Double? = nil,
        calibrationHipCm: Double? = nil,
        lastTapeAnchor: TapeFatAnchor? = nil
    ) {
        self.heightCm = heightCm
        self.ageYears = ageYears
        self.sex = sex
        self.isAthlete = isAthlete
        self.formula = formula
        self.bodyFatOffsetPercent = bodyFatOffsetPercent
        self.hasCalibratedBaseline = hasCalibratedBaseline
        self.learnedBaseline = learnedBaseline
        self.smartBodyFatEnabled = smartBodyFatEnabled
        self.calibrationNeckCm = calibrationNeckCm
        self.calibrationHipCm = calibrationHipCm
        self.lastTapeAnchor = lastTapeAnchor
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = UserProfile.default
        heightCm = try c.decodeIfPresent(Double.self, forKey: .heightCm) ?? d.heightCm
        ageYears = try c.decodeIfPresent(Int.self, forKey: .ageYears) ?? d.ageYears
        sex = try c.decodeIfPresent(BiologicalSexChoice.self, forKey: .sex) ?? d.sex
        isAthlete = try c.decodeIfPresent(Bool.self, forKey: .isAthlete) ?? d.isAthlete
        formula = try c.decodeIfPresent(BodyFatFormula.self, forKey: .formula) ?? d.formula
        bodyFatOffsetPercent = try c.decodeIfPresent(Double.self, forKey: .bodyFatOffsetPercent) ?? d.bodyFatOffsetPercent
        hasCalibratedBaseline = try c.decodeIfPresent(Bool.self, forKey: .hasCalibratedBaseline) ?? d.hasCalibratedBaseline
        learnedBaseline = try c.decodeIfPresent(LearnedBaseline.self, forKey: .learnedBaseline)
        smartBodyFatEnabled = try c.decodeIfPresent(Bool.self, forKey: .smartBodyFatEnabled) ?? false
        calibrationNeckCm = try c.decodeIfPresent(Double.self, forKey: .calibrationNeckCm)
        calibrationHipCm = try c.decodeIfPresent(Double.self, forKey: .calibrationHipCm)
        lastTapeAnchor = try c.decodeIfPresent(TapeFatAnchor.self, forKey: .lastTapeAnchor)
    }
}

struct BodyMetrics: Equatable, Sendable {
    let bmi: Double?
    let bodyFatPercent: Double?
    let leanBodyMassKg: Double?
}

enum BodyComposition {
    /// Raw uncalibrated body fat % before applying user's manual offset.
    /// - `.learned`: Personal OLS curve fitted on-device from the user's multi-year Apple Health history (R² >= 0.85).
    /// - `.yolanda`: Qingniu/Yolanda regression (standard `1.524*BMI + 0.103*age - 21.992 - 500/Z`;
    ///   empirically verified male athlete curve `0.757*BMI + 0.032*age - 6.350`, R²=0.9988 over n=759).
    /// - `.jebb`: Jebb et al. (Br J Nutr 2000;83:115-122) 4-compartment foot-to-foot equation.
    static func rawFatPercent(weightKg: Double, impedanceOhm: Int, profile: UserProfile) -> Double? {
        guard weightKg > 15, profile.heightCm >= 100, profile.heightCm <= 240,
              impedanceOhm >= 200, impedanceOhm <= 1200 else {
            return nil
        }
        let hMeters = profile.heightCm / 100.0
        let bmi = weightKg / (hMeters * hMeters)

        switch profile.formula {
        case .learned:
            if let learned = profile.learnedBaseline {
                return learned.bmiSlope * bmi + learned.intercept
            }
            // Fallback to Yolanda if no learned curve exists yet.
            return yolandaFat(bmi: bmi, impedanceOhm: impedanceOhm, profile: profile)

        case .yolanda:
            return yolandaFat(bmi: bmi, impedanceOhm: impedanceOhm, profile: profile)

        case .jebb:
            let base = -156.1
                - 89.1 * log(hMeters)
                + 45.6 * log(weightKg)
                + 0.120 * Double(profile.ageYears)
                + 0.0494 * Double(impedanceOhm)
                + (profile.sex == .male ? 0.0 : 19.6 * log(hMeters))
            return profile.isAthlete ? base * 0.85 : base
        }
    }

    private static func yolandaFat(bmi: Double, impedanceOhm: Int, profile: UserProfile) -> Double {
        if profile.sex == .male {
            if profile.isAthlete {
                // Empirically verified Qingniu/Feelfit male athlete regression (R²=0.9988, MAE=0.02%, n=759).
                return 0.757 * bmi + 0.032 * Double(profile.ageYears) - 6.350
            }
            return 1.524 * bmi + 0.103 * Double(profile.ageYears) - 21.992 - 500.0 / Double(impedanceOhm)
        } else {
            let std = 1.545 * bmi + 0.097 * Double(profile.ageYears) - 12.689 - 500.0 / Double(impedanceOhm)
            return profile.isAthlete ? std * 0.78 : std
        }
    }

    /// Fits a simple 2-parameter OLS line `fat% = slope * BMI + intercept` on historical external samples.
    /// Returns nil unless the history has >= 15 points, >= 2 kg span, and R² >= 0.85.
    static func fitLearnedBaseline(
        sourceName: String,
        samples: [(weightKg: Double, fatPercent: Double)],
        heightCm: Double
    ) -> LearnedBaseline? {
        guard samples.count >= 15, heightCm >= 100, heightCm <= 240 else { return nil }
        let weights = samples.map(\.weightKg)
        guard let minW = weights.min(), let maxW = weights.max(), (maxW - minW) >= 2.0 else { return nil }

        let h2 = (heightCm / 100.0) * (heightCm / 100.0)
        let xs = samples.map { $0.weightKg / h2 }
        let ys = samples.map(\.fatPercent)
        let n = Double(samples.count)
        let meanX = xs.reduce(0, +) / n
        let meanY = ys.reduce(0, +) / n

        var sxx = 0.0
        var sxy = 0.0
        var syy = 0.0
        for i in 0..<samples.count {
            let dx = xs[i] - meanX
            let dy = ys[i] - meanY
            sxx += dx * dx
            sxy += dx * dy
            syy += dy * dy
        }
        guard sxx > 1e-6, syy > 1e-6 else { return nil }

        let slope = sxy / sxx
        let intercept = meanY - slope * meanX

        var ssRes = 0.0
        var absErr = 0.0
        for i in 0..<samples.count {
            let pred = slope * xs[i] + intercept
            let err = ys[i] - pred
            ssRes += err * err
            absErr += abs(err)
        }
        let r2 = 1.0 - ssRes / syy
        guard r2 >= 0.85, slope > 0.2, slope < 3.0 else { return nil }

        return LearnedBaseline(
            sourceName: sourceName,
            bmiSlope: slope,
            intercept: intercept,
            sampleCount: samples.count,
            rSquared: r2,
            maePercent: absErr / n
        )
    }

    static func compute(weightKg: Double, impedanceOhm: Int?, profile: UserProfile) -> BodyMetrics {
        guard weightKg > 15, profile.heightCm >= 100, profile.heightCm <= 240 else {
            return BodyMetrics(bmi: nil, bodyFatPercent: nil, leanBodyMassKg: nil)
        }
        let hMeters = profile.heightCm / 100.0
        let bmi = weightKg / (hMeters * hMeters)

        guard let z = impedanceOhm, let rawFat = rawFatPercent(weightKg: weightKg, impedanceOhm: z, profile: profile) else {
            return BodyMetrics(bmi: bmi, bodyFatPercent: nil, leanBodyMassKg: nil)
        }
        let fatPct = min(max(rawFat + profile.bodyFatOffsetPercent, 3.0), 60.0)
        let leanKg = weightKg * (1.0 - fatPct / 100.0)
        return BodyMetrics(bmi: bmi, bodyFatPercent: fatPct, leanBodyMassKg: leanKg)
    }

    /// Computes exact percentage-point offset so Ballast matches an external baseline (e.g. prior Poise / Feelfit history).
    static func calibrationOffset(
        targetFatPercent: Double,
        weightKg: Double,
        impedanceOhm: Int,
        profile: UserProfile
    ) -> Double? {
        guard let raw = rawFatPercent(weightKg: weightKg, impedanceOhm: impedanceOhm, profile: profile) else {
            return nil
        }
        let delta = ((targetFatPercent - raw) * 10.0).rounded() / 10.0
        return min(max(delta, -15.0), 15.0)
    }
}
