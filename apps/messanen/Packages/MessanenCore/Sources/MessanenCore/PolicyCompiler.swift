// Pure-Swift policy response types, instant EN+HE direct sender-block parser, and safe
// CompiledPack builder (regex validation + starter baseline anchoring + local classifier training).
// INVARIANT: Strictly zero networking and zero FoundationModels imports (safe for all extensions).

import Foundation

public struct PolicyAgentResponse: Sendable, Equatable {
    public let reply: String
    public let proposal: PolicyProposal?

    public init(reply: String, proposal: PolicyProposal?) {
        self.reply = reply
        self.proposal = proposal
    }
}

public struct CompileSummary: Sendable, Equatable {
    public let compiledRuleCount: Int
    public let syntheticExampleCount: Int
    public let validationAccuracy: Double
    public let modelID: String
    public let totalMs: Double

    public init(
        compiledRuleCount: Int,
        syntheticExampleCount: Int,
        validationAccuracy: Double,
        modelID: String,
        totalMs: Double
    ) {
        self.compiledRuleCount = compiledRuleCount
        self.syntheticExampleCount = syntheticExampleCount
        self.validationAccuracy = validationAccuracy
        self.modelID = modelID
        self.totalMs = totalMs
    }
}

public enum DirectCommandParser {
    private static let categoryKeywords: Set<String> = [
        "all", "any", "every", "spam", "messages", "sms", "texts", "political", "politics",
        "election", "elections", "loan", "loans", "tax", "promo", "promos", "sales",
        "retail", "offers", "marketing", "ads", "crypto", "gambling", "phishing", "insurance",
        "הודעות", "ספאם", "פוליטיקה", "בחירות", "הלוואות", "מבצעים", "הנחות", "ביטוח", "החזרי", "מס",
    ]

    /// Instant zero-LLM shortcut when the user types an explicit sender-block command
    /// such as "block MoadonHot", "block +972546485701", or "חסום EhzreyMa4s".
    public static func parseBlockSenders(_ rawInput: String) -> [String]? {
        parseSenders(
            rawInput,
            prefixes: ["block sender ", "block ", "חסום שולח ", "חסום ", "תחסום "]
        )
    }

    /// Instant zero-LLM shortcut when the user types an explicit sender-rescue/allow command
    /// such as "allow Cello", "rescue MyDentist", "התר CLALIT", or "אל תחסום +972501112233".
    public static func parseAllowSenders(_ rawInput: String) -> [String]? {
        parseSenders(
            rawInput,
            prefixes: [
                "allow sender ", "allow ", "rescue sender ", "rescue ", "trust sender ", "trust ",
                "התר שולח ", "התר ", "אשר שולח ", "אשר ", "אל תחסום ",
            ]
        )
    }

    private static func parseSenders(_ rawInput: String, prefixes: [String]) -> [String]? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 120, !trimmed.contains("\n") else { return nil }

        let lowered = trimmed.lowercased()
        var remainder: String?
        for prefix in prefixes {
            if lowered.hasPrefix(prefix) {
                let idx = trimmed.index(trimmed.startIndex, offsetBy: prefix.count)
                remainder = String(trimmed[idx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        guard let rest = remainder, !rest.isEmpty else { return nil }

        let tokens = rest
            .replacingOccurrences(of: " and ", with: ",")
            .components(separatedBy: CharacterSet(charactersIn: ",;"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !tokens.isEmpty, tokens.count <= 4 else { return nil }
        for token in tokens {
            let words = token.split(whereSeparator: \.isWhitespace)
            if words.count > 1 { return nil }
            if token.count > 24 { return nil }
            if categoryKeywords.contains(token.lowercased()) { return nil }
        }
        return tokens
    }
}

public enum PackBuilder {
    public struct RuleInput: Sendable {
        public let label: String
        public let pattern: String
        public let action: FilterAction
        public let matchSenderOnly: Bool

        public init(label: String, pattern: String, action: FilterAction, matchSenderOnly: Bool = false) {
            self.label = label
            self.pattern = pattern
            self.action = action
            self.matchSenderOnly = matchSenderOnly
        }
    }

    /// Retains previously compiled custom rules from `existingPack` that are NOT already in
    /// `StarterPack.baselineRules()` so tuning a new topic never silently drops prior custom rules.
    public static func preservedCustomRules(from existingPack: CompiledPack) -> [RuleInput] {
        let baselineLabels = Set(StarterPack.baselineRules().map { $0.label.lowercased() })
        let baselinePatterns = Set(StarterPack.baselineRules().map(\.pattern))
        return existingPack.rules.compactMap { rule in
            guard !baselineLabels.contains(rule.label.lowercased()),
                  !baselinePatterns.contains(rule.pattern)
            else { return nil }
            return RuleInput(
                label: rule.label,
                pattern: rule.pattern,
                action: rule.action,
                matchSenderOnly: rule.matchSenderOnly
            )
        }
    }

    /// Validates every regex, merges tailored examples with StarterPack baseline anchors,
    /// preserves user sender overrides & feedback, and trains the local 16 KB linear classifier.
    public static func build(
        rules rawRules: [RuleInput],
        examples extraExamples: [LabeledExample],
        allowSenders: [String] = [],
        blockSenders: [String] = [],
        prompt: String,
        policyMarkdown: String? = nil,
        modelID: String,
        existingPack: CompiledPack
    ) -> CompiledPack {
        var validRules: [PatternRule] = []
        validRules.reserveCapacity(rawRules.count)
        for (i, raw) in rawRules.prefix(40).enumerated() {
            let trimmedPattern = raw.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPattern.isEmpty,
                  trimmedPattern.count <= 260,
                  (try? NSRegularExpression(pattern: trimmedPattern, options: [.caseInsensitive])) != nil,
                  raw.action == .allow || raw.action == .junk || raw.action == .promotion || raw.action == .transaction
            else { continue }
            validRules.append(
                PatternRule(
                    id: "compiled-\(i)",
                    label: String(raw.label.prefix(48)),
                    pattern: trimmedPattern,
                    action: raw.action,
                    matchSenderOnly: raw.matchSenderOnly
                )
            )
        }

        var baseExamples = StarterPack.baselineExamples()
        for ex in extraExamples.prefix(160) {
            let body = ex.body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            baseExamples.append(
                LabeledExample(
                    sender: ex.sender.trimmingCharacters(in: .whitespacesAndNewlines),
                    body: body,
                    action: ex.action == .none ? .allow : ex.action,
                    weight: ex.weight
                )
            )
        }

        var pack = CompiledPack(
            compiledAt: Date(),
            sourcePrompt: prompt,
            policyMarkdown: policyMarkdown ?? existingPack.policyMarkdown,
            modelID: modelID,
            gateMode: existingPack.gateMode,
            protectOTPs: existingPack.protectOTPs,
            junkThreshold: existingPack.junkThreshold,
            strictAllowThreshold: existingPack.strictAllowThreshold,
            userAllowedSenders: existingPack.userAllowedSenders,
            userBlockedSenders: existingPack.userBlockedSenders,
            compiledAllowSenders: Array(Set(allowSenders.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted(),
            compiledBlockSenders: Array(Set(blockSenders.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted(),
            rules: validRules,
            classifier: HashedLinearModel(),
            baseExamples: baseExamples,
            feedbackRecords: existingPack.feedbackRecords
        )
        pack.classifier = FeedbackEngine.retrainClassifier(for: pack)
        return pack
    }

    /// Removes one bullet line from `pack.effectivePolicyMarkdown` by 0-based line index,
    /// cleans up orphaned section headers, prunes matching compiled blocking rules (or exception senders),
    /// and returns the updated CompiledPack ready for instant App Group persistence.
    public static func removePolicyLine(at lineIndex: Int, from pack: CompiledPack) -> CompiledPack {
        var lines = pack.effectivePolicyMarkdown.components(separatedBy: .newlines)
        guard lineIndex >= 0 && lineIndex < lines.count else { return pack }

        let rawRemoved = lines[lineIndex].trimmingCharacters(in: .whitespaces)
        guard rawRemoved.hasPrefix("- ") || rawRemoved.hasPrefix("* ") || rawRemoved.hasPrefix("• ") else {
            return pack
        }

        // Determine whether this bullet lives under an Exceptions section.
        var inExceptions = false
        for i in 0..<lineIndex {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                let lower = trimmed.lowercased()
                inExceptions = lower.contains("exception") || lower.contains("protect") || lower.contains("allow")
            }
        }

        let removedClean = String(rawRemoved.dropFirst(2))
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        lines.remove(at: lineIndex)

        // Drop any heading that no longer has any bullet under it.
        var prunedLines: [String] = []
        var i = 0
        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                var hasBullet = false
                var j = i + 1
                while j < lines.count {
                    let next = lines[j].trimmingCharacters(in: .whitespaces)
                    if next.hasPrefix("#") { break }
                    if next.hasPrefix("- ") || next.hasPrefix("* ") || next.hasPrefix("• ") {
                        hasBullet = true
                        break
                    }
                    j += 1
                }
                if !hasBullet {
                    i += 1
                    continue
                }
            }
            prunedLines.append(lines[i])
            i += 1
        }

        // Collapse duplicate blank lines.
        let newMarkdown = prunedLines
            .joined(separator: "\n")
            .replacingOccurrences(of: "\n\n\n+", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var updated = pack
        updated.policyMarkdown = newMarkdown
        updated.compiledAt = Date()

        let removedLower = removedClean.lowercased()
        if inExceptions {
            updated.userAllowedSenders.removeAll { removedLower.contains($0.lowercased()) }
        } else {
            let tokens = Set(
                removedLower
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { $0.count >= 4 }
            )
            // Never remove built-in `.allow` safety rules (clinics/deliveries/parking/receipts).
            updated.rules.removeAll { rule in
                guard rule.action != .allow else { return false }
                let labelLower = rule.label.lowercased()
                if removedLower.contains(labelLower) { return true }
                let labelTokens = labelLower
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { $0.count >= 4 }
                return !labelTokens.isEmpty && labelTokens.allSatisfy { tok in
                    tokens.contains(where: { $0.hasPrefix(String(tok.prefix(4))) || tok.hasPrefix(String($0.prefix(4))) })
                }
            }
        }
        return updated
    }
}
