// HealthKitTypeCatalog — Canonical HealthKit type, unit, sleep stage, and activity mappers.
// INVARIANT: Bulk permissions and background observers follow the same enabled features.
// WHY: Keeps HealthKit identifier/unit tables in one auditable module across Ballast and tests.

import Foundation
#if canImport(HealthKit)
import HealthKit

public enum HealthMetricKind: String, CaseIterable, Sendable {
    // Recovery & Vitals
    case heartRate = "heart-rate"
    case restingHeartRate = "resting-heart-rate"
    case hrv = "hrv"
    case heartRateRecovery = "heart-rate-recovery"
    case vo2max = "vo2max"
    case respiratoryRate = "respiratory-rate"
    case spo2 = "spo2"
    case walkingHeartRate = "walking-heart-rate"
    case wristTemperature = "wrist-temperature"
    case sleepingBreathingDisturbances = "sleeping-breathing-disturbances"

    // Daily Activity
    case steps = "steps"
    case activeEnergy = "active-energy"
    case basalEnergy = "basal-energy"
    case exerciseTime = "exercise-time"
    case distance = "distance"

    // Body Composition
    case weight = "weight"
    case bmi = "bmi"
    case height = "height"
    case bodyFatPercentage = "body-fat-percentage"
    case leanBodyMass = "lean-body-mass"
    case waistCircumference = "waist-circumference"

    // Dietary Nutrition
    case dietaryEnergy = "dietary-energy"
    case dietaryProtein = "dietary-protein"
    case dietaryCarbohydrates = "dietary-carbohydrates"
    case dietaryFatTotal = "dietary-fat-total"
    case dietaryFiber = "dietary-fiber"
    case dietaryWater = "dietary-water"

    // Running Dynamics & Effort
    case runningSpeed = "running-speed"
    case runningPower = "running-power"
    case runningStrideLength = "running-stride-length"
    case runningGroundContact = "running-ground-contact"
    case runningVerticalOscillation = "running-vertical-oscillation"
    case workoutEffortScore = "workout-effort-score"
    case estimatedWorkoutEffortScore = "estimated-workout-effort-score"

    public var quantityTypeIdentifier: HKQuantityTypeIdentifier {
        switch self {
        case .heartRate: return .heartRate
        case .restingHeartRate: return .restingHeartRate
        case .hrv: return .heartRateVariabilitySDNN
        case .heartRateRecovery: return .heartRateRecoveryOneMinute
        case .vo2max: return .vo2Max
        case .respiratoryRate: return .respiratoryRate
        case .spo2: return .oxygenSaturation
        case .walkingHeartRate: return .walkingHeartRateAverage
        case .wristTemperature: return .appleSleepingWristTemperature
        case .sleepingBreathingDisturbances: return .appleSleepingBreathingDisturbances
        case .steps: return .stepCount
        case .activeEnergy: return .activeEnergyBurned
        case .basalEnergy: return .basalEnergyBurned
        case .exerciseTime: return .appleExerciseTime
        case .distance: return .distanceWalkingRunning
        case .weight: return .bodyMass
        case .bmi: return .bodyMassIndex
        case .height: return .height
        case .bodyFatPercentage: return .bodyFatPercentage
        case .leanBodyMass: return .leanBodyMass
        case .waistCircumference: return .waistCircumference
        case .dietaryEnergy: return .dietaryEnergyConsumed
        case .dietaryProtein: return .dietaryProtein
        case .dietaryCarbohydrates: return .dietaryCarbohydrates
        case .dietaryFatTotal: return .dietaryFatTotal
        case .dietaryFiber: return .dietaryFiber
        case .dietaryWater: return .dietaryWater
        case .runningSpeed: return .runningSpeed
        case .runningPower: return .runningPower
        case .runningStrideLength: return .runningStrideLength
        case .runningGroundContact: return .runningGroundContactTime
        case .runningVerticalOscillation: return .runningVerticalOscillation
        case .workoutEffortScore: return .workoutEffortScore
        case .estimatedWorkoutEffortScore: return .estimatedWorkoutEffortScore
        }
    }

    public var unit: HKUnit {
        switch self {
        case .heartRate, .restingHeartRate, .walkingHeartRate, .heartRateRecovery, .respiratoryRate:
            return HKUnit.count().unitDivided(by: .minute())
        case .hrv:
            return .secondUnit(with: .milli)
        case .vo2max:
            return HKUnit.literUnit(with: .milli)
                .unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .minute()))
        case .spo2, .bodyFatPercentage:
            return .percent()
        case .wristTemperature:
            return .degreeCelsius()
        case .sleepingBreathingDisturbances:
            return .count()
        case .steps:
            return .count()
        case .activeEnergy, .basalEnergy, .dietaryEnergy:
            return .kilocalorie()
        case .exerciseTime:
            return .minute()
        case .distance:
            return .meter()
        case .weight, .leanBodyMass:
            return .gramUnit(with: .kilo)
        case .bmi:
            return .count()
        case .height, .waistCircumference:
            return .meterUnit(with: .centi)
        case .dietaryProtein, .dietaryCarbohydrates, .dietaryFatTotal, .dietaryFiber:
            return .gram()
        case .dietaryWater:
            return .literUnit(with: .milli)
        case .runningSpeed:
            return HKUnit.meter().unitDivided(by: .second())
        case .runningPower:
            return .watt()
        case .runningStrideLength:
            return .meter()
        case .runningGroundContact:
            return .secondUnit(with: .milli)
        case .runningVerticalOscillation:
            return .meterUnit(with: .centi)
        case .workoutEffortScore, .estimatedWorkoutEffortScore:
            return .appleEffortScore()
        }
    }

    public var isCumulative: Bool {
        switch self {
        case .steps, .activeEnergy, .basalEnergy, .exerciseTime, .distance,
             .dietaryEnergy, .dietaryProtein, .dietaryCarbohydrates,
             .dietaryFatTotal, .dietaryFiber, .dietaryWater:
            return true
        default:
            return false
        }
    }

    public var quantityType: HKQuantityType? {
        HKQuantityType.quantityType(forIdentifier: quantityTypeIdentifier)
    }
}

public enum HealthActivityTypeMapper: Sendable {
    public static func canonicalName(for type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: return "running"
        case .cycling: return "cycling"
        case .walking: return "walking"
        case .swimming: return "swimming"
        case .hiking: return "hiking"
        case .yoga: return "yoga"
        case .pilates: return "pilates"
        case .flexibility: return "flexibility"
        case .mindAndBody: return "mind_and_body"
        case .functionalStrengthTraining: return "functional_strength"
        case .traditionalStrengthTraining: return "strength_training"
        case .highIntensityIntervalTraining: return "hiit"
        case .elliptical: return "elliptical"
        case .rowing: return "rowing"
        case .stairClimbing: return "stair_climbing"
        case .crossTraining: return "cross_training"
        case .mixedCardio: return "mixed_cardio"
        case .coreTraining: return "core_training"
        case .cooldown: return "cooldown"
        case .climbing: return "climbing"
        case .tennis: return "tennis"
        case .pickleball: return "pickleball"
        case .racquetball: return "racquetball"
        case .squash: return "squash"
        case .badminton: return "badminton"
        case .tableTennis: return "table_tennis"
        case .soccer: return "soccer"
        case .basketball: return "basketball"
        case .volleyball: return "volleyball"
        case .golf: return "golf"
        case .boxing: return "boxing"
        case .martialArts: return "martial_arts"
        case .kickboxing: return "kickboxing"
        case .jumpRope: return "jump_rope"
        case .cardioDance, .socialDance: return "dance"
        case .downhillSkiing: return "downhill_skiing"
        case .crossCountrySkiing: return "cross_country_skiing"
        case .snowboarding: return "snowboarding"
        case .skatingSports: return "skating"
        case .surfingSports: return "surfing"
        case .paddleSports: return "paddle_sports"
        case .swimBikeRun: return "triathlon"
        default: return "other"
        }
    }

    public static func activityType(from name: String) -> HKWorkoutActivityType? {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "running", "run": return .running
        case "cycling", "bike", "ride": return .cycling
        case "walking", "walk": return .walking
        case "swimming", "swim": return .swimming
        case "hiking", "hike": return .hiking
        case "yoga": return .yoga
        case "pilates": return .pilates
        case "flexibility": return .flexibility
        case "mind_and_body": return .mindAndBody
        case "functional_strength", "functionalstrength": return .functionalStrengthTraining
        case "strength_training", "strength", "traditional_strength": return .traditionalStrengthTraining
        case "hiit", "high_intensity_interval_training": return .highIntensityIntervalTraining
        case "elliptical": return .elliptical
        case "rowing", "row": return .rowing
        case "stair_climbing", "stairs": return .stairClimbing
        case "cross_training": return .crossTraining
        case "mixed_cardio": return .mixedCardio
        case "core_training", "core": return .coreTraining
        case "cooldown": return .cooldown
        case "climbing": return .climbing
        case "tennis": return .tennis
        case "pickleball": return .pickleball
        case "racquetball": return .racquetball
        case "squash": return .squash
        case "badminton": return .badminton
        case "table_tennis": return .tableTennis
        case "soccer": return .soccer
        case "basketball": return .basketball
        case "volleyball": return .volleyball
        case "golf": return .golf
        case "boxing": return .boxing
        case "martial_arts": return .martialArts
        case "kickboxing": return .kickboxing
        case "jump_rope": return .jumpRope
        case "dance", "cardio_dance": return .cardioDance
        case "downhill_skiing", "skiing": return .downhillSkiing
        case "cross_country_skiing": return .crossCountrySkiing
        case "snowboarding": return .snowboarding
        case "skating": return .skatingSports
        case "surfing": return .surfingSports
        case "paddle_sports": return .paddleSports
        case "triathlon", "multisport": return .swimBikeRun
        case "other": return .other
        default: return nil
        }
    }

    public static func workoutEventName(for type: HKWorkoutEventType) -> String {
        switch type {
        case .pause: return "pause"
        case .resume: return "resume"
        case .lap: return "lap"
        case .marker: return "marker"
        case .motionPaused: return "motion_paused"
        case .motionResumed: return "motion_resumed"
        case .segment: return "segment"
        case .pauseOrResumeRequest: return "pause_or_resume_request"
        @unknown default: return "unknown"
        }
    }

    public static func sleepStageName(for value: Int) -> String {
        switch HKCategoryValueSleepAnalysis(rawValue: value) {
        case .inBed: return "inBed"
        case .asleepUnspecified: return "asleepUnspecified"
        case .awake: return "awake"
        case .asleepCore: return "asleepCore"
        case .asleepDeep: return "asleepDeep"
        case .asleepREM: return "asleepREM"
        default: return "unknown"
        }
    }

    public static func distanceQuantityType(for activity: HKWorkoutActivityType) -> HKQuantityType? {
        switch activity {
        case .cycling:
            return HKQuantityType.quantityType(forIdentifier: .distanceCycling)
        case .swimming:
            return HKQuantityType.quantityType(forIdentifier: .distanceSwimming)
        case .downhillSkiing, .snowboarding:
            return HKQuantityType.quantityType(forIdentifier: .distanceDownhillSnowSports)
        case .crossCountrySkiing:
            return HKQuantityType.quantityType(forIdentifier: .distanceCrossCountrySkiing)
        case .rowing:
            return HKQuantityType.quantityType(forIdentifier: .distanceRowing)
        case .paddleSports:
            return HKQuantityType.quantityType(forIdentifier: .distancePaddleSports)
        case .skatingSports:
            return HKQuantityType.quantityType(forIdentifier: .distanceSkatingSports)
        default:
            return HKQuantityType.quantityType(forIdentifier: .distanceWalkingRunning)
        }
    }
}

public enum BallastHealthKitPermissions: Sendable {
    static let dietaryMetrics: [HealthMetricKind] = [
        .dietaryEnergy, .dietaryProtein, .dietaryCarbohydrates, .dietaryFatTotal, .dietaryFiber, .dietaryWater
    ]

    public static func readTypes(for features: BallastFeatures) -> Set<HKObjectType> {
        guard features.usesHealthSummary else { return [] }
        var types = Set<HKObjectType>()
        var metrics = [HealthMetricKind]()
        if features.recovery || features.training {
            types.insert(HKObjectType.workoutType())
            metrics += [.heartRate, .heartRateRecovery, .steps, .activeEnergy, .workoutEffortScore, .estimatedWorkoutEffortScore]
        }
        if features.recovery || features.running { metrics.append(.distance) }
        if features.running {
            metrics += [.runningSpeed, .runningPower, .runningStrideLength, .runningGroundContact, .runningVerticalOscillation]
        }
        if features.nutrition != .off { metrics += dietaryMetrics }
        if features.recovery {
            metrics += [.hrv, .restingHeartRate, .vo2max, .respiratoryRate, .spo2, .wristTemperature,
                        .sleepingBreathingDisturbances, .basalEnergy, .exerciseTime,
                        .weight, .bodyFatPercentage, .bmi, .leanBodyMass, .waistCircumference]
        }
        for metric in metrics {
            if let type = metric.quantityType { types.insert(type) }
        }
        guard features.recovery else { return types }
        if let cyclingDist = HKQuantityType.quantityType(forIdentifier: .distanceCycling) {
            types.insert(cyclingDist)
        }
        if let swimmingDist = HKQuantityType.quantityType(forIdentifier: .distanceSwimming) {
            types.insert(swimmingDist)
        }
        for id: HKQuantityTypeIdentifier in [
            .cyclingPower, .cyclingSpeed, .cyclingCadence, .swimmingStrokeCount,
            .distanceDownhillSnowSports, .distanceRowing, .distancePaddleSports,
            .distanceCrossCountrySkiing, .distanceSkatingSports
        ] {
            if let qt = HKQuantityType.quantityType(forIdentifier: id) {
                types.insert(qt)
            }
        }
        types.insert(HKSeriesType.heartbeat())
        if let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) {
            types.insert(sleepType)
        }
        if let menstrualType = HKObjectType.categoryType(forIdentifier: .menstrualFlow) {
            types.insert(menstrualType)
        }
        if #available(iOS 26.2, macOS 26.2, watchOS 26.2, *) {
            if let htnType = HKObjectType.categoryType(forIdentifier: .hypertensionEvent) {
                types.insert(htnType)
            }
        }
        if #available(iOS 27.0, macOS 27.0, watchOS 27.0, *) {
            if let rmssdType = HKQuantityType.quantityType(forIdentifier: .heartRateVariabilityRMSSD) {
                types.insert(rmssdType)
            }
        }
        // INVARIANT: Never pass per-object authorization types (e.g. userAnnotatedMedicationType / medicationDoseEventType)
        // into bulk requestAuthorization(toShare:read:) — HealthKit throws NSInvalidArgumentException.
        return types.filter { !$0.requiresPerObjectAuthorization() }
    }

    public static func readTypes() -> Set<HKObjectType> {
        readTypes(for: BallastFeatures(nutrition: .health))
    }

    /// iOS 26+ Medications require per-object read authorization (`requestPerObjectReadAuthorization`)
    /// rather than bulk `requestAuthorization(toShare:read:)`.
    @available(iOS 26.0, macOS 26.0, watchOS 26.0, *)
    public static func perObjectMedicationType() -> HKObjectType {
        HKObjectType.userAnnotatedMedicationType()
    }

    public static func phase2StrengthWriteTypes() -> Set<HKSampleType> {
        var types = Set<HKSampleType>()
        types.insert(HKObjectType.workoutType())
        if let effort = HKQuantityType.quantityType(forIdentifier: .workoutEffortScore) {
            types.insert(effort)
        }
        return types
    }

    /// Background observer sample types: workouts get `.immediate`, rollups get `.hourly`.
    public static func observedSampleTypes() -> [(type: HKSampleType, frequency: HKUpdateFrequency)] {
        var list: [(HKSampleType, HKUpdateFrequency)] = [
            (HKObjectType.workoutType(), .immediate)
        ]
        if let sleep = HKCategoryType.categoryType(forIdentifier: .sleepAnalysis) {
            list.append((sleep, .hourly))
        }
        for metric: HealthMetricKind in [
            .hrv, .restingHeartRate, .heartRateRecovery, .steps, .dietaryEnergy,
            .weight, .bodyFatPercentage, .bmi, .leanBodyMass, .waistCircumference
        ] {
            if let qt = metric.quantityType {
                list.append((qt, .hourly))
            }
        }
        if #available(iOS 27.0, macOS 27.0, watchOS 27.0, *) {
            if let rmssd = HKQuantityType.quantityType(forIdentifier: .heartRateVariabilityRMSSD) {
                list.append((rmssd, .hourly))
            }
        }
        return list
    }
}
#endif
