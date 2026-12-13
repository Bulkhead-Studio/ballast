// BallastIntents — Native Apple OS Agentic Rail (Siri, Shortcuts, Spotlight, Action Button).
// INVARIANT: Every intent invokes the exact same BallastCommandRouter used by SwiftUI & ballast-mcp;
// runs strictly offline & silent in background (openAppWhenRun = false) with zero network requirements.
// WHY: Gives users always-on, zero-Mac voice/Shortcut control over every Ballast metric, journal tag, and scope.

import AppIntents
import Foundation
import BulkheadCore
import BulkheadHealth

enum BallastSharedRouterFactory {
    static func makeDefaultRouter() -> BallastCommandRouter {
        let bundleID = Bundle.main.bundleIdentifier ?? "studio.bulkhead.dev.ballast"
        let ubiquityID = "iCloud.\(bundleID)"
        let resolved = CoordinatedContainerFileStore.resolveDefaultContainerURL(
            ubiquityContainerIdentifier: ubiquityID
        )
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let localHealthCache = resolved.isICloudBacked
            ? appSupport.appendingPathComponent("BallastHealthCache", isDirectory: true)
            : nil
        let store = CoordinatedContainerFileStore(rootURL: resolved.url, healthCacheURL: localHealthCache)
        return BallastCommandRouter(store: store)
    }
}

enum BallastScopeAppEnum: String, AppEnum {
    case journal
    case strength
    case ballastMCP
    case privateWebhooks
    case healthspan

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Ballast Scope")
    static let caseDisplayRepresentations: [BallastScopeAppEnum: DisplayRepresentation] = [
        .journal: "Journal & Impact Matrix",
        .strength: "Strength Trainer",
        .ballastMCP: "Ballast MCP Bridge",
        .privateWebhooks: "Private Webhooks",
        .healthspan: "Healthspan Trajectory"
    ]
}

// MARK: - 1. Read Cockpit Readiness

struct GetBallastReadinessIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Ballast Readiness"
    static let description = IntentDescription("Read today's Recovery, Strain, Sleep, Energy Bank, and Health Monitor status from Ballast.")
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let summary = Self.execute(router: BallastSharedRouterFactory.makeDefaultRouter())
        return .result(value: summary, dialog: IntentDialog(stringLiteral: summary))
    }

    static func execute(router: BallastCommandRouter, day: String? = nil) -> String {
        guard let config = try? router.getConfig(), config.features?.recovery != false else { return "Recovery is off." }
        guard let cockpit = try? router.cockpitSnapshot(day: day) else {
            return "Ballast has no synced Apple Health data yet. Open Ballast to sync."
        }
        var parts: [String] = []
        if let rec = cockpit.recovery {
            parts.append("Recovery \(rec.score)% (\(rec.band.rawValue))")
        }
        parts.append(String(format: "Strain %.1f/21", cockpit.strain.whoopScale))
        if let sleep = cockpit.sleep {
            parts.append(String(format: "Sleep %.1fh (%d%%)", sleep.totalHours, sleep.score))
        }
        parts.append("Energy Bank \(cockpit.energyBank.currentLevel)%")
        if cockpit.healthMonitor.status != .nominal {
            parts.append("Monitor: \(cockpit.healthMonitor.headline)")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 2. Explain Recovery Drivers

struct ExplainBallastRecoveryIntent: AppIntent {
    static let title: LocalizedStringResource = "Explain Ballast Recovery"
    static let description = IntentDescription("List the exact biometric drivers behind today's Ballast Recovery score.")
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let text = Self.execute(router: BallastSharedRouterFactory.makeDefaultRouter())
        return .result(value: text, dialog: IntentDialog(stringLiteral: text))
    }

    static func execute(router: BallastCommandRouter, day: String? = nil) -> String {
        guard let config = try? router.getConfig(), config.features?.recovery != false else { return "Recovery is off." }
        guard let exp = try? router.explainRecovery(day: day) else {
            return "Unable to compute recovery explanation yet."
        }
        let drivers = exp.drivers.prefix(3).map(\.summary).joined(separator: "; ")
        if drivers.isEmpty {
            return exp.headline
        }
        return "\(exp.headline). Drivers: \(drivers)."
    }
}

// MARK: - 3. Log Journal Tags Offline

struct LogBallastJournalIntent: AppIntent {
    static let title: LocalizedStringResource = "Log Journal in Ballast"
    static let description = IntentDescription("Log daily lifestyle tags (e.g. caffeine, sauna, alcohol, magnesium) into Ballast Journal offline.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Tags or Description")
    var tagsText: String

    @Parameter(title: "Note")
    var note: String?

    init() {}

    init(tagsText: String, note: String? = nil) {
        self.tagsText = tagsText
        self.note = note
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let dialog = Self.execute(
            tagsText: tagsText,
            note: note,
            router: BallastSharedRouterFactory.makeDefaultRouter()
        )
        return .result(dialog: IntentDialog(stringLiteral: dialog))
    }

    static func execute(
        tagsText: String,
        note: String? = nil,
        day: String? = nil,
        router: BallastCommandRouter
    ) -> String {
        guard let config = try? router.getConfig(), config.features?.recovery != false, config.scopes.journal else { return "Journal is off." }
        let extracted = BallastAIService.deterministicKeywordTags(from: tagsText)
        guard !extracted.isEmpty else {
            return "Specify at least one habit tag (for example: caffeine, sauna, magnesium)."
        }
        do {
            let saved = try router.logJournalEntry(
                day: day,
                tags: extracted,
                note: note ?? tagsText,
                mergeExisting: true
            )
            let list = saved.tags.map(\.tag).joined(separator: ", ")
            return "Logged \(extracted.count) journal tag(s) in Ballast (\(list))."
        } catch {
            return "Failed to save journal entry: \(error.localizedDescription)"
        }
    }
}

// MARK: - 4. Toggle Any Ballast Scope

struct ToggleBallastScopeIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Ballast Scope"
    static let description = IntentDescription("Enable or disable an opt-in Ballast scope from Siri or Shortcuts.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Scope")
    var scope: BallastScopeAppEnum

    @Parameter(title: "Enabled")
    var enabled: Bool

    init() {}

    init(scope: BallastScopeAppEnum, enabled: Bool) {
        self.scope = scope
        self.enabled = enabled
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let dialog = Self.execute(
            scope: scope,
            enabled: enabled,
            router: BallastSharedRouterFactory.makeDefaultRouter()
        )
        return .result(dialog: IntentDialog(stringLiteral: dialog))
    }

    static func execute(
        scope: BallastScopeAppEnum,
        enabled: Bool,
        router: BallastCommandRouter
    ) -> String {
        var patch = BallastConfigPatch()
        switch scope {
        case .journal: patch.journalScope = enabled
        case .strength: patch.strengthScope = enabled
        case .ballastMCP:
            guard !enabled else { return "Enable external agents in Ballast Settings." }
            patch.ballastMCPScope = false
        case .privateWebhooks:
            guard !enabled else { return "Enable webhooks in Ballast Settings." }
            patch.privateWebhooksScope = false
        case .healthspan: patch.healthspanScope = enabled
        }
        do {
            let updated = try router.updateConfig(patch)
            if !(updated.scopes.ballastMCP && updated.scopes.macHealthBridge) {
                try? router.store.purgeMirroredHealthCache()
            }
            let stateWord = enabled ? "Enabled" : "Disabled"
            return "\(stateWord) \(scope.rawValue) in Ballast."
        } catch {
            return "Could not update Ballast scope: \(error.localizedDescription)"
        }
    }
}

// MARK: - 5. Set Nightly Sleep Goal

struct SetBallastSleepGoalIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Ballast Sleep Goal"
    static let description = IntentDescription("Update your nightly sleep target hours in Ballast.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Hours", inclusiveRange: (4.0, 12.0))
    var hours: Double

    init() {}

    init(hours: Double) {
        self.hours = hours
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let dialog = Self.execute(hours: hours, router: BallastSharedRouterFactory.makeDefaultRouter())
        return .result(dialog: IntentDialog(stringLiteral: dialog))
    }

    static func execute(hours: Double, router: BallastCommandRouter) -> String {
        guard let config = try? router.getConfig(), config.features?.recovery != false else { return "Recovery is off." }
        do {
            let updated = try router.updateConfig(BallastConfigPatch(sleepGoalHours: hours))
            return String(format: "Set Ballast sleep goal to %.1f hours.", updated.sleepGoalHours)
        } catch {
            return "Could not update sleep goal: \(error.localizedDescription)"
        }
    }
}

// MARK: - App Shortcuts Donation

struct BallastAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LogNutritionMealIntent(),
                    phrases: ["Log a meal in \(.applicationName)", "Log points in \(.applicationName)"],
                    shortTitle: "Log Meal", systemImageName: "fork.knife")
        AppShortcut(
            intent: GetBallastReadinessIntent(),
            phrases: [
                "Check my readiness in \(.applicationName)",
                "How is my recovery in \(.applicationName)"
            ],
            shortTitle: "Readiness",
            systemImageName: "gauge.with.dots.needle.67percent"
        )
        AppShortcut(
            intent: ExplainBallastRecoveryIntent(),
            phrases: [
                "Explain my recovery in \(.applicationName)",
                "Why is my recovery what it is in \(.applicationName)"
            ],
            shortTitle: "Explain Recovery",
            systemImageName: "waveform.path.ecg"
        )
        AppShortcut(
            intent: LogBallastJournalIntent(),
            phrases: [
                "Log journal in \(.applicationName)",
                "Add a habit in \(.applicationName)"
            ],
            shortTitle: "Log Journal",
            systemImageName: "book.closed.fill"
        )
    }
}
