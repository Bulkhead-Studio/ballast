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
            if let top = rec.drivers.max(by: { abs($0.impactPoints) < abs($1.impactPoints) }) {
                headline = "\(rec.score)% \(rec.band.rawValue.capitalized) Readiness · \(top.summary)"
            } else {
                headline = "\(rec.score)% \(rec.band.rawValue.capitalized) Readiness · Energy Bank \(cockpit.energyBank.currentLevel)%"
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
