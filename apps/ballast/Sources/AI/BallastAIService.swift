// BallastAIService — Bounded, zero-harness Apple FoundationModels bridge (iOS 27 PCC + on-device fallback).
// INVARIANT: Zero custom agent loop, zero persistent chat memory, zero RAG DB, zero vendor API keys;
// respects BallastConfig.aiMode (.off / .onDeviceOnly / .applePrivateCloudCompute) and degrades gracefully
// to deterministic math/keyword extraction when offline, ineligible, or PCC daily quota is exhausted.
// WHY: Delivers fast morning briefs, NL journal tag parsing, and ephemeral tool-backed Q&A without Bevel's harness overhead.

import Foundation
import BulkheadHealth
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum BallastAIBackendUsed: String, Equatable, Sendable {
    case applePrivateCloudCompute = "Apple PCC"
    case onDevice = "On-Device"
    case deterministic = "Deterministic"
}

public struct BallastAIAvailabilityReport: Equatable, Sendable {
    public let onDeviceAvailable: Bool
    public let pccAvailable: Bool
    public let pccQuotaLimitReached: Bool
    public let detail: String

    public init(
        onDeviceAvailable: Bool,
        pccAvailable: Bool,
        pccQuotaLimitReached: Bool,
        detail: String
    ) {
        self.onDeviceAvailable = onDeviceAvailable
        self.pccAvailable = pccAvailable
        self.pccQuotaLimitReached = pccQuotaLimitReached
        self.detail = detail
    }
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

public struct BallastParsedJournalTags: Equatable, Sendable {
    public let tags: [JournalTagEntry]
    public let note: String?
    public let backend: BallastAIBackendUsed

    public init(tags: [JournalTagEntry], note: String? = nil, backend: BallastAIBackendUsed) {
        self.tags = tags
        self.note = note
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

// MARK: - Constrained Decoding Schemas & FoundationModels Tools

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, *)
@Generable(description: "Concise 3-part morning physiological briefing grounded strictly in Ballast scores.")
private struct GeneratedMorningBrief {
    @Guide(description: "One crisp 6-to-12 word readiness headline citing the score or primary driver.")
    var headline: String

    @Guide(description: "One actionable training or recovery sentence matching the strain target range.")
    var focusAction: String

    @Guide(description: "Optional brief caution if Health Monitor is watch/alert or sleep debt is high; empty string if nominal.")
    var caution: String
}

@available(iOS 26.0, macOS 26.0, *)
@Generable(description: "Normalized Ballast journal lifestyle tags extracted from a short user note.")
private struct GeneratedJournalTagBatch {
    @Guide(description: "Lowercase snake_case lifestyle tags such as caffeine, alcohol, late_meal, sauna, cold_plunge, magnesium, travel, high_stress, soreness, illness, hydrated, sunlight.")
    var tags: [String]
}

@available(iOS 26.0, macOS 26.0, *)
@Generable(description: "Optional calendar day filter for Ballast tool calls.")
private struct DayQueryArguments {
    @Guide(description: "Optional YYYY-MM-DD day string; leave empty for latest synced day.")
    var date: String
}

@available(iOS 26.0, macOS 26.0, *)
@Generable(description: "Lookback day window for Ballast trends or journal impacts.")
private struct WindowQueryArguments {
    @Guide(description: "Lookback window in days (7 to 90).", .range(7...90))
    var days: Int
}

@available(iOS 26.0, macOS 26.0, *)
private struct GetCockpitTool: Tool {
    let name = "get_cockpit_snapshot"
    let description = "Fetch Ballast's Recovery, Sleep, Strain, Energy Bank, Stress, and Health Monitor scores for a day."
    let router: BallastCommandRouter

    func call(arguments: DayQueryArguments) async throws -> String {
        let day = arguments.date.trimmingCharacters(in: .whitespacesAndNewlines)
        let snapshot = try router.cockpitSnapshot(day: day.isEmpty ? nil : day)
        let data = try BulkheadHealthCodec.makeEncoder().encode(snapshot)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

@available(iOS 26.0, macOS 26.0, *)
private struct ExplainRecoveryTool: Tool {
    let name = "explain_recovery"
    let description = "Fetch the exact mathematical score drivers (nocturnal HRV, RHR, sleep, vitals vs 60d baseline) for Recovery."
    let router: BallastCommandRouter

    func call(arguments: DayQueryArguments) async throws -> String {
        let day = arguments.date.trimmingCharacters(in: .whitespacesAndNewlines)
        let explanation = try router.explainRecovery(day: day.isEmpty ? nil : day)
        let data = try BulkheadHealthCodec.makeEncoder().encode(explanation)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

@available(iOS 26.0, macOS 26.0, *)
private struct GetTrendsTool: Tool {
    let name = "get_trends"
    let description = "Fetch multi-day Recovery, Strain, Sleep, HRV, RHR trends and Healthspan velocity."
    let router: BallastCommandRouter

    func call(arguments: WindowQueryArguments) async throws -> String {
        let trends = try router.trends(days: arguments.days)
        let data = try BulkheadHealthCodec.makeEncoder().encode(trends)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

@available(iOS 26.0, macOS 26.0, *)
private struct GetJournalImpactsTool: Tool {
    let name = "get_journal_impacts"
    let description = "Fetch paired next-day Recovery, Sleep, and HRV impact deltas for logged Journal habits."
    let router: BallastCommandRouter

    func call(arguments: WindowQueryArguments) async throws -> String {
        let impacts = try router.journalImpacts(days: arguments.days)
        let data = try BulkheadHealthCodec.makeEncoder().encode(impacts)
        return String(data: data, encoding: .utf8) ?? "[]"
    }
}
#endif

// MARK: - Service Implementation

public struct BallastAIService: Sendable {
    public init() {}

    /// Inspects live Apple Intelligence on-device & iOS 27 Private Cloud Compute availability and quota.
    public static func availabilityReport() -> BallastAIAvailabilityReport {
        #if canImport(FoundationModels)
        let onDeviceOK: Bool = {
            if case .available = SystemLanguageModel.default.availability { return true }
            return false
        }()

        var pccOK = false
        var pccQuotaHit = false
        if #available(iOS 27.0, macOS 27.0, *) {
            let pcc = PrivateCloudComputeLanguageModel()
            pccOK = pcc.isAvailable
            pccQuotaHit = pcc.quotaUsage.isLimitReached
        }

        let detail: String
        if pccOK && !pccQuotaHit {
            detail = "Apple PCC & on-device ready"
        } else if pccOK && pccQuotaHit {
            detail = onDeviceOK ? "PCC daily quota reached — on-device active" : "PCC daily quota reached"
        } else if onDeviceOK {
            detail = "On-device Apple Intelligence ready"
        } else {
            detail = "Apple Intelligence unavailable — deterministic engine active"
        }

        return BallastAIAvailabilityReport(
            onDeviceAvailable: onDeviceOK,
            pccAvailable: pccOK,
            pccQuotaLimitReached: pccQuotaHit,
            detail: detail
        )
        #else
        return BallastAIAvailabilityReport(
            onDeviceAvailable: false,
            pccAvailable: false,
            pccQuotaLimitReached: false,
            detail: "FoundationModels unavailable on this platform"
        )
        #endif
    }

    // MARK: - 1. Single-Turn Morning Brief

    public func generateMorningBrief(
        cockpit: BallastCockpitSnapshot,
        mode: BallastAIMode
    ) async -> BallastMorningBrief {
        let fallback = Self.deterministicMorningBrief(for: cockpit)
        guard mode != .off else { return fallback }

        #if canImport(FoundationModels)
        let promptText = Self.briefPromptPayload(for: cockpit)
        let instructions = """
        You are Ballast's concise physiology briefer. Summarize ONLY the provided deterministic metrics.
        Never invent numbers, never give medical diagnoses, and keep each field ultra-short and direct.
        """

        if mode == .applePrivateCloudCompute, #available(iOS 27.0, macOS 27.0, *) {
            let pcc = PrivateCloudComputeLanguageModel()
            if pcc.isAvailable && !pcc.quotaUsage.isLimitReached {
                do {
                    let session = LanguageModelSession(model: pcc, instructions: Instructions(instructions))
                    let resp = try await session.respond(to: Prompt(promptText), generating: GeneratedMorningBrief.self)
                    let c = resp.content
                    return BallastMorningBrief(
                        headline: c.headline.trimmingCharacters(in: .whitespacesAndNewlines),
                        focusAction: c.focusAction.trimmingCharacters(in: .whitespacesAndNewlines),
                        caution: c.caution.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : c.caution.trimmingCharacters(in: .whitespacesAndNewlines),
                        backend: .applePrivateCloudCompute
                    )
                } catch {
                    // Fall through cleanly to on-device or deterministic summary.
                }
            }
        }

        if case .available = SystemLanguageModel.default.availability {
            do {
                let session = LanguageModelSession(model: .default, instructions: Instructions(instructions))
                let resp = try await session.respond(to: Prompt(promptText), generating: GeneratedMorningBrief.self)
                let c = resp.content
                return BallastMorningBrief(
                    headline: c.headline.trimmingCharacters(in: .whitespacesAndNewlines),
                    focusAction: c.focusAction.trimmingCharacters(in: .whitespacesAndNewlines),
                    caution: c.caution.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : c.caution.trimmingCharacters(in: .whitespacesAndNewlines),
                    backend: .onDevice
                )
            } catch {
                return fallback
            }
        }
        #endif

        return fallback
    }

    // MARK: - 2. Single-Turn Natural-Language Journal Tag Parser

    public func parseJournalTags(
        from input: String,
        mode: BallastAIMode
    ) async -> BallastParsedJournalTags {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return BallastParsedJournalTags(tags: [], note: nil, backend: .deterministic)
        }

        let deterministic = Self.deterministicKeywordTags(from: trimmed)
        guard mode != .off else {
            return BallastParsedJournalTags(tags: deterministic, note: trimmed, backend: .deterministic)
        }

        #if canImport(FoundationModels)
        let instructions = """
        Extract normalized lowercase snake_case lifestyle habit tags from a short health journal line.
        Prefer canonical tags: caffeine, alcohol, late_meal, sauna, cold_plunge, magnesium, travel, high_stress, soreness, illness, hydrated, sunlight, creatine, meditation, nap.
        Return 1 to 6 concise tags only.
        """

        func normalize(_ raw: [String], source: String) -> [JournalTagEntry] {
            var seen = Set<String>()
            var out: [JournalTagEntry] = []
            for item in raw {
                let canonical = JournalTagEntry.canonicalTag(item)
                guard !canonical.isEmpty, canonical.count <= 32, !seen.contains(canonical) else { continue }
                seen.insert(canonical)
                out.append(JournalTagEntry(tag: canonical, source: source))
            }
            return out
        }

        if mode == .applePrivateCloudCompute, #available(iOS 27.0, macOS 27.0, *) {
            let pcc = PrivateCloudComputeLanguageModel()
            if pcc.isAvailable && !pcc.quotaUsage.isLimitReached {
                if let resp = try? await LanguageModelSession(model: pcc, instructions: Instructions(instructions))
                    .respond(to: Prompt(trimmed), generating: GeneratedJournalTagBatch.self) {
                    let parsed = normalize(resp.content.tags, source: "ai_pcc")
                    if !parsed.isEmpty {
                        return BallastParsedJournalTags(tags: parsed, note: trimmed, backend: .applePrivateCloudCompute)
                    }
                }
            }
        }

        if case .available = SystemLanguageModel.default.availability {
            if let resp = try? await LanguageModelSession(model: .default, instructions: Instructions(instructions))
                .respond(to: Prompt(trimmed), generating: GeneratedJournalTagBatch.self) {
                let parsed = normalize(resp.content.tags, source: "ai_local")
                if !parsed.isEmpty {
                    return BallastParsedJournalTags(tags: parsed, note: trimmed, backend: .onDevice)
                }
            }
        }
        #endif

        return BallastParsedJournalTags(tags: deterministic, note: trimmed, backend: .deterministic)
    }

    // MARK: - 3. Ephemeral Single-Turn Tool-Backed Q&A (Zero Persistent Memory)

    public func askBoundedQuestion(
        _ question: String,
        router: BallastCommandRouter,
        mode: BallastAIMode
    ) async -> BallastEphemeralAnswer {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return BallastEphemeralAnswer(answer: "Ask a question about today's recovery, sleep, strain, or habits.", backend: .deterministic)
        }

        let deterministicFallback = Self.deterministicAnswer(for: router)
        guard mode != .off else {
            return BallastEphemeralAnswer(answer: deterministicFallback, backend: .deterministic)
        }

        #if canImport(FoundationModels)
        let tools: [any Tool] = [
            GetCockpitTool(router: router),
            ExplainRecoveryTool(router: router),
            GetTrendsTool(router: router),
            GetJournalImpactsTool(router: router)
        ]
        let instructions = """
        You are Ballast's bounded ephemeral telemetry assistant.
        Call the provided tools to read exact Apple Health recovery, sleep, strain, trend, and journal impact data.
        Answer in 2 to 4 concise, direct sentences citing exact numbers. Never diagnose medical conditions.
        For deep multi-month coaching with full personal context, remind the user they can connect their own agent via Telegraph MCP.
        """

        if mode == .applePrivateCloudCompute, #available(iOS 27.0, macOS 27.0, *) {
            let pcc = PrivateCloudComputeLanguageModel()
            if pcc.isAvailable && !pcc.quotaUsage.isLimitReached {
                if let resp = try? await LanguageModelSession(model: pcc, tools: tools, instructions: Instructions(instructions))
                    .respond(to: Prompt(trimmed)) {
                    return BallastEphemeralAnswer(answer: resp.content, backend: .applePrivateCloudCompute)
                }
            }
        }

        if case .available = SystemLanguageModel.default.availability {
            if let resp = try? await LanguageModelSession(model: .default, tools: tools, instructions: Instructions(instructions))
                .respond(to: Prompt(trimmed)) {
                return BallastEphemeralAnswer(answer: resp.content, backend: .onDevice)
            }
        }
        #endif

        return BallastEphemeralAnswer(answer: deterministicFallback, backend: .deterministic)
    }

    // MARK: - Deterministic Fallbacks (Always Auditable, Zero Model Required)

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

    private static func deterministicAnswer(for router: BallastCommandRouter) -> String {
        guard let explanation = try? router.explainRecovery() else {
            return "No synced Apple Health data yet. Sync from Today to load your 60-day baseline."
        }
        let driverLines = explanation.drivers.prefix(3).map(\.summary).joined(separator: "; ")
        if driverLines.isEmpty {
            return "\(explanation.headline). \(explanation.healthMonitor.headline)."
        }
        return "\(explanation.headline). Key drivers: \(driverLines). Health Monitor: \(explanation.healthMonitor.headline)."
    }

    private static func briefPromptPayload(for cockpit: BallastCockpitSnapshot) -> String {
        var lines: [String] = ["Day: \(cockpit.day)"]
        if let rec = cockpit.recovery {
            lines.append("Recovery: \(rec.score)% (\(rec.band.rawValue)), confidence: \(rec.confidence.rawValue)")
            for d in rec.drivers {
                lines.append("Driver \(d.metric): \(d.summary)")
            }
        }
        if let sleep = cockpit.sleep {
            lines.append(String(format: "Sleep: %d%% (%.1fh vs %.1fh need, debt %.1fh)", sleep.score, sleep.totalHours, sleep.targetNeedHours, sleep.sleepDebtHours))
        }
        lines.append(String(format: "Strain: %.1f/21 (target %.1f-%.1f/21)", cockpit.strain.whoopScale, cockpit.strain.targetRange.minWhoopScale, cockpit.strain.targetRange.maxWhoopScale))
        lines.append("Energy Bank: \(cockpit.energyBank.currentLevel)% (\(cockpit.energyBank.stateLabel))")
        lines.append("Health Monitor: \(cockpit.healthMonitor.status.rawValue) — \(cockpit.healthMonitor.headline)")
        return lines.joined(separator: "\n")
    }
}
