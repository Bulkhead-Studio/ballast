// Main-actor observable store coordinating CompiledPack persistence, direct sender blocking,
// ephemeral on-device Apple Intelligence tuning sessions (never persisted as stale chat history),
// and local classifier compilation.
// INVARIANT: 100% offline — zero URLSession, zero API keys, zero cloud providers.

import Foundation
import MessanenAI
import MessanenCore
import Observation
import WidgetKit

@MainActor
@Observable
final class MessanenStore {
    var pack: CompiledPack
    var storageStatus: PackStorageStatus
    /// Ephemeral tuning session messages — reset cleanly on each new tuning session.
    var tunerMessages: [PolicyChatMessage] = []
    var isThinking = false
    var isDistilling = false
    var statusMessage: String?
    var errorMessage: String?

    init() {
        var loaded = SharedPackStore.loadReadOnly(appGroupID: AppConfig.appGroupID)
        if loaded.classifier.validationAccuracy == 0 && !loaded.baseExamples.isEmpty {
            loaded.classifier = FeedbackEngine.retrainClassifier(for: loaded)
        }
        self.pack = loaded
        self.storageStatus = SharedPackStore.storageStatus(appGroupID: AppConfig.appGroupID)
        do {
            try SharedPackStore.save(loaded, appGroupID: AppConfig.appGroupID)
            self.storageStatus = SharedPackStore.storageStatus(appGroupID: AppConfig.appGroupID)
        } catch {
            self.errorMessage = "Could not save filter pack: \(error.localizedDescription)"
        }
    }

    var isAppleIntelligenceReady: Bool {
        AppleIntelligenceBridge.isAvailable
    }

    var cvAccuracyPercent: Int {
        Int((pack.classifier.validationAccuracy * 100.0).rounded())
    }

    var packSizeKB: Int {
        if storageStatus.fileExists, storageStatus.byteCount > 0 {
            return max(1, (storageStatus.byteCount + 512) / 1024)
        }
        guard let data = try? JSONEncoder().encode(pack) else { return 0 }
        return max(1, (data.count + 512) / 1024)
    }

    var flaggedSpamRecords: [FeedbackRecord] {
        pack.feedbackRecords.filter { $0.desiredAction == .junk }
    }

    // MARK: - Pack Sync & Evaluation

    func reloadFromAppGroup() {
        let result = SharedPackStore.loadReadOnlyWithSource(appGroupID: AppConfig.appGroupID)
        let currentStatus = SharedPackStore.storageStatus(appGroupID: AppConfig.appGroupID)
        if result.source == .starterDefault && !currentStatus.fileExists {
            // Self-heal if an earlier startup write missed (e.g. launched while locked).
            do {
                try SharedPackStore.save(pack, appGroupID: AppConfig.appGroupID)
                errorMessage = nil
            } catch {
                errorMessage = "Could not save filter pack: \(error.localizedDescription)"
            }
        } else {
            pack = result.pack
        }
        storageStatus = SharedPackStore.storageStatus(appGroupID: AppConfig.appGroupID)
    }

    func refreshStorageStatus() {
        storageStatus = SharedPackStore.storageStatus(appGroupID: AppConfig.appGroupID)
    }

    func syncPackNow() {
        persistPack(status: "Synced filter pack")
    }

    func evaluate(_ message: SMSMessage) -> FilterDecision {
        FilterEvaluator(pack: pack).evaluate(message)
    }

    // MARK: - Direct Shield & Sender Controls (Zero Network)

    func setGateMode(_ mode: GateMode) {
        pack.gateMode = mode
        persistPack(status: mode == .strictVault ? "Strict Vault enabled" : "Standard shield active")
        ControlCenter.shared.reloadControls(ofKind: "MessanenVaultControl")
    }

    func setProtectOTPs(_ enabled: Bool) {
        pack.protectOTPs = enabled
        persistPack(status: enabled ? "OTP rescue on" : "OTP rescue off")
    }

    func blockSender(_ rawSender: String) {
        let cleaned = rawSender.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        pack = FeedbackEngine.blockSender(cleaned, in: pack)
        persistPack(status: "Blocked \(cleaned)")
    }

    func unblockSender(_ sender: String) {
        pack = FeedbackEngine.unblockSender(sender, in: pack)
        persistPack(status: "Unblocked \(sender)")
    }

    func allowSender(_ rawSender: String) {
        let cleaned = rawSender.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        pack = FeedbackEngine.allowSender(cleaned, in: pack)
        persistPack(status: "Trusted \(cleaned)")
    }

    func removeAllowedSender(_ sender: String) {
        pack = FeedbackEngine.removeAllowedSender(sender, in: pack)
        persistPack(status: "Removed exception")
    }

    func recordFeedback(sender: String, body: String, desiredAction: FilterAction, pinSender: Bool) {
        let record = FeedbackRecord(
            sender: sender,
            body: body,
            desiredAction: desiredAction,
            pinSender: pinSender
        )
        pack = FeedbackEngine.applyFeedback(record, to: pack)
        persistPack(status: desiredAction == .junk ? "Flagged as Spam" : "Rescued to Inbox")
    }

    func removeFeedback(id: UUID) {
        pack = FeedbackEngine.removeFeedback(id: id, from: pack)
        persistPack(status: "Removed flagged item")
    }

    func flagPastedSMS(_ rawClipboard: String) {
        guard let parsed = SharedPackStore.parseClipboardSMS(rawClipboard) else {
            errorMessage = "Nothing looks like an SMS on your clipboard."
            return
        }
        let shouldPin = !parsed.sender.isEmpty
        recordFeedback(sender: parsed.sender, body: parsed.body, desiredAction: .junk, pinSender: shouldPin)
    }

    func removePolicyLine(at lineIndex: Int) {
        pack = PackBuilder.removePolicyLine(at: lineIndex, from: pack)
        persistPack(status: "Removed policy rule")
    }

    func resetToStarterPack() {
        let fresh = StarterPack.makeDefault(gateMode: pack.gateMode)
        pack = fresh
        persistPack(status: "Reset starter shield")
    }

    // MARK: - Ephemeral On-Device Apple Intelligence Tuner

    func startFreshTunerSession() {
        errorMessage = nil
        let spamCount = flaggedSpamRecords.count
        let blockedSenders = pack.userBlockedSenders

        let greeting: String
        if !isAppleIntelligenceReady {
            greeting = "Apple Intelligence isn't enabled on this iPhone yet — you can still type `block Sender` here or use **Blocked Senders** and **Test SMS** 100% offline."
        } else if spamCount > 0 {
            let sampleSenders = Array(Set(flaggedSpamRecords.map(\.sender).filter { !$0.isEmpty })).sorted().prefix(3)
            let sampleText = sampleSenders.isEmpty ? "" : " (\(sampleSenders.map { "`\($0)`" }.joined(separator: ", ")))"
            greeting = "I see **\(spamCount)** flagged spam item\(spamCount == 1 ? "" : "s")\(sampleText). Tap **Tune from flagged** below, or tell me what else to block."
        } else if !blockedSenders.isEmpty {
            greeting = "You have **\(blockedSenders.count)** blocked sender\(blockedSenders.count == 1 ? "" : "s") on top of your active policy. What else is getting through?"
        } else {
            greeting = "What kind of spam bothers you most? Describe a category or name a sender to block."
        }

        tunerMessages = [PolicyChatMessage(role: .assistant, text: greeting)]
    }

    func sendTunerMessage(_ rawText: String) async {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isThinking, !isDistilling else { return }

        errorMessage = nil
        tunerMessages.append(PolicyChatMessage(role: .user, text: text))

        // Instant zero-LLM sender-block / sender-allow fast paths.
        if let directSenders = DirectCommandParser.parseBlockSenders(text) {
            for sender in directSenders {
                pack = FeedbackEngine.blockSender(sender, in: pack)
            }
            persistPack(status: "Blocked \(directSenders.joined(separator: ", "))")
            let formatted = directSenders.map { "**\($0)**" }.joined(separator: ", ")
            tunerMessages.append(
                PolicyChatMessage(
                    role: .assistant,
                    text: "Blocked \(formatted) immediately — all future SMS from them go silently to Spam."
                )
            )
            return
        }

        if let allowedSenders = DirectCommandParser.parseAllowSenders(text) {
            for sender in allowedSenders {
                pack = FeedbackEngine.allowSender(sender, in: pack)
            }
            persistPack(status: "Trusted \(allowedSenders.joined(separator: ", "))")
            let formatted = allowedSenders.map { "**\($0)**" }.joined(separator: ", ")
            tunerMessages.append(
                PolicyChatMessage(
                    role: .assistant,
                    text: "Trusted \(formatted) immediately — all future SMS from them stay in your Inbox."
                )
            )
            return
        }

        let isHebrewInput = text.unicodeScalars.contains { (0x0590...0x05FF).contains($0.value) }
        guard isAppleIntelligenceReady || isHebrewInput else {
            tunerMessages.append(
                PolicyChatMessage(
                    role: .assistant,
                    text: "Enable **Apple Intelligence** in iOS Settings for English AI tuning, or type `block Sender`, `allow Sender`, or Hebrew rules directly offline."
                )
            )
            return
        }

        isThinking = true
        let snapshotHistory = tunerMessages
        let snapshotPack = pack

        do {
            let response = try await AppleIntelligenceBridge.respond(
                history: snapshotHistory,
                pack: snapshotPack
            )
            tunerMessages.append(
                PolicyChatMessage(
                    role: .assistant,
                    text: response.reply,
                    proposal: response.proposal
                )
            )
        } catch {
            errorMessage = error.localizedDescription
        }
        isThinking = false
    }

    @discardableResult
    func applyProposal(messageID: UUID) async -> Bool {
        guard let idx = tunerMessages.firstIndex(where: { $0.id == messageID }),
              let proposal = tunerMessages[idx].proposal,
              !proposal.applied,
              !isDistilling
        else { return false }

        isDistilling = true
        errorMessage = nil
        statusMessage = isAppleIntelligenceReady
            ? "Updating offline shield · Apple Intelligence"
            : "Updating offline bilingual shield"

        var updatedPack = pack
        for sender in proposal.addBlockSenders {
            updatedPack = FeedbackEngine.blockSender(sender, in: updatedPack)
        }
        for sender in proposal.addAllowSenders {
            updatedPack = FeedbackEngine.allowSender(sender, in: updatedPack)
        }

        do {
            let (compiled, summary) = try await AppleIntelligenceBridge.compilePack(
                prompt: proposal.compilerPrompt,
                policyMarkdown: proposal.policyMarkdown.isEmpty ? updatedPack.policyMarkdown : proposal.policyMarkdown,
                existingPack: updatedPack
            )
            pack = compiled
            try SharedPackStore.save(compiled, appGroupID: AppConfig.appGroupID)
            storageStatus = SharedPackStore.storageStatus(appGroupID: AppConfig.appGroupID)
            tunerMessages[idx].proposal?.applied = true
            statusMessage = String(
                format: "Shield updated · %d rules · %.1fs",
                summary.compiledRuleCount,
                summary.totalMs / 1000.0
            )
            isDistilling = false
            return true
        } catch {
            errorMessage = error.localizedDescription
            storageStatus = SharedPackStore.storageStatus(appGroupID: AppConfig.appGroupID)
            statusMessage = nil
            isDistilling = false
            return false
        }
    }

    private func persistPack(status: String) {
        do {
            try SharedPackStore.save(pack, appGroupID: AppConfig.appGroupID)
            storageStatus = SharedPackStore.storageStatus(appGroupID: AppConfig.appGroupID)
            statusMessage = status
            errorMessage = nil
        } catch {
            storageStatus = SharedPackStore.storageStatus(appGroupID: AppConfig.appGroupID)
            errorMessage = error.localizedDescription
        }
    }
}
