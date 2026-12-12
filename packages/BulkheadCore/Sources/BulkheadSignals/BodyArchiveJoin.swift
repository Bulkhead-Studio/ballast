// BodyArchiveJoin.swift — Reconstruct body measurements from normalized quantity samples.
// INVARIANT: One row per weight, with original sample identities and source provenance intact.
// WHY: Readers share matching rules while the writing app alone determines deletion rights.

import Foundation

/// Values are kilograms, percentage points, BMI units or centimeters, depending on the stream.
public struct NormalizedBodySample: Equatable, Sendable {
    public let uuid: UUID
    public let startDate: Date
    public let value: Double
    public let sourceName: String
    public let sourceBundleID: String
    public let externalUUID: String?

    public init(uuid: UUID, startDate: Date, value: Double, sourceName: String,
                sourceBundleID: String, externalUUID: String? = nil) {
        self.uuid = uuid
        self.startDate = startDate
        self.value = value
        self.sourceName = sourceName
        self.sourceBundleID = sourceBundleID
        self.externalUUID = externalUUID
    }

    fileprivate var epoch: TimeInterval { startDate.timeIntervalSince1970 }

    fileprivate static func newestFirst(_ a: Self, _ b: Self) -> Bool {
        a.startDate == b.startDate ? a.uuid < b.uuid : a.startDate > b.startDate
    }
}

/// Waist uses the same provenance and units as the other normalized streams, with a separate day join.
public typealias NormalizedWaistSample = NormalizedBodySample

public struct JoinedBodyRecord: Equatable, Sendable {
    public let weight: NormalizedBodySample
    public let bodyFat: NormalizedBodySample?
    public let bmi: NormalizedBodySample?
    public let leanMass: NormalizedBodySample?
    public let waist: NormalizedWaistSample?

    public var measurement: BodyMeasurement {
        BodyMeasurement(date: weight.startDate, weightKg: weight.value, bodyFatPercent: bodyFat?.value,
                        bmi: bmi?.value, leanMassKg: leanMass?.value, waistCm: waist?.value)
    }
}

public enum BodyArchiveJoin {
    private struct SampleIndex {
        var byExternalID: [String: NormalizedBodySample] = [:]
        var bySource: [String: [NormalizedBodySample]] = [:]

        init(_ samples: [NormalizedBodySample]) {
            // Replay Tare's descending query order, including last assignment for repeated external IDs.
            for sample in samples.sorted(by: NormalizedBodySample.newestFirst) {
                if let id = sample.externalUUID { byExternalID[id] = sample }
                bySource[sample.sourceBundleID, default: []].append(sample)
            }
        }

        func match(_ weight: NormalizedBodySample) -> NormalizedBodySample? {
            if let id = weight.externalUUID, let exact = byExternalID[id] { return exact }
            guard let candidates = bySource[weight.sourceBundleID] else { return nil }
            let target = weight.epoch
            var lo = 0
            var hi = candidates.count
            while lo < hi {
                let mid = (lo + hi) >> 1
                if candidates[mid].epoch > target { lo = mid + 1 } else { hi = mid }
            }

            // Only the two neighbors can win. Tare prefers the earlier reading on ties
            // and uses a strict cutoff, so exactly 65 seconds is outside the window.
            var best: NormalizedBodySample?
            var distance = 65.0
            for index in [lo, lo - 1] where candidates.indices.contains(index) {
                let delta = abs(target - candidates[index].epoch)
                if delta < distance {
                    best = candidates[index]
                    distance = delta
                }
            }
            return best
        }
    }

    public static func join(
        weights: [NormalizedBodySample], fats: [NormalizedBodySample] = [],
        bmis: [NormalizedBodySample] = [], leans: [NormalizedBodySample] = [],
        waists: [NormalizedWaistSample] = [], calendar: Calendar = .current
    ) -> (records: [JoinedBodyRecord], totalWaistRecords: Int) {
        let ordered = weights.sorted(by: NormalizedBodySample.newestFirst)
        let fat = SampleIndex(fats), bmi = SampleIndex(bmis), lean = SampleIndex(leans)
        var byExternalID: [String: NormalizedBodySample] = [:]
        var byDay: [Date: [NormalizedBodySample]] = [:]
        for weight in ordered {
            if let id = weight.externalUUID, byExternalID[id] == nil { byExternalID[id] = weight }
            byDay[calendar.startOfDay(for: weight.startDate), default: []].append(weight)
        }

        // The audit counts distinct seconds, but a shared timestamp never cancels an explicit link.
        var attached: [UUID: NormalizedWaistSample] = [:]
        var unlinked: [NormalizedWaistSample] = []
        var auditSeconds = Set<Int>()
        for waist in waists.sorted(by: NormalizedBodySample.newestFirst) {
            auditSeconds.insert(Int(waist.epoch))
            if let id = waist.externalUUID, let exact = byExternalID[id] {
                attached[exact.uuid] = waist
            } else {
                unlinked.append(waist)
            }
        }

        // Unlinked readings remain sorted newest first, then by ascending UUID.
        var lastSecond: Int?
        for waist in unlinked {
            let second = Int(waist.epoch)
            guard second != lastSecond else { continue }
            lastSecond = second
            let day = calendar.startOfDay(for: waist.startDate)
            if let nearest = byDay[day]?.min(by: { abs($0.epoch - waist.epoch) < abs($1.epoch - waist.epoch) }),
               attached[nearest.uuid] == nil {
                attached[nearest.uuid] = waist
            }
        }

        let records = ordered.map { weight in
            JoinedBodyRecord(weight: weight, bodyFat: fat.match(weight), bmi: bmi.match(weight),
                             leanMass: lean.match(weight), waist: attached[weight.uuid])
        }
        return (records, auditSeconds.count)
    }
}
