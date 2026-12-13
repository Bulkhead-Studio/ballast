// Core domain models for Messanen SMS/RCS classification, rules, feedback, and compiled packs.
// Pure Swift value types shared between the main app, AppIntents, CLI, and ILMessageFilterExtension.

import Foundation

public enum FilterAction: String, Codable, Sendable, CaseIterable {
    case allow
    case junk
    case promotion
    case transaction
    case none
}

public enum FilterSubAction: String, Codable, Sendable, CaseIterable {
    case none
    case transactionalOthers
    case transactionalFinance
    case transactionalOrders
    case transactionalReminders
    case transactionalHealth
    case transactionalCarrier
    case promotionalOthers
    case promotionalOffers
    case promotionalCoupons
}

public enum GateMode: String, Codable, Sendable, CaseIterable {
    /// Default-to-Allow: only route to Spam/Promo/Transaction when classified above threshold.
    case standard
    /// Default-to-Spam: hold every unknown SMS in Spam (zero notification) unless explicitly approved.
    case strictVault
}

public struct SMSMessage: Codable, Sendable, Equatable {
    public var sender: String
    public var body: String
    public var receiverISOCountryCode: String?

    public init(sender: String, body: String, receiverISOCountryCode: String? = nil) {
        self.sender = sender
        self.body = body
        self.receiverISOCountryCode = receiverISOCountryCode
    }
}

public enum FilterReasonCategory: String, Codable, Sendable, Equatable {
    case emptyPayload = "empty_payload"
    case userBlockedSender = "user_blocked_sender"
    case userAllowedSender = "user_allowed_sender"
    case otpRescue = "otp_rescue"
    case compiledBlockedSender = "compiled_blocked_sender"
    case compiledAllowedSender = "compiled_allowed_sender"
    case ruleAllow = "rule_allow"
    case ruleJunk = "rule_junk"
    case classifierJunk = "classifier_junk"
    case classifierAllow = "classifier_allow"
    case vaultAllow = "vault_allow"
    case vaultJunk = "vault_junk"
}

public struct FilterDecision: Sendable, Equatable {
    public var action: FilterAction
    public var subAction: FilterSubAction
    public var spamProbability: Double
    public var reason: String
    public var reasonCategory: FilterReasonCategory
    public var matchedRuleID: String?
    public var latencyMs: Double

    public init(
        action: FilterAction,
        subAction: FilterSubAction = .none,
        spamProbability: Double,
        reason: String,
        reasonCategory: FilterReasonCategory = .classifierAllow,
        matchedRuleID: String? = nil,
        latencyMs: Double = 0
    ) {
        self.action = action
        self.subAction = subAction
        self.spamProbability = spamProbability
        self.reason = reason
        self.reasonCategory = reasonCategory
        self.matchedRuleID = matchedRuleID
        self.latencyMs = latencyMs
    }

    /// Privacy-safe diagnostic summary for `os.Logger` (`.public`).
    /// INVARIANT: Never embeds sender IDs, phone numbers, SMS body text, or raw `reason` strings.
    public var privacySafeLogSummary: String {
        let safeRuleID = Self.sanitizeRuleID(matchedRuleID)
        let scorePercent = Int((spamProbability * 100.0).rounded())
        let latency = String(format: "%.2f", latencyMs)
        return "action=\(action.rawValue) sub=\(subAction.rawValue) category=\(reasonCategory.rawValue) rule=\(safeRuleID) score=\(scorePercent)% latencyMs=\(latency)"
    }

    private static func sanitizeRuleID(_ rawID: String?) -> String {
        guard let rawID, !rawID.isEmpty, rawID.count <= 32 else { return "-" }
        var hasLetter = false
        for scalar in rawID.unicodeScalars {
            let v = scalar.value
            let isLetter = (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
            let isDigit = (v >= 0x30 && v <= 0x39)
            let isPunct = (scalar == "-" || scalar == "_")
            if isLetter { hasLetter = true }
            if !isLetter && !isDigit && !isPunct { return "-" }
        }
        return hasLetter ? rawID : "-"
    }
}

public struct PatternRule: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var label: String
    public var pattern: String
    public var action: FilterAction
    public var subAction: FilterSubAction
    public var matchSenderOnly: Bool

    public init(
        id: String = UUID().uuidString,
        label: String,
        pattern: String,
        action: FilterAction,
        subAction: FilterSubAction = .none,
        matchSenderOnly: Bool = false
    ) {
        self.id = id
        self.label = label
        self.pattern = pattern
        self.action = action
        self.subAction = subAction
        self.matchSenderOnly = matchSenderOnly
    }
}

public struct LabeledExample: Codable, Sendable, Equatable {
    public var sender: String
    public var body: String
    public var action: FilterAction
    public var subAction: FilterSubAction
    public var weight: Float

    public init(
        sender: String,
        body: String,
        action: FilterAction,
        subAction: FilterSubAction = .none,
        weight: Float = 1.0
    ) {
        self.sender = sender
        self.body = body
        self.action = action
        self.subAction = subAction
        self.weight = weight
    }
}

public struct FeedbackRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var createdAt: Date
    public var sender: String
    public var body: String
    public var desiredAction: FilterAction
    public var pinSender: Bool

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        sender: String,
        body: String,
        desiredAction: FilterAction,
        pinSender: Bool
    ) {
        self.id = id
        self.createdAt = createdAt
        self.sender = sender
        self.body = body
        self.desiredAction = desiredAction
        self.pinSender = pinSender
    }
}

public struct PolicyProposal: Codable, Sendable, Equatable {
    public var summary: String
    public var policyMarkdown: String
    public var compilerPrompt: String
    public var addBlockSenders: [String]
    public var addAllowSenders: [String]
    public var applied: Bool

    public init(
        summary: String,
        policyMarkdown: String,
        compilerPrompt: String,
        addBlockSenders: [String] = [],
        addAllowSenders: [String] = [],
        applied: Bool = false
    ) {
        self.summary = summary
        self.policyMarkdown = policyMarkdown
        self.compilerPrompt = compilerPrompt
        self.addBlockSenders = addBlockSenders
        self.addAllowSenders = addAllowSenders
        self.applied = applied
    }
}

public struct PolicyChatMessage: Identifiable, Codable, Sendable, Equatable {
    public enum Role: String, Codable, Sendable {
        case assistant
        case user
    }

    public var id: UUID
    public var role: Role
    public var text: String
    public var createdAt: Date
    public var proposal: PolicyProposal?

    public init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        createdAt: Date = Date(),
        proposal: PolicyProposal? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.proposal = proposal
    }
}

/// Compact, pure-Swift artifact written by the main app and read read-only by ILMessageFilterExtension.
public struct CompiledPack: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var compiledAt: Date
    public var sourcePrompt: String
    public var policyMarkdown: String?
    public var modelID: String
    public var gateMode: GateMode
    public var protectOTPs: Bool
    public var junkThreshold: Double
    public var strictAllowThreshold: Double

    /// User-pinned exact/normalized sender overrides (highest precedence).
    public var userAllowedSenders: [String]
    public var userBlockedSenders: [String]

    /// Compiled high-precision sender lists & regex rules.
    public var compiledAllowSenders: [String]
    public var compiledBlockSenders: [String]
    public var rules: [PatternRule]

    /// Distilled hashed n-gram logistic classifier (~16 KB weights).
    public var classifier: HashedLinearModel

    /// Retained synthetic examples so local 1-tap feedback retrains cleanly without a network call.
    public var baseExamples: [LabeledExample]
    public var feedbackRecords: [FeedbackRecord]

    public var effectivePolicyMarkdown: String {
        let trimmed = policyMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            return StarterPack.defaultPolicyMarkdown
        }
        if modelID == "starter-bilingual-v1" && trimmed.contains("\"החזרי מס\"") {
            return StarterPack.defaultPolicyMarkdown
        }
        return trimmed
    }

    public init(
        schemaVersion: Int = CompiledPack.currentSchemaVersion,
        compiledAt: Date = Date(),
        sourcePrompt: String,
        policyMarkdown: String? = nil,
        modelID: String,
        gateMode: GateMode = .standard,
        protectOTPs: Bool = true,
        junkThreshold: Double = 0.62,
        strictAllowThreshold: Double = 0.35,
        userAllowedSenders: [String] = [],
        userBlockedSenders: [String] = [],
        compiledAllowSenders: [String] = [],
        compiledBlockSenders: [String] = [],
        rules: [PatternRule] = [],
        classifier: HashedLinearModel,
        baseExamples: [LabeledExample] = [],
        feedbackRecords: [FeedbackRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.compiledAt = compiledAt
        self.sourcePrompt = sourcePrompt
        self.policyMarkdown = policyMarkdown
        self.modelID = modelID
        self.gateMode = gateMode
        self.protectOTPs = protectOTPs
        self.junkThreshold = junkThreshold
        self.strictAllowThreshold = strictAllowThreshold
        self.userAllowedSenders = userAllowedSenders
        self.userBlockedSenders = userBlockedSenders
        self.compiledAllowSenders = compiledAllowSenders
        self.compiledBlockSenders = compiledBlockSenders
        self.rules = rules
        self.classifier = classifier
        self.baseExamples = baseExamples
        self.feedbackRecords = feedbackRecords
    }
}
