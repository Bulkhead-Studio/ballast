// BallastAIService — Deterministic score explanations and manual journal parsing.
// INVARIANT: Both functions work with AI disabled. They never instantiate a model.
// WHY: The optional assistant uses Ballast MCP separately for every data request.
import Foundation
import BulkheadHealth

public enum BallastAIBackendUsed: String, Equatable, Sendable {
    case applePrivateCloudCompute = "Apple PCC"
    case chatGPT = "ChatGPT"
    case unavailable = "Unavailable"
    case onDevice = "On-Device"
    case deterministic = "Deterministic"
}

public struct BallastMorningBrief: Equatable, Sendable {
    public let headline: String
    public let focusAction: String
    public let caution: String?
    public let backend: BallastAIBackendUsed

    public init(
        headline: String,
        focusAction: String,
        caution: String? = nil,
        backend: BallastAIBackendUsed
    ) {
        self.headline = headline
        self.focusAction = focusAction
        self.caution = caution
        self.backend = backend
    }
}

public struct BallastEphemeralAnswer: Equatable, Sendable {
    public let answer: String
    public let backend: BallastAIBackendUsed

    public init(answer: String, backend: BallastAIBackendUsed) {
        self.answer = answer
        self.backend = backend
    }
}

enum BallastAIService {
    public static func deterministicMorningBrief(for cockpit: BallastCockpitSnapshot) -> BallastMorningBrief {
        let headline: String
        if let rec = cockpit.recovery {
            let bandWord: String = switch rec.band {
            case .green: "Good"
            case .yellow: "Fair"
            case .red: "Low"
            }
            if let top = rec.drivers.max(by: { abs($0.impactPoints) < abs($1.impactPoints) }) {
                let driverLine = plainDriverSummary(top)
                headline = "\(rec.score)% \(bandWord) Readiness · \(driverLine)"
            } else {
                headline = "\(rec.score)% \(bandWord) Readiness · Energy Bank \(cockpit.energyBank.currentLevel)%"
            }
        } else {
            headline = "Energy Bank \(cockpit.energyBank.currentLevel)% · Sync overnight vitals to calibrate"
        }

        let target = cockpit.strain.targetRange
        let focus = String(
            format: "Target Strain %.1f–%.1f/21 (%@)",
            target.minWhoopScale, target.maxWhoopScale, target.guidance
        )

        let caution: String?
        if cockpit.healthMonitor.status != .nominal {
            caution = cockpit.healthMonitor.headline
        } else if let sleep = cockpit.sleep, sleep.sleepDebtHours >= 1.5 {
            caution = String(format: "Sleep debt at %.1fh — prioritize %.1fh tonight.", sleep.sleepDebtHours, sleep.targetNeedHours)
        } else {
            caution = nil
        }

        return BallastMorningBrief(headline: headline, focusAction: focus, caution: caution, backend: .deterministic)
    }

    private static func plainDriverSummary(_ driver: ScoreDriver) -> String {
        let label: String = switch driver.metric {
        case "hrv", "hrv_native_rmssd", "hrv_rmssd", "hrv_sdnn": "HRV"
        case "resting_heart_rate": "RHR"
        case "respiratory_rate": "RR"
        case "spo2": "SpO₂"
        case "wrist_temperature": "Temp"
        case "sleep_performance": "Sleep"
        default: driver.metric.replacingOccurrences(of: "_", with: " ").capitalized
        }
        let unit = driver.unit.trimmingCharacters(in: .whitespaces)
        func joinUnit(_ num: String) -> String {
            guard !unit.isEmpty else { return num }
            return (unit == "%" || unit == "h" || unit == "°C" || unit == "°F") ? "\(num)\(unit)" : "\(num) \(unit)"
        }
        if let base = driver.baseline, driver.value.isFinite, base.isFinite {
            let delta = driver.value - base
            if abs(delta) < 0.05 {
                return "\(label) on baseline"
            }
            let dir = delta >= 0 ? "above" : "below"
            let num = abs(delta).formatted(.number.precision(.fractionLength(0...1)))
            return "\(label) \(joinUnit(num)) \(dir) baseline"
        }
        guard driver.value.isFinite else { return label }
        let num = driver.value.formatted(.number.precision(.fractionLength(0...1)))
        return "\(label) \(joinUnit(num))"
    }

    public static func deterministicKeywordTags(from text: String) -> [JournalTagEntry] {
        let lowered = text.lowercased()
        let rules: [(keywords: [String], tag: String)] = [
            (["coffee", "espresso", "caffeine", "latte", "matcha", "preworkout"], "caffeine"),
            (["alcohol", "beer", "wine", "whiskey", "drink", "cocktail"], "alcohol"),
            (["late meal", "late dinner", "midnight snack", "ate late"], "late_meal"),
            (["sauna", "steam"], "sauna"),
            (["cold plunge", "ice bath", "cold shower"], "cold_plunge"),
            (["magnesium", "mag"], "magnesium"),
            (["creatine"], "creatine"),
            (["travel", "flight", "jet lag", "hotel"], "travel"),
            (["stress", "anxious", "overwhelmed"], "high_stress"),
            (["sore", "soreness", "doms", "tight"], "soreness"),
            (["sick", "ill", "fever", "cold", "flu"], "illness"),
            (["hydrat", "electrolyte", "water"], "hydrated"),
            (["sun", "sunlight", "morning light"], "sunlight"),
            (["nap", "napped"], "nap"),
            (["meditat", "breathwork"], "meditation")
        ]

        var matched: [JournalTagEntry] = []
        var seen = Set<String>()
        for rule in rules where rule.keywords.contains(where: { lowered.contains($0) }) {
            if !seen.contains(rule.tag) {
                seen.insert(rule.tag)
                matched.append(JournalTagEntry(tag: rule.tag, source: "keyword"))
            }
        }

        if matched.isEmpty {
            // Fall back to comma-separated manual tags if user typed raw tag names.
            let parts = text.split(separator: ",").map { JournalTagEntry.canonicalTag(String($0)) }.filter { !$0.isEmpty && $0.count <= 28 }
            for part in parts where !seen.contains(part) {
                seen.insert(part)
                matched.append(JournalTagEntry(tag: part, source: "manual"))
            }
        }
        return matched
    }
}
