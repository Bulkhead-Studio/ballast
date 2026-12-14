// BulkheadHealth — Shared Codable schema for Apple Health deltas, WorkoutKit plans, and MCP I/O.
// INVARIANT: Pure Sendable value types; Apple Health remains SoT for native metrics, linked via externalUUID.
// WHY: Single wire contract shared by Tare, Ballast, Gram, and Mac ballast-mcp with zero schema drift.

import Foundation
import BulkheadCore
#if canImport(HealthKit)
import HealthKit
#endif

// MARK: - Canonical JSON Codec

public enum BulkheadHealthCodec: Sendable {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func dayString(from date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }

    public static func date(fromDayString day: String, timeZone: TimeZone = .current) -> Date? {
        let parts = day.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let dayNum = Int(parts[2]) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(year: year, month: month, day: dayNum))
    }

    public static func parseISO8601(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: trimmed) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: trimmed)
    }

    public static func iso8601String(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

// MARK: - Workout Delta Records

public struct WorkoutEventRecord: Codable, Equatable, Sendable {
    public let kind: String
    public let start: Date
    public let end: Date
    public let metadataSummary: String?

    public init(kind: String, start: Date, end: Date, metadataSummary: String? = nil) {
        self.kind = kind
        self.start = start
        self.end = end
        self.metadataSummary = metadataSummary
    }
}

public struct WorkoutSegmentRecord: Codable, Equatable, Sendable {
    public let activityType: String
    public let start: Date
    public let end: Date
    public let durationSeconds: Double
    public let distanceMeters: Double?
    public let activeEnergyKcal: Double?
    public let averageHeartRateBPM: Double?
    public let runningSpeedMetersPerSecond: Double?
    public let runningPowerWatts: Double?

    public init(
        activityType: String,
        start: Date,
        end: Date,
        durationSeconds: Double,
        distanceMeters: Double? = nil,
        activeEnergyKcal: Double? = nil,
        averageHeartRateBPM: Double? = nil,
        runningSpeedMetersPerSecond: Double? = nil,
        runningPowerWatts: Double? = nil
    ) {
        self.activityType = activityType
        self.start = start
        self.end = end
        self.durationSeconds = durationSeconds
        self.distanceMeters = distanceMeters
        self.activeEnergyKcal = activeEnergyKcal
        self.averageHeartRateBPM = averageHeartRateBPM
        self.runningSpeedMetersPerSecond = runningSpeedMetersPerSecond
        self.runningPowerWatts = runningPowerWatts
    }

    public var paceSecondsPerKilometer: Double? {
        guard let distanceMeters, distanceMeters > 0, durationSeconds > 0 else { return nil }
        return durationSeconds / (distanceMeters / 1000.0)
    }
}

public struct WorkoutHeartRateZoneDuration: Codable, Equatable, Sendable {
    public let zoneIndex: Int
    public let lowerBoundBPM: Double?
    public let upperBoundBPM: Double?
    public let durationSeconds: Double

    public init(
        zoneIndex: Int,
        lowerBoundBPM: Double? = nil,
        upperBoundBPM: Double? = nil,
        durationSeconds: Double
    ) {
        self.zoneIndex = zoneIndex
        self.lowerBoundBPM = lowerBoundBPM
        self.upperBoundBPM = upperBoundBPM
        self.durationSeconds = durationSeconds
    }
}

public struct WorkoutDeltaRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID { externalUUID }

    public let schemaVersion: Int
    public let externalUUID: UUID
    /// Original HealthKit sample UUID when distinct from `HKMetadataKeyExternalUUID`.
    public let healthKitUUID: UUID?
    public let activityType: String
    public let brandName: String?
    public let isIndoor: Bool?
    public let isCoached: Bool?
    public let syncIdentifier: String?
    public let syncVersion: Int?
    public let start: Date
    public let end: Date
    public let durationSeconds: Double
    public let distanceMeters: Double?
    public let activeEnergyKcal: Double?
    public let averageHeartRateBPM: Double?
    public let effortScore: Double?
    public let effortSource: String?
    public let heartRateZones: [WorkoutHeartRateZoneDuration]
    public let runningPowerAvgWatts: Double?
    public let runningSpeedAvgMetersPerSecond: Double?
    public let runningStrideLengthMeters: Double?
    public let runningGroundContactTimeMs: Double?
    public let runningVerticalOscillationCm: Double?
    public let cyclingPowerAvgWatts: Double?
    public let cyclingSpeedAvgMetersPerSecond: Double?
    public let cyclingCadenceRPM: Double?
    public let swimmingStrokeCount: Double?
    public let elevationAscendedMeters: Double?
    public let sourceName: String?
    public let segments: [WorkoutSegmentRecord]
    public let events: [WorkoutEventRecord]
    public let trainingPlanID: UUID?

    public init(
        schemaVersion: Int = BulkheadContainerLayout.schemaVersion,
        externalUUID: UUID,
        healthKitUUID: UUID? = nil,
        activityType: String,
        brandName: String? = nil,
        isIndoor: Bool? = nil,
        isCoached: Bool? = nil,
        syncIdentifier: String? = nil,
        syncVersion: Int? = nil,
        start: Date,
        end: Date,
        durationSeconds: Double,
        distanceMeters: Double? = nil,
        activeEnergyKcal: Double? = nil,
        averageHeartRateBPM: Double? = nil,
        effortScore: Double? = nil,
        effortSource: String? = nil,
        heartRateZones: [WorkoutHeartRateZoneDuration] = [],
        runningPowerAvgWatts: Double? = nil,
        runningSpeedAvgMetersPerSecond: Double? = nil,
        runningStrideLengthMeters: Double? = nil,
        runningGroundContactTimeMs: Double? = nil,
        runningVerticalOscillationCm: Double? = nil,
        cyclingPowerAvgWatts: Double? = nil,
        cyclingSpeedAvgMetersPerSecond: Double? = nil,
        cyclingCadenceRPM: Double? = nil,
        swimmingStrokeCount: Double? = nil,
        elevationAscendedMeters: Double? = nil,
        sourceName: String? = nil,
        segments: [WorkoutSegmentRecord] = [],
        events: [WorkoutEventRecord] = [],
        trainingPlanID: UUID? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.externalUUID = externalUUID
        self.healthKitUUID = healthKitUUID
        self.activityType = activityType
        self.brandName = brandName
        self.isIndoor = isIndoor
        self.isCoached = isCoached
        self.syncIdentifier = syncIdentifier
        self.syncVersion = syncVersion
        self.start = start
        self.end = end
        self.durationSeconds = durationSeconds
        self.distanceMeters = distanceMeters
        self.activeEnergyKcal = activeEnergyKcal
        self.averageHeartRateBPM = averageHeartRateBPM
        self.effortScore = effortScore
        self.effortSource = effortSource
        self.heartRateZones = heartRateZones
        self.runningPowerAvgWatts = runningPowerAvgWatts
        self.runningSpeedAvgMetersPerSecond = runningSpeedAvgMetersPerSecond
        self.runningStrideLengthMeters = runningStrideLengthMeters
        self.runningGroundContactTimeMs = runningGroundContactTimeMs
        self.runningVerticalOscillationCm = runningVerticalOscillationCm
        self.cyclingPowerAvgWatts = cyclingPowerAvgWatts
        self.cyclingSpeedAvgMetersPerSecond = cyclingSpeedAvgMetersPerSecond
        self.cyclingCadenceRPM = cyclingCadenceRPM
        self.swimmingStrokeCount = swimmingStrokeCount
        self.elevationAscendedMeters = elevationAscendedMeters
        self.sourceName = sourceName
        self.segments = segments
        self.events = events
        self.trainingPlanID = trainingPlanID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? BulkheadContainerLayout.schemaVersion
        externalUUID = try c.decode(UUID.self, forKey: .externalUUID)
        healthKitUUID = try c.decodeIfPresent(UUID.self, forKey: .healthKitUUID)
        activityType = try c.decode(String.self, forKey: .activityType)
        brandName = try c.decodeIfPresent(String.self, forKey: .brandName)
        isIndoor = try c.decodeIfPresent(Bool.self, forKey: .isIndoor)
        isCoached = try c.decodeIfPresent(Bool.self, forKey: .isCoached)
        syncIdentifier = try c.decodeIfPresent(String.self, forKey: .syncIdentifier)
        syncVersion = try c.decodeIfPresent(Int.self, forKey: .syncVersion)
        start = try c.decode(Date.self, forKey: .start)
        end = try c.decode(Date.self, forKey: .end)
        durationSeconds = try c.decode(Double.self, forKey: .durationSeconds)
        distanceMeters = try c.decodeIfPresent(Double.self, forKey: .distanceMeters)
        activeEnergyKcal = try c.decodeIfPresent(Double.self, forKey: .activeEnergyKcal)
        averageHeartRateBPM = try c.decodeIfPresent(Double.self, forKey: .averageHeartRateBPM)
        effortScore = try c.decodeIfPresent(Double.self, forKey: .effortScore)
        effortSource = try c.decodeIfPresent(String.self, forKey: .effortSource)
        heartRateZones = try c.decodeIfPresent([WorkoutHeartRateZoneDuration].self, forKey: .heartRateZones) ?? []
        runningPowerAvgWatts = try c.decodeIfPresent(Double.self, forKey: .runningPowerAvgWatts)
        runningSpeedAvgMetersPerSecond = try c.decodeIfPresent(Double.self, forKey: .runningSpeedAvgMetersPerSecond)
        runningStrideLengthMeters = try c.decodeIfPresent(Double.self, forKey: .runningStrideLengthMeters)
        runningGroundContactTimeMs = try c.decodeIfPresent(Double.self, forKey: .runningGroundContactTimeMs)
        runningVerticalOscillationCm = try c.decodeIfPresent(Double.self, forKey: .runningVerticalOscillationCm)
        cyclingPowerAvgWatts = try c.decodeIfPresent(Double.self, forKey: .cyclingPowerAvgWatts)
        cyclingSpeedAvgMetersPerSecond = try c.decodeIfPresent(Double.self, forKey: .cyclingSpeedAvgMetersPerSecond)
        cyclingCadenceRPM = try c.decodeIfPresent(Double.self, forKey: .cyclingCadenceRPM)
        swimmingStrokeCount = try c.decodeIfPresent(Double.self, forKey: .swimmingStrokeCount)
        elevationAscendedMeters = try c.decodeIfPresent(Double.self, forKey: .elevationAscendedMeters)
        sourceName = try c.decodeIfPresent(String.self, forKey: .sourceName)
        segments = try c.decodeIfPresent([WorkoutSegmentRecord].self, forKey: .segments) ?? []
        events = try c.decodeIfPresent([WorkoutEventRecord].self, forKey: .events) ?? []
        trainingPlanID = try c.decodeIfPresent(UUID.self, forKey: .trainingPlanID)
    }

    public var paceSecondsPerKilometer: Double? {
        guard let distanceMeters, distanceMeters > 0, durationSeconds > 0 else { return nil }
        return durationSeconds / (distanceMeters / 1000.0)
    }

    public func matchesDeletionIDs(_ ids: Set<UUID>) -> Bool {
        ids.contains(externalUUID) || (healthKitUUID.map { ids.contains($0) } ?? false)
    }
}

// MARK: - Daily Health Rollups (Recovery, Activity, Tare Body Comp, Gram Nutrition)

public struct SleepEpochInterval: Codable, Equatable, Sendable {
    public let start: Date
    public let end: Date

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }
}

public struct SleepSummary: Codable, Equatable, Sendable {
    public let totalHours: Double
    public let deepHours: Double
    public let remHours: Double
    public let coreHours: Double
    public let awakeHours: Double
    public let inBedHours: Double
    public let bedtime: Date?
    public let wakeTime: Date?
    public let efficiencyPercent: Double?
    public let sourceCount: Int?
    public let napHours: Double?
    public let napCount: Int?
    public let asleepEpochIntervals: [SleepEpochInterval]?
    public let breathingDisturbancesValue: Double?
    public let breathingDisturbancesElevated: Bool?

    public init(
        totalHours: Double,
        deepHours: Double = 0,
        remHours: Double = 0,
        coreHours: Double = 0,
        awakeHours: Double = 0,
        inBedHours: Double = 0,
        bedtime: Date? = nil,
        wakeTime: Date? = nil,
        efficiencyPercent: Double? = nil,
        sourceCount: Int? = nil,
        napHours: Double? = nil,
        napCount: Int? = nil,
        asleepEpochIntervals: [SleepEpochInterval]? = nil,
        breathingDisturbancesValue: Double? = nil,
        breathingDisturbancesElevated: Bool? = nil
    ) {
        self.totalHours = totalHours
        self.deepHours = deepHours
        self.remHours = remHours
        self.coreHours = coreHours
        self.awakeHours = awakeHours
        self.inBedHours = inBedHours
        self.bedtime = bedtime
        self.wakeTime = wakeTime
        self.efficiencyPercent = efficiencyPercent
        self.sourceCount = sourceCount
        self.napHours = napHours
        self.napCount = napCount
        self.asleepEpochIntervals = asleepEpochIntervals
        self.breathingDisturbancesValue = breathingDisturbancesValue
        self.breathingDisturbancesElevated = breathingDisturbancesElevated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        totalHours = try c.decode(Double.self, forKey: .totalHours)
        deepHours = try c.decodeIfPresent(Double.self, forKey: .deepHours) ?? 0
        remHours = try c.decodeIfPresent(Double.self, forKey: .remHours) ?? 0
        coreHours = try c.decodeIfPresent(Double.self, forKey: .coreHours) ?? 0
        awakeHours = try c.decodeIfPresent(Double.self, forKey: .awakeHours) ?? 0
        inBedHours = try c.decodeIfPresent(Double.self, forKey: .inBedHours) ?? 0
        bedtime = try c.decodeIfPresent(Date.self, forKey: .bedtime)
        wakeTime = try c.decodeIfPresent(Date.self, forKey: .wakeTime)
        efficiencyPercent = try c.decodeIfPresent(Double.self, forKey: .efficiencyPercent)
        sourceCount = try c.decodeIfPresent(Int.self, forKey: .sourceCount)
        napHours = try c.decodeIfPresent(Double.self, forKey: .napHours)
        napCount = try c.decodeIfPresent(Int.self, forKey: .napCount)
        asleepEpochIntervals = try c.decodeIfPresent([SleepEpochInterval].self, forKey: .asleepEpochIntervals)
        breathingDisturbancesValue = try c.decodeIfPresent(Double.self, forKey: .breathingDisturbancesValue)
        breathingDisturbancesElevated = try c.decodeIfPresent(Bool.self, forKey: .breathingDisturbancesElevated)
    }

    public func withBreathingDisturbances(value: Double?, elevated: Bool?) -> SleepSummary {
        SleepSummary(
            totalHours: totalHours,
            deepHours: deepHours,
            remHours: remHours,
            coreHours: coreHours,
            awakeHours: awakeHours,
            inBedHours: inBedHours,
            bedtime: bedtime,
            wakeTime: wakeTime,
            efficiencyPercent: efficiencyPercent,
            sourceCount: sourceCount,
            napHours: napHours,
            napCount: napCount,
            asleepEpochIntervals: asleepEpochIntervals,
            breathingDisturbancesValue: value,
            breathingDisturbancesElevated: elevated
        )
    }

    public var restorativeHours: Double {
        deepHours + remHours
    }

    public var restorativePercent: Double? {
        guard totalHours > 0 else { return nil }
        return ((restorativeHours / totalHours) * 1000.0).rounded() / 10.0
    }
}

public struct RecoverySummary: Codable, Equatable, Sendable {
    public let hrvSDNNMs: Double?
    public let hrvRMSSDMs: Double?
    public let hrvSampleContext: String?
    public let restingHeartRateBPM: Double?
    public let vo2Max: Double?
    public let respiratoryRateBPM: Double?
    public let oxygenSaturationPercent: Double?
    public let wristTemperatureCelsius: Double?
    public let daytimeAverageHeartRateBPM: Double?
    public let daytimeMinHRVMs: Double?
    public let cyclePhaseHint: String?
    public let hypertensionEventDetected: Bool?

    public init(
        hrvSDNNMs: Double? = nil,
        hrvRMSSDMs: Double? = nil,
        hrvSampleContext: String? = nil,
        restingHeartRateBPM: Double? = nil,
        vo2Max: Double? = nil,
        respiratoryRateBPM: Double? = nil,
        oxygenSaturationPercent: Double? = nil,
        wristTemperatureCelsius: Double? = nil,
        daytimeAverageHeartRateBPM: Double? = nil,
        daytimeMinHRVMs: Double? = nil,
        cyclePhaseHint: String? = nil,
        hypertensionEventDetected: Bool? = nil
    ) {
        self.hrvSDNNMs = hrvSDNNMs
        self.hrvRMSSDMs = hrvRMSSDMs
        self.hrvSampleContext = hrvSampleContext
        self.restingHeartRateBPM = restingHeartRateBPM
        self.vo2Max = vo2Max
        self.respiratoryRateBPM = respiratoryRateBPM
        self.oxygenSaturationPercent = oxygenSaturationPercent
        self.wristTemperatureCelsius = wristTemperatureCelsius
        self.daytimeAverageHeartRateBPM = daytimeAverageHeartRateBPM
        self.daytimeMinHRVMs = daytimeMinHRVMs
        self.cyclePhaseHint = cyclePhaseHint
        self.hypertensionEventDetected = hypertensionEventDetected
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hrvSDNNMs = try c.decodeIfPresent(Double.self, forKey: .hrvSDNNMs)
        hrvRMSSDMs = try c.decodeIfPresent(Double.self, forKey: .hrvRMSSDMs)
        hrvSampleContext = try c.decodeIfPresent(String.self, forKey: .hrvSampleContext)
        restingHeartRateBPM = try c.decodeIfPresent(Double.self, forKey: .restingHeartRateBPM)
        vo2Max = try c.decodeIfPresent(Double.self, forKey: .vo2Max)
        respiratoryRateBPM = try c.decodeIfPresent(Double.self, forKey: .respiratoryRateBPM)
        oxygenSaturationPercent = try c.decodeIfPresent(Double.self, forKey: .oxygenSaturationPercent)
        wristTemperatureCelsius = try c.decodeIfPresent(Double.self, forKey: .wristTemperatureCelsius)
        daytimeAverageHeartRateBPM = try c.decodeIfPresent(Double.self, forKey: .daytimeAverageHeartRateBPM)
        daytimeMinHRVMs = try c.decodeIfPresent(Double.self, forKey: .daytimeMinHRVMs)
        cyclePhaseHint = try c.decodeIfPresent(String.self, forKey: .cyclePhaseHint)
        hypertensionEventDetected = try c.decodeIfPresent(Bool.self, forKey: .hypertensionEventDetected)
    }

    public var isEmpty: Bool {
        hrvSDNNMs == nil &&
            hrvRMSSDMs == nil &&
            restingHeartRateBPM == nil &&
            vo2Max == nil &&
            respiratoryRateBPM == nil &&
            oxygenSaturationPercent == nil &&
            wristTemperatureCelsius == nil &&
            daytimeAverageHeartRateBPM == nil &&
            hypertensionEventDetected != true
    }
}

public struct DailyActivitySummary: Codable, Equatable, Sendable {
    public let steps: Double?
    public let activeEnergyKcal: Double?
    public let basalEnergyKcal: Double?
    public let exerciseMinutes: Double?
    public let distanceMeters: Double?
    public let standHours: Double?

    public init(
        steps: Double? = nil,
        activeEnergyKcal: Double? = nil,
        basalEnergyKcal: Double? = nil,
        exerciseMinutes: Double? = nil,
        distanceMeters: Double? = nil,
        standHours: Double? = nil
    ) {
        self.steps = steps
        self.activeEnergyKcal = activeEnergyKcal
        self.basalEnergyKcal = basalEnergyKcal
        self.exerciseMinutes = exerciseMinutes
        self.distanceMeters = distanceMeters
        self.standHours = standHours
    }

    public var isEmpty: Bool {
        steps == nil &&
            activeEnergyKcal == nil &&
            basalEnergyKcal == nil &&
            exerciseMinutes == nil &&
            distanceMeters == nil &&
            standHours == nil
    }
}

public struct BodyCompositionSummary: Codable, Equatable, Sendable {
    public let weightKg: Double?
    public let bodyFatPercent: Double?
    public let bmi: Double?
    public let leanBodyMassKg: Double?
    public let waistCircumferenceCm: Double?
    public let measuredAt: Date?
    public let sourceName: String?

    public init(
        weightKg: Double? = nil,
        bodyFatPercent: Double? = nil,
        bmi: Double? = nil,
        leanBodyMassKg: Double? = nil,
        waistCircumferenceCm: Double? = nil,
        measuredAt: Date? = nil,
        sourceName: String? = nil
    ) {
        self.weightKg = weightKg
        self.bodyFatPercent = bodyFatPercent
        self.bmi = bmi
        self.leanBodyMassKg = leanBodyMassKg
        self.waistCircumferenceCm = waistCircumferenceCm
        self.measuredAt = measuredAt
        self.sourceName = sourceName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        weightKg = try c.decodeIfPresent(Double.self, forKey: .weightKg)
        bodyFatPercent = try c.decodeIfPresent(Double.self, forKey: .bodyFatPercent)
        bmi = try c.decodeIfPresent(Double.self, forKey: .bmi)
        leanBodyMassKg = try c.decodeIfPresent(Double.self, forKey: .leanBodyMassKg)
        waistCircumferenceCm = try c.decodeIfPresent(Double.self, forKey: .waistCircumferenceCm)
        measuredAt = try c.decodeIfPresent(Date.self, forKey: .measuredAt)
        sourceName = try c.decodeIfPresent(String.self, forKey: .sourceName)
    }

    public var isEmpty: Bool {
        weightKg == nil &&
            bodyFatPercent == nil &&
            bmi == nil &&
            leanBodyMassKg == nil &&
            waistCircumferenceCm == nil
    }
}

public struct NutritionSummary: Codable, Equatable, Sendable {
    public let energyKcal: Double?
    public let proteinGrams: Double?
    public let carbohydratesGrams: Double?
    public let fatGrams: Double?
    public let fiberGrams: Double?
    public let waterMilliliters: Double?

    public init(
        energyKcal: Double? = nil,
        proteinGrams: Double? = nil,
        carbohydratesGrams: Double? = nil,
        fatGrams: Double? = nil,
        fiberGrams: Double? = nil,
        waterMilliliters: Double? = nil
    ) {
        self.energyKcal = energyKcal
        self.proteinGrams = proteinGrams
        self.carbohydratesGrams = carbohydratesGrams
        self.fatGrams = fatGrams
        self.fiberGrams = fiberGrams
        self.waterMilliliters = waterMilliliters
    }

    public var isEmpty: Bool {
        energyKcal == nil &&
            proteinGrams == nil &&
            carbohydratesGrams == nil &&
            fatGrams == nil &&
            fiberGrams == nil &&
            waterMilliliters == nil
    }
}

public struct DailyHealthSummary: Codable, Equatable, Identifiable, Sendable {
    public var id: String { day }

    public let schemaVersion: Int
    public let day: String
    public let updatedAt: Date
    public let sleep: SleepSummary?
    public let recovery: RecoverySummary?
    public let activity: DailyActivitySummary?
    public let bodyComposition: BodyCompositionSummary?
    public let nutrition: NutritionSummary?

    public init(
        schemaVersion: Int = BulkheadContainerLayout.schemaVersion,
        day: String,
        updatedAt: Date = Date(),
        sleep: SleepSummary? = nil,
        recovery: RecoverySummary? = nil,
        activity: DailyActivitySummary? = nil,
        bodyComposition: BodyCompositionSummary? = nil,
        nutrition: NutritionSummary? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.day = day
        self.updatedAt = updatedAt
        self.sleep = sleep
        self.recovery = recovery
        self.activity = activity
        self.bodyComposition = bodyComposition
        self.nutrition = nutrition
    }
}

// MARK: - Sync Status Telemetry

public struct SyncStatusRecord: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let lastSyncStartedAt: Date?
    public let lastSyncCompletedAt: Date?
    public let lastSuccessAt: Date?
    public let lastError: String?
    public let wasDatabaseInaccessible: Bool
    public let workoutsSyncedCount: Int
    public let dailyDaysSyncedCount: Int
    public let scheduledPlansCount: Int
    public let pendingInboxPlansCount: Int
    public let backgroundDeliveryEnabled: Bool
    public let cloudKitSubscriptionActive: Bool
    public let deviceName: String?
    public let earliestAuthorizedSampleDate: Date?
    public let limitedAccessTruncatedDays: Int?
    public let watchConfiguredMaxHeartRateBPM: Double?

    public init(
        schemaVersion: Int = BulkheadContainerLayout.schemaVersion,
        lastSyncStartedAt: Date? = nil,
        lastSyncCompletedAt: Date? = nil,
        lastSuccessAt: Date? = nil,
        lastError: String? = nil,
        wasDatabaseInaccessible: Bool = false,
        workoutsSyncedCount: Int = 0,
        dailyDaysSyncedCount: Int = 0,
        scheduledPlansCount: Int = 0,
        pendingInboxPlansCount: Int = 0,
        backgroundDeliveryEnabled: Bool = false,
        cloudKitSubscriptionActive: Bool = false,
        deviceName: String? = nil,
        earliestAuthorizedSampleDate: Date? = nil,
        limitedAccessTruncatedDays: Int? = nil,
        watchConfiguredMaxHeartRateBPM: Double? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.lastSyncStartedAt = lastSyncStartedAt
        self.lastSyncCompletedAt = lastSyncCompletedAt
        self.lastSuccessAt = lastSuccessAt
        self.lastError = lastError
        self.wasDatabaseInaccessible = wasDatabaseInaccessible
        self.workoutsSyncedCount = workoutsSyncedCount
        self.dailyDaysSyncedCount = dailyDaysSyncedCount
        self.scheduledPlansCount = scheduledPlansCount
        self.pendingInboxPlansCount = pendingInboxPlansCount
        self.backgroundDeliveryEnabled = backgroundDeliveryEnabled
        self.cloudKitSubscriptionActive = cloudKitSubscriptionActive
        self.deviceName = deviceName
        self.earliestAuthorizedSampleDate = earliestAuthorizedSampleDate
        self.limitedAccessTruncatedDays = limitedAccessTruncatedDays
        self.watchConfiguredMaxHeartRateBPM = watchConfiguredMaxHeartRateBPM
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? BulkheadContainerLayout.schemaVersion
        lastSyncStartedAt = try c.decodeIfPresent(Date.self, forKey: .lastSyncStartedAt)
        lastSyncCompletedAt = try c.decodeIfPresent(Date.self, forKey: .lastSyncCompletedAt)
        lastSuccessAt = try c.decodeIfPresent(Date.self, forKey: .lastSuccessAt)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        wasDatabaseInaccessible = try c.decodeIfPresent(Bool.self, forKey: .wasDatabaseInaccessible) ?? false
        workoutsSyncedCount = try c.decodeIfPresent(Int.self, forKey: .workoutsSyncedCount) ?? 0
        dailyDaysSyncedCount = try c.decodeIfPresent(Int.self, forKey: .dailyDaysSyncedCount) ?? 0
        scheduledPlansCount = try c.decodeIfPresent(Int.self, forKey: .scheduledPlansCount) ?? 0
        pendingInboxPlansCount = try c.decodeIfPresent(Int.self, forKey: .pendingInboxPlansCount) ?? 0
        backgroundDeliveryEnabled = try c.decodeIfPresent(Bool.self, forKey: .backgroundDeliveryEnabled) ?? false
        cloudKitSubscriptionActive = try c.decodeIfPresent(Bool.self, forKey: .cloudKitSubscriptionActive) ?? false
        deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName)
        earliestAuthorizedSampleDate = try c.decodeIfPresent(Date.self, forKey: .earliestAuthorizedSampleDate)
        limitedAccessTruncatedDays = try c.decodeIfPresent(Int.self, forKey: .limitedAccessTruncatedDays)
        watchConfiguredMaxHeartRateBPM = try c.decodeIfPresent(Double.self, forKey: .watchConfiguredMaxHeartRateBPM)
    }
}

// MARK: - Read-Only Medications & Dose Adherence (iOS 26+ Apple Health Context)

public struct MedicationRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String { displayName + "|" + (nickname ?? "") }
    public let displayName: String
    public let nickname: String?
    public let generalForm: String
    public let isArchived: Bool
    public let hasSchedule: Bool
    public let clinicalCodes: [String]

    public init(
        displayName: String,
        nickname: String? = nil,
        generalForm: String = "unknown",
        isArchived: Bool = false,
        hasSchedule: Bool = false,
        clinicalCodes: [String] = []
    ) {
        self.displayName = displayName
        self.nickname = nickname
        self.generalForm = generalForm
        self.isArchived = isArchived
        self.hasSchedule = hasSchedule
        self.clinicalCodes = clinicalCodes
    }
}

public struct MedicationDoseRecord: Codable, Equatable, Sendable {
    public let medicationName: String
    public let loggedAt: Date
    public let scheduledAt: Date?
    public let scheduleType: String
    public let status: String
    public let doseQuantity: Double?
    public let scheduledDoseQuantity: Double?
    public let unit: String

    public init(
        medicationName: String,
        loggedAt: Date,
        scheduledAt: Date? = nil,
        scheduleType: String,
        status: String,
        doseQuantity: Double? = nil,
        scheduledDoseQuantity: Double? = nil,
        unit: String
    ) {
        self.medicationName = medicationName
        self.loggedAt = loggedAt
        self.scheduledAt = scheduledAt
        self.scheduleType = scheduleType
        self.status = status
        self.doseQuantity = doseQuantity
        self.scheduledDoseQuantity = scheduledDoseQuantity
        self.unit = unit
    }
}

public struct MedicationsSnapshot: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let updatedAt: Date
    public let medications: [MedicationRecord]
    public let recentDoses: [MedicationDoseRecord]

    public init(
        schemaVersion: Int = BulkheadContainerLayout.schemaVersion,
        updatedAt: Date = Date(),
        medications: [MedicationRecord] = [],
        recentDoses: [MedicationDoseRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.medications = medications
        self.recentDoses = recentDoses
    }
}

// MARK: - Planned Watch Workouts (Agent -> iCloud Inbox -> Ballast -> WorkoutKit)

public struct PlannedWorkoutStep: Codable, Equatable, Sendable {
    public enum GoalKind: String, Codable, Sendable {
        case open
        case timeSeconds
        case distanceMeters
        case energyKcal
    }

    public enum AlertKind: String, Codable, Sendable {
        case heartRateZone
        case heartRateRange
        case paceRangeSecondsPerKm
        case powerRangeWatts
        case cadenceRange
    }

    public let displayName: String?
    public let goalKind: GoalKind
    public let goalValue: Double?
    public let alertKind: AlertKind?
    public let alertMin: Double?
    public let alertMax: Double?

    public init(
        displayName: String? = nil,
        goalKind: GoalKind = .open,
        goalValue: Double? = nil,
        alertKind: AlertKind? = nil,
        alertMin: Double? = nil,
        alertMax: Double? = nil
    ) {
        self.displayName = displayName
        self.goalKind = goalKind
        self.goalValue = goalValue
        self.alertKind = alertKind
        self.alertMin = alertMin
        self.alertMax = alertMax
    }
}

public struct PlannedIntervalBlock: Codable, Equatable, Sendable {
    public let iterations: Int
    public let work: PlannedWorkoutStep
    public let recovery: PlannedWorkoutStep?

    public init(iterations: Int, work: PlannedWorkoutStep, recovery: PlannedWorkoutStep? = nil) {
        self.iterations = iterations
        self.work = work
        self.recovery = recovery
    }
}

public enum WorkoutPlanKind: String, Codable, Equatable, Sendable {
    case custom
    case singleGoal
    case pacer
}

public enum PlannedWorkoutStatus: String, Codable, Equatable, Sendable {
    case pending
    case scheduled
    case completed
    case cancelled
}

public struct PlannedWatchWorkout: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let kind: WorkoutPlanKind
    public let activityType: String
    public let isIndoor: Bool
    public let displayName: String
    public let scheduledFor: Date
    public let warmup: PlannedWorkoutStep?
    public let blocks: [PlannedIntervalBlock]
    public let cooldown: PlannedWorkoutStep?
    public let singleGoal: PlannedWorkoutStep?
    public let pacerDistanceMeters: Double?
    public let pacerDurationSeconds: Double?
    public let notes: String?
    public let status: PlannedWorkoutStatus
    public let createdAt: Date?
    public let updatedAt: Date?

    public init(
        id: UUID = UUID(),
        kind: WorkoutPlanKind = .custom,
        activityType: String,
        isIndoor: Bool = false,
        displayName: String,
        scheduledFor: Date,
        warmup: PlannedWorkoutStep? = nil,
        blocks: [PlannedIntervalBlock] = [],
        cooldown: PlannedWorkoutStep? = nil,
        singleGoal: PlannedWorkoutStep? = nil,
        pacerDistanceMeters: Double? = nil,
        pacerDurationSeconds: Double? = nil,
        notes: String? = nil,
        status: PlannedWorkoutStatus = .pending,
        createdAt: Date? = nil,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.kind = kind
        self.activityType = activityType
        self.isIndoor = isIndoor
        self.displayName = displayName
        self.scheduledFor = scheduledFor
        self.warmup = warmup
        self.blocks = blocks
        self.cooldown = cooldown
        self.singleGoal = singleGoal
        self.pacerDistanceMeters = pacerDistanceMeters
        self.pacerDurationSeconds = pacerDurationSeconds
        self.notes = notes
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decodeIfPresent(WorkoutPlanKind.self, forKey: .kind) ?? .custom
        activityType = try c.decode(String.self, forKey: .activityType)
        isIndoor = try c.decodeIfPresent(Bool.self, forKey: .isIndoor) ?? false
        displayName = try c.decode(String.self, forKey: .displayName)
        scheduledFor = try c.decode(Date.self, forKey: .scheduledFor)
        warmup = try c.decodeIfPresent(PlannedWorkoutStep.self, forKey: .warmup)
        blocks = try c.decodeIfPresent([PlannedIntervalBlock].self, forKey: .blocks) ?? []
        cooldown = try c.decodeIfPresent(PlannedWorkoutStep.self, forKey: .cooldown)
        singleGoal = try c.decodeIfPresent(PlannedWorkoutStep.self, forKey: .singleGoal)
        pacerDistanceMeters = try c.decodeIfPresent(Double.self, forKey: .pacerDistanceMeters)
        pacerDurationSeconds = try c.decodeIfPresent(Double.self, forKey: .pacerDurationSeconds)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        status = try c.decodeIfPresent(PlannedWorkoutStatus.self, forKey: .status) ?? .pending
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
    }

    public func withStatus(_ newStatus: PlannedWorkoutStatus, updatedAt: Date = Date()) -> PlannedWatchWorkout {
        PlannedWatchWorkout(
            id: id,
            kind: kind,
            activityType: activityType,
            isIndoor: isIndoor,
            displayName: displayName,
            scheduledFor: scheduledFor,
            warmup: warmup,
            blocks: blocks,
            cooldown: cooldown,
            singleGoal: singleGoal,
            pacerDistanceMeters: pacerDistanceMeters,
            pacerDurationSeconds: pacerDurationSeconds,
            notes: notes,
            status: newStatus,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}

// MARK: - Planned Gram Meals (Agent -> iCloud Inbox -> Gram -> Apple Health Dietary*)

public enum PlannedGramMealStatus: String, Codable, Equatable, Sendable {
    case pending
    case ingested
    case cancelled
    case removed
}

public struct PlannedGramMeal: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let delegation: AgentDelegation?
    public let dateString: String
    public let proteinPoints: Double
    public let carbPoints: Double
    public let fatPoints: Double
    public let alcoholPoints: Double
    public let cheatPoints: Double
    public let fiberGrams: Double?
    public let waterMilliliters: Double?
    public let label: String
    public let emoji: String?
    public let note: String?
    public let status: PlannedGramMealStatus
    public let createdAt: Date?
    public let updatedAt: Date?

    public init(
        id: UUID = UUID(),
        delegation: AgentDelegation? = nil,
        dateString: String,
        proteinPoints: Double = 0,
        carbPoints: Double = 0,
        fatPoints: Double = 0,
        alcoholPoints: Double = 0,
        cheatPoints: Double = 0,
        fiberGrams: Double? = nil,
        waterMilliliters: Double? = nil,
        label: String,
        emoji: String? = nil,
        note: String? = nil,
        status: PlannedGramMealStatus = .pending,
        createdAt: Date? = nil,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.delegation = delegation
        self.dateString = dateString
        self.proteinPoints = proteinPoints
        self.carbPoints = carbPoints
        self.fatPoints = fatPoints
        self.alcoholPoints = alcoholPoints
        self.cheatPoints = cheatPoints
        self.fiberGrams = fiberGrams
        self.waterMilliliters = waterMilliliters
        self.label = label
        self.emoji = emoji
        self.note = note
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        delegation = try c.decodeIfPresent(AgentDelegation.self, forKey: .delegation)
        dateString = try c.decode(String.self, forKey: .dateString)
        proteinPoints = try c.decodeIfPresent(Double.self, forKey: .proteinPoints) ?? 0
        carbPoints = try c.decodeIfPresent(Double.self, forKey: .carbPoints) ?? 0
        fatPoints = try c.decodeIfPresent(Double.self, forKey: .fatPoints) ?? 0
        alcoholPoints = try c.decodeIfPresent(Double.self, forKey: .alcoholPoints) ?? 0
        cheatPoints = try c.decodeIfPresent(Double.self, forKey: .cheatPoints) ?? 0
        fiberGrams = try c.decodeIfPresent(Double.self, forKey: .fiberGrams)
        waterMilliliters = try c.decodeIfPresent(Double.self, forKey: .waterMilliliters)
        label = try c.decode(String.self, forKey: .label)
        emoji = try c.decodeIfPresent(String.self, forKey: .emoji)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        status = try c.decodeIfPresent(PlannedGramMealStatus.self, forKey: .status) ?? .pending
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
    }

    /// Canonical Gram energy formula: (P*200) + (C*200) + (F*120) + (A*200) + (X*200) kcal.
    public var estimatedCalories: Double {
        (proteinPoints * 200) +
        (carbPoints * 200) +
        (fatPoints * 120) +
        (alcoholPoints * 200) +
        (cheatPoints * 200)
    }

    /// Keep only identity and terminal state so a delayed retry cannot restore a cancelled item.
    public var removalReceipt: Self {
        Self(id: id, delegation: delegation, dateString: "", label: "", status: .removed)
    }

    public func withStatus(_ newStatus: PlannedGramMealStatus, updatedAt: Date = Date()) -> PlannedGramMeal {
        PlannedGramMeal(
            id: id,
            delegation: delegation,
            dateString: dateString,
            proteinPoints: proteinPoints,
            carbPoints: carbPoints,
            fatPoints: fatPoints,
            alcoholPoints: alcoholPoints,
            cheatPoints: cheatPoints,
            fiberGrams: fiberGrams,
            waterMilliliters: waterMilliliters,
            label: label,
            emoji: emoji,
            note: note,
            status: newStatus,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}

public enum GramMealValidationError: Error, LocalizedError, Equatable, Sendable {
    case invalidDateString(String)
    case emptyLabel
    case negativeValue(String)
    case exceedsUpperBound(String, Double)
    case noPositiveValues

    public var errorDescription: String? {
        switch self {
        case .invalidDateString(let raw):
            return "Invalid dateString '\(raw)' (expected YYYY-MM-DD calendar date)"
        case .emptyLabel:
            return "Meal label must not be empty"
        case .negativeValue(let field):
            return "Field '\(field)' must be a finite non-negative number"
        case .exceedsUpperBound(let field, let max):
            return "Field '\(field)' exceeds upper bound (\(max))"
        case .noPositiveValues:
            return "Meal must include at least one positive macro point, fiber, or water value"
        }
    }
}

public enum GramMealValidator: Sendable {
    public static let maxMacroPoints: Double = 25.0
    public static let maxFiberGrams: Double = 200.0
    public static let maxWaterMilliliters: Double = 10_000.0

    public static func validate(_ meal: PlannedGramMeal) throws {
        guard isValidDayString(meal.dateString) else {
            throw GramMealValidationError.invalidDateString(meal.dateString)
        }

        let trimmedLabel = meal.label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLabel.isEmpty else {
            throw GramMealValidationError.emptyLabel
        }

        let macroFields: [(String, Double)] = [
            ("protein_points", meal.proteinPoints),
            ("carb_points", meal.carbPoints),
            ("fat_points", meal.fatPoints),
            ("alcohol_points", meal.alcoholPoints),
            ("cheat_points", meal.cheatPoints)
        ]

        var hasPositive = false
        for (name, value) in macroFields {
            guard value.isFinite, value >= 0 else {
                throw GramMealValidationError.negativeValue(name)
            }
            guard value <= maxMacroPoints else {
                throw GramMealValidationError.exceedsUpperBound(name, maxMacroPoints)
            }
            if value > 0 { hasPositive = true }
        }

        if let fiber = meal.fiberGrams {
            guard fiber.isFinite, fiber >= 0 else {
                throw GramMealValidationError.negativeValue("fiber_grams")
            }
            guard fiber <= maxFiberGrams else {
                throw GramMealValidationError.exceedsUpperBound("fiber_grams", maxFiberGrams)
            }
            if fiber > 0 { hasPositive = true }
        }

        if let water = meal.waterMilliliters {
            guard water.isFinite, water >= 0 else {
                throw GramMealValidationError.negativeValue("water_milliliters")
            }
            guard water <= maxWaterMilliliters else {
                throw GramMealValidationError.exceedsUpperBound("water_milliliters", maxWaterMilliliters)
            }
            if water > 0 { hasPositive = true }
        }

        guard hasPositive else {
            throw GramMealValidationError.noPositiveValues
        }
    }

    public static func isValidDayString(_ raw: String) -> Bool {
        guard raw.count == 10 else { return false }
        let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let date = BulkheadHealthCodec.date(fromDayString: raw, timeZone: TimeZone(secondsFromGMT: 0) ?? .current) else {
            return false
        }
        return BulkheadHealthCodec.dayString(from: date, timeZone: TimeZone(secondsFromGMT: 0) ?? .current) == raw
    }
}

// MARK: - Phase 2 Strength Logging HealthKit Metadata Seam

/// Phase 2 seam for writing `.traditionalStrengthTraining` workouts to Apple Health with
/// idempotent `HKMetadataKeySyncIdentifier`/`HKMetadataKeySyncVersion` deduplication and
/// 1:1 link to structured set/rep/kg/RPE logs in iCloud via `HKMetadataKeyExternalUUID`.
public struct StrengthWorkoutMetadataSeam: Codable, Equatable, Sendable {
    public let externalUUID: UUID
    public let syncIdentifier: String
    public let syncVersion: Int
    public let brandName: String?
    public let isIndoor: Bool
    public let isCoached: Bool
    public let effortScore: Double?

    public init(
        externalUUID: UUID = UUID(),
        syncIdentifier: String? = nil,
        syncVersion: Int = 1,
        brandName: String? = nil,
        isIndoor: Bool = true,
        isCoached: Bool = false,
        effortScore: Double? = nil
    ) {
        self.externalUUID = externalUUID
        self.syncIdentifier = syncIdentifier ?? "ballast.strength.\(externalUUID.uuidString.lowercased())"
        self.syncVersion = max(1, syncVersion)
        self.brandName = brandName
        self.isIndoor = isIndoor
        self.isCoached = isCoached
        self.effortScore = effortScore
    }

    #if canImport(HealthKit)
    public func healthKitMetadataDictionary() -> [String: Any] {
        var meta: [String: Any] = [
            HKMetadataKeyExternalUUID: externalUUID.uuidString,
            HKMetadataKeySyncIdentifier: syncIdentifier,
            HKMetadataKeySyncVersion: syncVersion,
            HKMetadataKeyIndoorWorkout: isIndoor,
            HKMetadataKeyCoachedWorkout: isCoached
        ]
        if let brandName, !brandName.isEmpty {
            meta[HKMetadataKeyWorkoutBrandName] = brandName
        }
        return meta
    }

    public func effortScoreSample(start: Date, end: Date) -> HKQuantitySample? {
        guard let effortScore, effortScore >= 1.0, effortScore <= 10.0,
              let effortType = HKQuantityType.quantityType(forIdentifier: .workoutEffortScore) else {
            return nil
        }
        let quantity = HKQuantity(unit: .appleEffortScore(), doubleValue: effortScore)
        return HKQuantitySample(
            type: effortType,
            quantity: quantity,
            start: start,
            end: end,
            metadata: [
                HKMetadataKeyExternalUUID: externalUUID.uuidString,
                HKMetadataKeySyncIdentifier: "\(syncIdentifier).effort",
                HKMetadataKeySyncVersion: syncVersion
            ]
        )
    }
    #endif
}
