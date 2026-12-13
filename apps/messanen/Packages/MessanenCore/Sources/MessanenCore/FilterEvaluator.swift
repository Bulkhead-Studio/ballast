// Hot-path deterministic SMS/RCS filter evaluator and instant local feedback re-trainer.
// Designed for ILMessageFilterExtension: <2 ms execution, zero network, zero writes, fail-open.

import Foundation

public struct FilterEvaluator: Sendable {
    public let pack: CompiledPack

    private struct CompiledRule: Sendable {
        let rule: PatternRule
        let regex: NSRegularExpression
    }

    private let userAllowedSet: Set<String>
    private let userBlockedSet: Set<String>
    private let compiledAllowSet: Set<String>
    private let compiledBlockSet: Set<String>
    private let compiledRules: [CompiledRule]

    public init(pack: CompiledPack) {
        self.pack = pack
        self.userAllowedSet = Set(pack.userAllowedSenders.map(TextNormalizer.normalizeSender).filter { !$0.isEmpty })
        self.userBlockedSet = Set(pack.userBlockedSenders.map(TextNormalizer.normalizeSender).filter { !$0.isEmpty })
        self.compiledAllowSet = Set(pack.compiledAllowSenders.map(TextNormalizer.normalizeSender).filter { !$0.isEmpty })
        self.compiledBlockSet = Set(pack.compiledBlockSenders.map(TextNormalizer.normalizeSender).filter { !$0.isEmpty })

        var validRules: [CompiledRule] = []
        validRules.reserveCapacity(pack.rules.count)
        for r in pack.rules {
            if let regex = try? NSRegularExpression(pattern: r.pattern, options: [.caseInsensitive]) {
                validRules.append(CompiledRule(rule: r, regex: regex))
            }
        }
        self.compiledRules = validRules
    }

    public func evaluate(_ message: SMSMessage) -> FilterDecision {
        let start = CFAbsoluteTimeGetCurrent()
        func finish(
            _ action: FilterAction,
            sub: FilterSubAction = .none,
            prob: Double,
            reason: String,
            category: FilterReasonCategory,
            ruleID: String? = nil
        ) -> FilterDecision {
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return FilterDecision(
                action: action,
                subAction: sub,
                spamProbability: prob,
                reason: reason,
                reasonCategory: category,
                matchedRuleID: ruleID,
                latencyMs: elapsedMs
            )
        }

        let signals = TextNormalizer.extractSignals(for: message)
        if signals.normalizedBody.isEmpty && signals.normalizedSender.isEmpty {
            return finish(.allow, prob: 0.0, reason: "Empty payload (fail-open)", category: .emptyPayload)
        }

        // 1. User explicit sender overrides ALWAYS win (instant 1-tap learning).
        if userBlockedSet.contains(signals.normalizedSender) || userBlockedSet.contains(signals.deLeetedSender) {
            return finish(.junk, prob: 0.99, reason: "Blocked sender: \(message.sender)", category: .userBlockedSender)
        }
        if userAllowedSet.contains(signals.normalizedSender) || userAllowedSet.contains(signals.deLeetedSender) {
            return finish(.allow, prob: 0.01, reason: "Trusted sender: \(message.sender)", category: .userAllowedSender)
        }

        // 2. Deterministic OTP / 2FA safety floor (never bury login codes in Spam).
        if pack.protectOTPs && signals.hasOTPCode {
            return finish(.allow, prob: 0.02, reason: "2FA / OTP safety lock", category: .otpRescue)
        }

        // 3. Compiled exact sender allow/block lists.
        if compiledBlockSet.contains(signals.normalizedSender) || compiledBlockSet.contains(signals.deLeetedSender) {
            return finish(.junk, prob: 0.96, reason: "Compiled spam sender: \(message.sender)", category: .compiledBlockedSender)
        }
        if compiledAllowSet.contains(signals.normalizedSender) || compiledAllowSet.contains(signals.deLeetedSender) {
            return finish(.allow, prob: 0.04, reason: "Compiled trusted sender: \(message.sender)", category: .compiledAllowedSender)
        }

        // 4. Compiled high-precision pattern rules (allow rules checked first to prevent false positives).
        if let allowHit = firstMatchingRule(in: signals, filter: { $0.action == .allow || $0.action == .transaction }) {
            let act: FilterAction = allowHit.action == .transaction ? .allow : allowHit.action
            return finish(act, sub: allowHit.subAction, prob: 0.08, reason: "Rule: \(allowHit.label)", category: .ruleAllow, ruleID: allowHit.id)
        }
        if let junkHit = firstMatchingRule(in: signals, filter: { $0.action == .junk || $0.action == .promotion }) {
            // Route promotional spam straight to .junk so iOS sends zero notifications.
            return finish(.junk, sub: junkHit.subAction, prob: 0.93, reason: "Rule: \(junkHit.label)", category: .ruleJunk, ruleID: junkHit.id)
        }

        // 5. Pure-Swift distilled char+word n-gram linear classifier.
        let prob = pack.classifier.predictSpamProbability(signals: signals)
        switch pack.gateMode {
        case .standard:
            if prob >= pack.junkThreshold {
                return finish(.junk, prob: prob, reason: String(format: "Classifier spam (%.0f%%)", prob * 100), category: .classifierJunk)
            }
            return finish(.allow, prob: prob, reason: String(format: "Classifier legit (%.0f%% spam)", prob * 100), category: .classifierAllow)

        case .strictVault:
            // Strict Vault holds EVERY unknown SMS in Spam (0 notification) unless explicitly
            // trusted/OTP/allow-rule (stages 1-4) or strongly approved with a transactional signal.
            if signals.hasTransactionalCue && prob <= pack.strictAllowThreshold {
                return finish(.allow, prob: prob, reason: String(format: "Vault approved (%.0f%% spam)", prob * 100), category: .vaultAllow)
            }
            return finish(.junk, prob: prob, reason: String(format: "Vault gated (%.0f%% spam)", prob * 100), category: .vaultJunk)
        }
    }

    private func firstMatchingRule(
        in signals: MessageSignals,
        filter predicate: (PatternRule) -> Bool
    ) -> PatternRule? {
        let senderTarget = "\(signals.normalizedSender) \(signals.deLeetedSender)"
        let combinedTarget = "\(senderTarget) \(signals.normalizedBody) \(signals.deLeetedBody)"
        let senderNS = senderTarget as NSString
        let combinedNS = combinedTarget as NSString
        let senderRange = NSRange(location: 0, length: senderNS.length)
        let combinedRange = NSRange(location: 0, length: combinedNS.length)

        for entry in compiledRules where predicate(entry.rule) {
            if entry.rule.matchSenderOnly {
                if entry.regex.firstMatch(in: senderTarget, range: senderRange) != nil {
                    return entry.rule
                }
            } else {
                if entry.regex.firstMatch(in: combinedTarget, range: combinedRange) != nil {
                    return entry.rule
                }
            }
        }
        return nil
    }
}

/// Applies user corrections (from Test & Teach sheet or 1-tap Shortcuts/AppIntents) and retrains
/// the pure-Swift linear model immediately on device in <50 ms with zero network calls.
public enum FeedbackEngine {
    public static let userCorrectionWeight: Float = 6.0

    public static func applyFeedback(
        _ feedback: FeedbackRecord,
        to pack: CompiledPack
    ) -> CompiledPack {
        var updated = pack
        let normSender = TextNormalizer.normalizeSender(feedback.sender)

        // Update sender overrides when requested and sender is present.
        if feedback.pinSender && !normSender.isEmpty {
            updated.userAllowedSenders.removeAll { TextNormalizer.normalizeSender($0) == normSender }
            updated.userBlockedSenders.removeAll { TextNormalizer.normalizeSender($0) == normSender }
            if feedback.desiredAction == .junk {
                updated.userBlockedSenders.append(feedback.sender.trimmingCharacters(in: .whitespacesAndNewlines))
            } else {
                updated.userAllowedSenders.append(feedback.sender.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }

        // Deduplicate identical (sender, body) feedback records, keeping newest verdict.
        let normBody = TextNormalizer.clean(feedback.body)
        updated.feedbackRecords.removeAll {
            TextNormalizer.normalizeSender($0.sender) == normSender && TextNormalizer.clean($0.body) == normBody
        }
        updated.feedbackRecords.append(feedback)
        if updated.feedbackRecords.count > 250 {
            updated.feedbackRecords.removeFirst(updated.feedbackRecords.count - 250)
        }

        updated.classifier = retrainClassifier(for: updated)
        updated.compiledAt = Date()
        return updated
    }

    public static func blockSender(_ rawSender: String, in pack: CompiledPack) -> CompiledPack {
        let trimmed = rawSender.trimmingCharacters(in: .whitespacesAndNewlines)
        let norm = TextNormalizer.normalizeSender(trimmed)
        guard !norm.isEmpty else { return pack }
        var updated = pack
        updated.userAllowedSenders.removeAll { TextNormalizer.normalizeSender($0) == norm }
        updated.userBlockedSenders.removeAll { TextNormalizer.normalizeSender($0) == norm }
        updated.userBlockedSenders.append(trimmed)
        updated.compiledAt = Date()
        return updated
    }

    public static func unblockSender(_ rawSender: String, in pack: CompiledPack) -> CompiledPack {
        let norm = TextNormalizer.normalizeSender(rawSender)
        guard !norm.isEmpty else { return pack }
        var updated = pack
        updated.userBlockedSenders.removeAll { TextNormalizer.normalizeSender($0) == norm }
        updated.compiledBlockSenders.removeAll { TextNormalizer.normalizeSender($0) == norm }
        updated.compiledAt = Date()
        return updated
    }

    public static func allowSender(_ rawSender: String, in pack: CompiledPack) -> CompiledPack {
        let trimmed = rawSender.trimmingCharacters(in: .whitespacesAndNewlines)
        let norm = TextNormalizer.normalizeSender(trimmed)
        guard !norm.isEmpty else { return pack }
        var updated = pack
        updated.userBlockedSenders.removeAll { TextNormalizer.normalizeSender($0) == norm }
        updated.compiledBlockSenders.removeAll { TextNormalizer.normalizeSender($0) == norm }
        updated.userAllowedSenders.removeAll { TextNormalizer.normalizeSender($0) == norm }
        updated.userAllowedSenders.append(trimmed)
        updated.compiledAt = Date()
        return updated
    }

    public static func removeAllowedSender(_ rawSender: String, in pack: CompiledPack) -> CompiledPack {
        let norm = TextNormalizer.normalizeSender(rawSender)
        guard !norm.isEmpty else { return pack }
        var updated = pack
        updated.userAllowedSenders.removeAll { TextNormalizer.normalizeSender($0) == norm }
        updated.compiledAt = Date()
        return updated
    }

    public static func removeFeedback(id: UUID, from pack: CompiledPack) -> CompiledPack {
        var updated = pack
        if let removed = updated.feedbackRecords.first(where: { $0.id == id }) {
            let normSender = TextNormalizer.normalizeSender(removed.sender)
            if removed.pinSender && !normSender.isEmpty {
                updated.userAllowedSenders.removeAll { TextNormalizer.normalizeSender($0) == normSender }
                updated.userBlockedSenders.removeAll { TextNormalizer.normalizeSender($0) == normSender }
            }
        }
        updated.feedbackRecords.removeAll { $0.id == id }
        updated.classifier = retrainClassifier(for: updated)
        updated.compiledAt = Date()
        return updated
    }

    public static func retrainClassifier(for pack: CompiledPack) -> HashedLinearModel {
        var combined = pack.baseExamples
        combined.reserveCapacity(pack.baseExamples.count + pack.feedbackRecords.count)
        for fb in pack.feedbackRecords {
            combined.append(
                LabeledExample(
                    sender: fb.sender,
                    body: fb.body,
                    action: fb.desiredAction,
                    weight: userCorrectionWeight
                )
            )
        }
        return HashedLinearTrainer.train(examples: combined)
    }
}
