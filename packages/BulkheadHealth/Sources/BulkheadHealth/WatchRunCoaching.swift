// WatchRunCoaching — Deterministic HR zones, splits, target coaching, cadence, and elevation math.
// INVARIANT: Pure state machines with zero timers or HealthKit dependencies; pace alerts invert s/km safely.
// WHY: Keeps Watch wrist coaching accurate, debounced, and 100% unit-testable without hardware.

import Foundation

public struct HeartRateZoneReading: Equatable, Sendable {
    public let zone: Int
    public let progressInZone: Double
    public let percentOfMax: Double
    public let lowerBPM: Double
    public let upperBPM: Double

    public init(zone: Int, progressInZone: Double, percentOfMax: Double, lowerBPM: Double, upperBPM: Double) {
        self.zone = zone
        self.progressInZone = progressInZone
        self.percentOfMax = percentOfMax
        self.lowerBPM = lowerBPM
        self.upperBPM = upperBPM
    }
}

public enum HeartRateZones {
    /// Returns inclusive lower and upper BPM bounds for zones 1...5 using Karvonen Heart Rate Reserve
    /// when resting HR is available (matching Apple Watch default HR zones), or %MaxHR otherwise.
    public static func bounds(
        forZone zone: Int,
        maxHeartRateBPM: Double = 190.0,
        restingHeartRateBPM: Double? = nil
    ) -> ClosedRange<Double> {
        let clampedZone = max(1, min(5, zone))
        let maxHR = max(130.0, min(225.0, maxHeartRateBPM))
        let thresholds: [(Double, Double)] = [
            (0.50, 0.60),
            (0.60, 0.70),
            (0.70, 0.80),
            (0.80, 0.90),
            (0.90, 1.00)
        ]
        let (lowFrac, highFrac) = thresholds[clampedZone - 1]
        if let resting = restingHeartRateBPM, resting.isFinite, (30.0...110.0).contains(resting), maxHR - resting >= 40.0 {
            let reserve = maxHR - resting
            return (resting + reserve * lowFrac)...(resting + reserve * highFrac)
        }
        return (maxHR * lowFrac)...(maxHR * highFrac)
    }

    public static func evaluate(
        bpm: Double,
        maxHeartRateBPM: Double = 190.0,
        restingHeartRateBPM: Double? = nil
    ) -> HeartRateZoneReading? {
        guard bpm.isFinite, bpm > 20, bpm < 260 else { return nil }
        let maxHR = max(130.0, min(225.0, maxHeartRateBPM))
        let z2 = bounds(forZone: 2, maxHeartRateBPM: maxHR, restingHeartRateBPM: restingHeartRateBPM)
        let z3 = bounds(forZone: 3, maxHeartRateBPM: maxHR, restingHeartRateBPM: restingHeartRateBPM)
        let z4 = bounds(forZone: 4, maxHeartRateBPM: maxHR, restingHeartRateBPM: restingHeartRateBPM)
        let z5 = bounds(forZone: 5, maxHeartRateBPM: maxHR, restingHeartRateBPM: restingHeartRateBPM)
        let z1 = bounds(forZone: 1, maxHeartRateBPM: maxHR, restingHeartRateBPM: restingHeartRateBPM)

        let zone: Int
        let range: ClosedRange<Double>
        if bpm < z2.lowerBound {
            zone = 1; range = z1
        } else if bpm < z3.lowerBound {
            zone = 2; range = z2
        } else if bpm < z4.lowerBound {
            zone = 3; range = z3
        } else if bpm < z5.lowerBound {
            zone = 4; range = z4
        } else {
            zone = 5; range = z5
        }
        let span = max(1.0, range.upperBound - range.lowerBound)
        let progress = max(0.0, min(1.0, (bpm - range.lowerBound) / span))
        return HeartRateZoneReading(
            zone: zone,
            progressInZone: progress,
            percentOfMax: bpm / maxHR,
            lowerBPM: range.lowerBound,
            upperBPM: range.upperBound
        )
    }
}

public struct RunSplit: Codable, Equatable, Identifiable, Sendable {
    public let index: Int
    public let lapNumber: Int?
    public let distanceMeters: Double
    public let durationSeconds: Double
    public let averageBPM: Double?
    public let isManual: Bool
    public let completedAtElapsed: Double

    public var id: Int { index }

    public var displayNumber: Int { lapNumber ?? index }

    public var paceSecondsPerKm: Double? {
        guard distanceMeters >= 10, durationSeconds > 0 else { return nil }
        return durationSeconds / (distanceMeters / 1000.0)
    }

    public var speedMetersPerSecond: Double? {
        guard distanceMeters >= 10, durationSeconds > 0 else { return nil }
        return distanceMeters / durationSeconds
    }

    public init(
        index: Int,
        lapNumber: Int? = nil,
        distanceMeters: Double,
        durationSeconds: Double,
        averageBPM: Double?,
        isManual: Bool,
        completedAtElapsed: Double
    ) {
        self.index = index
        self.lapNumber = lapNumber
        self.distanceMeters = distanceMeters
        self.durationSeconds = durationSeconds
        self.averageBPM = averageBPM
        self.isManual = isManual
        self.completedAtElapsed = completedAtElapsed
    }
}

public struct RunSplitTracker: Sendable {
    public let autoLapMeters: Double
    public private(set) var splits: [RunSplit] = []
    private var completedAutoLaps = 0
    private var lapStartMetres = 0.0
    private var lapStartSeconds = 0.0
    private var hrSum = 0.0
    private var hrCount = 0

    public init(autoLapMeters: Double = 1000.0) {
        self.autoLapMeters = max(50.0, autoLapMeters)
    }

    public var lastSplit: RunSplit? { splits.last }
    public var autoLapCount: Int { completedAutoLaps }

    /// Aligns split baseline after recovering an in-progress HKWorkoutSession so recovery never emits a synthetic mega-lap.
    public mutating func synchronizeRecovered(elapsedSeconds: Double, totalMetres: Double) {
        guard elapsedSeconds.isFinite, totalMetres.isFinite, elapsedSeconds >= 0, totalMetres >= 0 else { return }
        completedAutoLaps = Int(floor(totalMetres / autoLapMeters))
        lapStartMetres = totalMetres
        lapStartSeconds = elapsedSeconds
        hrSum = 0
        hrCount = 0
    }

    public func currentLapPaceSecondsPerKm(elapsedSeconds: Double, totalMetres: Double) -> Double? {
        let lapDist = totalMetres - lapStartMetres
        let lapSec = elapsedSeconds - lapStartSeconds
        guard lapDist >= 40, lapSec > 0 else { return nil }
        return lapSec / (lapDist / 1000.0)
    }

    public func averageSpeedMetersPerSecond(elapsedSeconds: Double, totalMetres: Double) -> Double? {
        guard totalMetres >= 25, elapsedSeconds > 1 else { return nil }
        return totalMetres / elapsedSeconds
    }

    /// Updates split state from monotonic cumulative metrics; returns any newly crossed automatic lap split.
    @discardableResult
    public mutating func update(elapsedSeconds: Double, totalMetres: Double, bpm: Double?) -> RunSplit? {
        guard elapsedSeconds.isFinite, totalMetres.isFinite, elapsedSeconds >= lapStartSeconds, totalMetres >= lapStartMetres else {
            return nil
        }
        if let bpm, bpm.isFinite, bpm > 20 {
            hrSum += bpm
            hrCount += 1
        }
        let targetLap = Int(floor(totalMetres / autoLapMeters))
        guard targetLap > completedAutoLaps else { return nil }
        let dist = totalMetres - lapStartMetres
        let dur = elapsedSeconds - lapStartSeconds
        guard dist > 0, dur > 0 else { return nil }
        completedAutoLaps = targetLap
        let avgHR = hrCount > 0 ? hrSum / Double(hrCount) : nil
        let split = RunSplit(
            index: splits.count + 1,
            lapNumber: targetLap,
            distanceMeters: dist,
            durationSeconds: dur,
            averageBPM: avgHR,
            isManual: false,
            completedAtElapsed: elapsedSeconds
        )
        splits.append(split)
        lapStartMetres = totalMetres
        lapStartSeconds = elapsedSeconds
        hrSum = 0
        hrCount = 0
        return split
    }

    @discardableResult
    public mutating func markManualSegment(elapsedSeconds: Double, totalMetres: Double, bpm: Double?) -> RunSplit? {
        guard elapsedSeconds.isFinite, totalMetres.isFinite else { return nil }
        if let bpm, bpm.isFinite, bpm > 20 {
            hrSum += bpm
            hrCount += 1
        }
        let dist = max(0, totalMetres - lapStartMetres)
        let dur = max(0, elapsedSeconds - lapStartSeconds)
        guard dur > 0 || dist > 0 else { return nil }
        let avgHR = hrCount > 0 ? hrSum / Double(hrCount) : nil
        let split = RunSplit(
            index: splits.count + 1,
            distanceMeters: dist,
            durationSeconds: dur,
            averageBPM: avgHR,
            isManual: true,
            completedAtElapsed: elapsedSeconds
        )
        splits.append(split)
        lapStartMetres = totalMetres
        lapStartSeconds = elapsedSeconds
        hrSum = 0
        hrCount = 0
        return split
    }
}

public enum RunTargetGuidance: String, Codable, Equatable, Sendable {
    case inZone
    case speedUp
    case slowDown

    public var shortLabel: String {
        switch self {
        case .inZone: "In Zone"
        case .speedUp: "Speed Up"
        case .slowDown: "Slow Down"
        }
    }
}

public struct TargetZoneEvaluation: Equatable, Sendable {
    public let guidance: RunTargetGuidance
    /// Normalized 0.0...1.0 gauge position where 0.25...0.75 represents the in-zone band.
    public let gaugePosition: Double
    public let rangeLabel: String
    public let cueText: String
    public let shouldCue: Bool

    public init(guidance: RunTargetGuidance, gaugePosition: Double, rangeLabel: String, cueText: String, shouldCue: Bool) {
        self.guidance = guidance
        self.gaugePosition = gaugePosition
        self.rangeLabel = rangeLabel
        self.cueText = cueText
        self.shouldCue = shouldCue
    }
}

public struct TargetZoneCoach: Sendable {
    public let graceSeconds: Double
    public let driftConfirmSeconds: Double
    public let cooldownSeconds: Double

    private var activeStepIndex: Int = -1
    private var outOfZoneSince: Double?
    private var lastCueElapsed: Double?
    private var lastOutDirection: RunTargetGuidance?

    public init(graceSeconds: Double = 15.0, driftConfirmSeconds: Double = 8.0, cooldownSeconds: Double = 25.0) {
        self.graceSeconds = graceSeconds
        self.driftConfirmSeconds = driftConfirmSeconds
        self.cooldownSeconds = cooldownSeconds
    }

    public mutating func reset(stepIndex: Int) {
        activeStepIndex = stepIndex
        outOfZoneSince = nil
        lastCueElapsed = nil
        lastOutDirection = nil
    }

    public mutating func evaluate(
        step: PlannedWorkoutStep,
        stepIndex: Int,
        elapsedSeconds: Double,
        stepElapsedSeconds: Double,
        speedMetersPerSecond: Double?,
        bpm: Double?,
        powerWatts: Double?,
        cadenceSPM: Double?,
        maxHeartRateBPM: Double = 190.0,
        restingHeartRateBPM: Double? = nil
    ) -> TargetZoneEvaluation? {
        if stepIndex != activeStepIndex {
            reset(stepIndex: stepIndex)
        }
        guard let kind = step.alertKind else { return nil }

        let guidance: RunTargetGuidance
        let gauge: Double
        let rangeLabel: String
        let cueText: String

        switch kind {
        case .paceRangeSecondsPerKm:
            guard let a = step.alertMin, let b = step.alertMax, a > 0, b > 0,
                  let speed = speedMetersPerSecond, speed > 0.2 else { return nil }
            let fastPace = min(a, b)
            let slowPace = max(a, b)
            // Exact pacer targets (fast == slow) get a +/- 5 s/km tolerance so GPS noise does not fire nonstop alerts.
            let effectiveFast = fastPace == slowPace ? max(1.0, fastPace - 5.0) : fastPace
            let effectiveSlow = fastPace == slowPace ? slowPace + 5.0 : slowPace
            let currentPace = 1000.0 / speed
            // Higher seconds/km = slower pace -> need to speed up; lower seconds/km = faster -> slow down.
            let span = max(10.0, effectiveSlow - effectiveFast)
            if currentPace > effectiveSlow {
                guidance = .speedUp
                let excess = min(1.0, (currentPace - effectiveSlow) / span)
                gauge = max(0.0, 0.25 - excess * 0.25)
                cueText = "Speed up"
            } else if currentPace < effectiveFast {
                guidance = .slowDown
                let excess = min(1.0, (effectiveFast - currentPace) / span)
                gauge = min(1.0, 0.75 + excess * 0.25)
                cueText = "Slow down"
            } else {
                guidance = .inZone
                let frac = (effectiveSlow - currentPace) / (effectiveSlow - effectiveFast)
                gauge = 0.25 + max(0.0, min(1.0, frac)) * 0.50
                cueText = "In pace zone"
            }
            rangeLabel = fastPace == slowPace
                ? "\(Self.clock(fastPace)) /km"
                : "\(Self.clock(fastPace))–\(Self.clock(slowPace)) /km"

        case .heartRateZone:
            guard let raw = step.alertMin ?? step.alertMax,
                  let zone = Int(exactly: raw), (1...5).contains(zone),
                  let bpm, bpm.isFinite else { return nil }
            let bounds = HeartRateZones.bounds(forZone: zone, maxHeartRateBPM: maxHeartRateBPM, restingHeartRateBPM: restingHeartRateBPM)
            (guidance, gauge, cueText) = Self.evaluateAscending(
                value: bpm, low: bounds.lowerBound, high: bounds.upperBound,
                lowCue: "Heart rate low", highCue: "Ease off, heart rate high", okCue: "In Zone \(zone)"
            )
            rangeLabel = "Z\(zone) · \(Int(bounds.lowerBound.rounded()))–\(Int(bounds.upperBound.rounded())) bpm"

        case .heartRateRange:
            guard let low = step.alertMin, let high = step.alertMax, low > 0, high >= low,
                  let bpm, bpm.isFinite else { return nil }
            (guidance, gauge, cueText) = Self.evaluateAscending(
                value: bpm, low: low, high: high,
                lowCue: "Heart rate low", highCue: "Ease off, heart rate high", okCue: "In heart rate zone"
            )
            rangeLabel = "\(Int(low.rounded()))–\(Int(high.rounded())) bpm"

        case .powerRangeWatts:
            guard let low = step.alertMin, let high = step.alertMax, low > 0, high >= low,
                  let power = powerWatts, power.isFinite else { return nil }
            (guidance, gauge, cueText) = Self.evaluateAscending(
                value: power, low: low, high: high,
                lowCue: "Power low", highCue: "Ease off, power high", okCue: "In power zone"
            )
            rangeLabel = "\(Int(low.rounded()))–\(Int(high.rounded())) W"

        case .cadenceRange:
            guard let low = step.alertMin, let high = step.alertMax, low > 0, high >= low,
                  let cadence = cadenceSPM, cadence.isFinite else { return nil }
            (guidance, gauge, cueText) = Self.evaluateAscending(
                value: cadence, low: low, high: high,
                lowCue: "Cadence low", highCue: "Cadence high", okCue: "In cadence zone"
            )
            rangeLabel = "\(Int(low.rounded()))–\(Int(high.rounded())) spm"
        }

        var shouldCue = false
        if guidance == .inZone {
            outOfZoneSince = nil
            lastOutDirection = nil
        } else if stepElapsedSeconds >= graceSeconds {
            if lastOutDirection != guidance || outOfZoneSince == nil {
                outOfZoneSince = elapsedSeconds
                lastOutDirection = guidance
            }
            if let since = outOfZoneSince, elapsedSeconds - since >= driftConfirmSeconds {
                if let prev = lastCueElapsed {
                    if elapsedSeconds - prev >= cooldownSeconds {
                        shouldCue = true
                        lastCueElapsed = elapsedSeconds
                    }
                } else {
                    shouldCue = true
                    lastCueElapsed = elapsedSeconds
                }
            }
        }

        return TargetZoneEvaluation(
            guidance: guidance,
            gaugePosition: gauge,
            rangeLabel: rangeLabel,
            cueText: cueText,
            shouldCue: shouldCue
        )
    }

    private static func evaluateAscending(
        value: Double,
        low: Double,
        high: Double,
        lowCue: String,
        highCue: String,
        okCue: String
    ) -> (RunTargetGuidance, Double, String) {
        let span = max(5.0, high - low)
        if value < low {
            let deficit = min(1.0, (low - value) / span)
            return (.speedUp, max(0.0, 0.25 - deficit * 0.25), lowCue)
        } else if value > high {
            let excess = min(1.0, (value - high) / span)
            return (.slowDown, min(1.0, 0.75 + excess * 0.25), highCue)
        } else {
            let frac = high == low ? 0.5 : (value - low) / (high - low)
            return (.inZone, 0.25 + max(0.0, min(1.0, frac)) * 0.50, okCue)
        }
    }

    public static func spokenPace(_ secondsPerKm: Double) -> String {
        guard secondsPerKm.isFinite, secondsPerKm > 0, secondsPerKm < 1_000_000 else { return "" }
        let total = Int(secondsPerKm.rounded())
        let mins = total / 60
        let secs = total % 60
        return secs == 0 ? "\(mins) flat" : "\(mins) \(secs)"
    }

    private static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1_000_000 else { return "–:––" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

public struct RollingCadenceEstimator: Sendable {
    private struct Point: Sendable {
        let elapsedSeconds: Double
        let cumulativeSteps: Double
    }
    private let windowSeconds: Double
    private var samples: [Point] = []

    public init(windowSeconds: Double = 15.0) {
        self.windowSeconds = max(5.0, windowSeconds)
    }

    public mutating func record(elapsedSeconds: Double, cumulativeSteps: Double) -> Double? {
        guard elapsedSeconds.isFinite, cumulativeSteps.isFinite, elapsedSeconds >= 0, cumulativeSteps >= 0 else { return nil }
        if let last = samples.last {
            if elapsedSeconds <= last.elapsedSeconds {
                samples[samples.count - 1] = Point(
                    elapsedSeconds: last.elapsedSeconds,
                    cumulativeSteps: max(last.cumulativeSteps, cumulativeSteps)
                )
            } else if samples.count >= 2 && floor(elapsedSeconds) == floor(last.elapsedSeconds) {
                // Coalesce high-frequency multi-sensor callbacks within the same 1s bucket without drifting the anchor.
                samples[samples.count - 1] = Point(
                    elapsedSeconds: elapsedSeconds,
                    cumulativeSteps: max(last.cumulativeSteps, cumulativeSteps)
                )
            } else {
                samples.append(Point(elapsedSeconds: elapsedSeconds, cumulativeSteps: max(last.cumulativeSteps, cumulativeSteps)))
            }
        } else {
            samples.append(Point(elapsedSeconds: elapsedSeconds, cumulativeSteps: cumulativeSteps))
        }
        let cutoff = elapsedSeconds - windowSeconds
        while samples.count > 2 && samples[1].elapsedSeconds <= cutoff {
            samples.removeFirst()
        }
        if samples.count > 40 {
            samples.removeFirst(samples.count - 40)
        }
        guard let first = samples.first, let last = samples.last else { return nil }
        let dt = last.elapsedSeconds - first.elapsedSeconds
        let ds = last.cumulativeSteps - first.cumulativeSteps
        guard dt >= 4.0, ds > 0 else { return nil }
        let spm = (ds / dt) * 60.0
        guard spm >= 40, spm <= 260 else { return nil }
        return spm
    }
}

public struct ElevationGainTracker: Sendable {
    private let thresholdMeters: Double
    private var anchorAltitude: Double?
    public private(set) var totalGainMeters: Double = 0.0

    public init(thresholdMeters: Double = 1.5) {
        self.thresholdMeters = max(0.5, thresholdMeters)
    }

    public mutating func record(altitudeMeters: Double, verticalAccuracyMeters: Double) {
        guard altitudeMeters.isFinite, verticalAccuracyMeters.isFinite,
              verticalAccuracyMeters > 0, verticalAccuracyMeters <= 25.0 else { return }
        guard let anchor = anchorAltitude else {
            anchorAltitude = altitudeMeters
            return
        }
        let delta = altitudeMeters - anchor
        if delta >= thresholdMeters {
            totalGainMeters += delta
            anchorAltitude = altitudeMeters
        } else if delta <= -thresholdMeters {
            anchorAltitude = altitudeMeters
        }
    }
}

public struct HeartRateZoneTracker: Sendable {
    public private(set) var secondsByZone: [Int: Double] = [:]
    private var lastElapsedSeconds: Double?
    private var weightedHRSum = 0.0
    private var weightedHRSeconds = 0.0
    private var initialBPM: Double?

    public init() {}

    public var averageBPM: Double? {
        if weightedHRSeconds > 0 {
            return weightedHRSum / weightedHRSeconds
        }
        return initialBPM
    }

    public func seconds(inZone zone: Int) -> Double {
        secondsByZone[zone] ?? 0
    }

    /// Resets the elapsed anchor after recovering an in-progress workout so resume gaps never inflate zone time.
    public mutating func synchronizeRecovered(elapsedSeconds: Double) {
        guard elapsedSeconds.isFinite, elapsedSeconds >= 0 else { return }
        if let previous = lastElapsedSeconds, elapsedSeconds < previous { return }
        lastElapsedSeconds = elapsedSeconds
    }

    public mutating func record(elapsedSeconds: Double, bpm: Double?, zone: Int?, paused: Bool) {
        guard elapsedSeconds.isFinite, elapsedSeconds >= 0 else { return }
        // Ignore out-of-order callbacks so the monotonic anchor can never regress and double-count zone time.
        if let previous = lastElapsedSeconds, elapsedSeconds < previous { return }
        let dt: Double = lastElapsedSeconds.map { elapsedSeconds - $0 } ?? 0
        lastElapsedSeconds = elapsedSeconds
        guard !paused else { return }

        let validBPM: Double? = if let bpm, bpm.isFinite, bpm > 20, bpm < 260 { bpm } else { nil }
        if let validBPM, initialBPM == nil {
            initialBPM = validBPM
        }
        // Clamp per-callback elapsed jumps to 15s so background wake gaps do not fabricate zone time or skew avg HR.
        guard dt > 0 && dt <= 15.0 else { return }
        if let validBPM {
            weightedHRSum += validBPM * dt
            weightedHRSeconds += dt
        }
        if let zone, (1...5).contains(zone) {
            secondsByZone[zone, default: 0] += dt
        }
    }
}

public struct RollingMetricSparkline: Sendable {
    public let maxPoints: Int
    public let minIntervalSeconds: Double
    public private(set) var values: [Double] = []
    private var lastRecordedElapsed: Double?

    public init(maxPoints: Int = 24, minIntervalSeconds: Double = 5.0) {
        self.maxPoints = max(4, min(60, maxPoints))
        self.minIntervalSeconds = max(1.0, minIntervalSeconds)
    }

    public mutating func record(elapsedSeconds: Double, value: Double) {
        guard elapsedSeconds.isFinite, value.isFinite, elapsedSeconds >= 0 else { return }
        if let last = lastRecordedElapsed {
            if elapsedSeconds < last { return }
            if elapsedSeconds - last < minIntervalSeconds {
                if !values.isEmpty {
                    values[values.count - 1] = value
                }
                return
            }
        }
        lastRecordedElapsed = elapsedSeconds
        values.append(value)
        if values.count > maxPoints {
            values.removeFirst(values.count - maxPoints)
        }
    }
}
