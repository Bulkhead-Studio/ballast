// BallastSettingsView — Feature selection, assistant permissions, automation and Health access.
// INVARIANT: Only explicit settings changes can enable a provider or an outbound data route.
// WHY: Permissions belong with their corresponding feature, including single-feature setups.

import SwiftUI
import BulkheadUI
import BulkheadHealth

struct BallastSettingsView: View {
    @Bindable var state: BallastAppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        FeatureSelection(state: state, onboarding: false) { _ in dismiss() }
                    } label: { Label("Features", systemImage: "slider.horizontal.3") }
                    if state.features.recovery {
                        Toggle("Journal", isOn: Binding(get: { state.config.scopes.journal },
                            set: { v in Task { await state.updateConfig(.init(journalScope: v)) } }))
                        Toggle("Healthspan", isOn: Binding(get: { state.config.scopes.healthspan },
                            set: { v in Task { await state.updateConfig(.init(healthspanScope: v)) } }))
                    }
                }
                IntelligenceSettings(state: state)
                if state.features.training || state.config.aiEnabled {
                    Section {
                        NavigationLink {
                            BridgeSettingsView(state: state)
                        } label: {
                            Label("Automations and diagnostics", systemImage: "bolt.horizontal.circle")
                        }
                    }
                }
                if state.features.recovery {
                    Section {
                        Toggle("Body Measurements", isOn: Binding(
                            get: { state.config.bodyOutlierDiscovery },
                            set: { enabled in Task { await state.updateConfig(.init(bodyOutlierDiscovery: enabled)) } }
                        ))
                        Toggle("Overnight Vitals", isOn: Binding(
                            get: { state.config.vitalsOutlierDiscovery },
                            set: { enabled in Task { await state.updateConfig(.init(vitalsOutlierDiscovery: enabled)) } }
                        ))
                    } header: {
                        Text("Outlier Discovery")
                    } footer: {
                        Text("Smooth unusual weigh-ins or keep short-lived changes out of your Recovery baseline. Today’s readings and alerts stay visible.")
                    }

                    Section("Calibration") {
                        Stepper(
                            value: Binding(
                                get: { state.config.sleepGoalHours },
                                set: { v in Task { await state.updateConfig(BallastConfigPatch(sleepGoalHours: v)) } }
                            ),
                            in: 5.0...10.5,
                            step: 0.25
                        ) {
                            LabeledContent("Sleep Goal", value: String(format: "%.2f h", state.config.sleepGoalHours))
                        }

                        Stepper(
                            value: Binding(
                                get: { state.config.maxHeartRateBPM ?? 190 },
                                set: { v in Task { await state.updateConfig(BallastConfigPatch(maxHeartRateBPM: v)) } }
                            ),
                            in: 140...220,
                            step: 1
                        ) {
                            LabeledContent("Max Heart Rate", value: "\(Int((state.config.maxHeartRateBPM ?? 190).rounded())) bpm")
                        }
                    }
                }
                if state.features.usesHealthSummary {
                    Section {
                        Button("Reconnect Apple Health", systemImage: "heart.fill") {
                            Task { await state.syncNow(requestAccess: true) }
                        }
                        .disabled(state.isSyncing)
                        Button("Rebuild Health Cache", systemImage: "arrow.triangle.2.circlepath") {
                            Task { await state.rebuildHealthCache() }
                        }
                        .disabled(state.isSyncing)
                        if state.features.recovery {
                            Button("Share Medications", systemImage: "pills.fill") {
                                Task { await state.authorizeMedicationsContext() }
                            }
                        }
                    } header: {
                        Text("Apple Health")
                    } footer: {
                        Text("Apple Health is the source of truth. Rebuilding refreshes this iPhone’s local cache without touching your programmes, sets or notes.")
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

}

private struct IntelligenceSettings: View {
    let state: BallastAppState
    @State private var disconnectMessage: String?
    var body: some View {
        Section {
            Toggle("AI", isOn: Binding(get: { state.config.aiEnabled }, set: { on in
                Task { await state.updateConfig(.init(ballastMCPScope: false, aiMode: on ? .chatGPT : .off)) }
            })).accessibilityIdentifier("ai.master")
            if state.config.aiEnabled {
                Picker("In-app assistant", selection: Binding(
                    get: { state.config.aiMode }, set: { mode in Task { await state.updateConfig(.init(aiMode: mode)) } }
                )) {
                    ForEach(BallastAIMode.allCases, id: \.self) { mode in Text(mode.displayName).tag(mode) }
                }
                if state.inAppAgentEnabled && (state.config.aiMode != .chatGPT || state.chatGPT.isConfigured) {
                    NavigationLink("Assistant permissions") {
                        AgentEditor(state: state, grant: state.training.agentGrants?[AgentGrant.builtInID], builtIn: true)
                    }
                    Button("Ask Ballast", systemImage: "bubble.left") { state.sheet = .brief }
                }
                Toggle("External agents", isOn: Binding(
                    get: { state.externalAgentsEnabled },
                    set: { v in Task { await state.updateConfig(.init(ballastMCPScope: v)) } }
                )).accessibilityIdentifier("ai.external")
                if state.externalAgentsEnabled {
                    NavigationLink("Agents") { AgentAccessView(state: state) }
                    if state.features.training { NavigationLink("Change Status Access") { ChangeStatusAccessView(state: state) } }
                    if state.features.usesHealthSummary {
                        Toggle("Mirror Health to Mac", isOn: Binding(
                            get: { state.config.scopes.macHealthBridge },
                            set: { v in Task { await state.updateConfig(.init(macHealthBridgeScope: v)) } }
                        ))
                    }
                }
                if state.features.strength {
                    Toggle("Share Strength Log & Gyms", isOn: Binding(
                        get: { state.config.scopes.strength },
                        set: { v in Task { await state.updateConfig(.init(strengthScope: v)) } }
                    ))
                }
            }
        } footer: {
            if state.config.aiEnabled {
                Text("Turn off AI to stop the assistant and external agents. Apple Health stays on this iPhone unless Mirror Health to Mac is turned on for a paired Mac agent. Turning access off removes mirrored Health snapshots from iCloud.")
            } else {
                Text("All coaching and agent tools are off. Manual logging and calculations still work.")
            }
        }
        if state.config.aiMode == .chatGPT {
            ChatGPTSettingsSection(client: state.chatGPT)
        } else if state.chatGPT.isSignedIn || disconnectMessage != nil {
            Section {
                if state.chatGPT.isSignedIn {
                    Button("Disconnect ChatGPT", role: .destructive) {
                        disconnectMessage = nil
                        Task {
                            do { try await state.chatGPT.disconnect() }
                            catch is CancellationError { return }
                            catch { disconnectMessage = error.localizedDescription }
                        }
                    }
                }
                if let disconnectMessage {
                    Text(disconnectMessage).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct BridgeSettingsView: View {
    @Bindable var state: BallastAppState
    @State private var secretInput = ""

    var body: some View {
        Form {
            if state.features.training {
                Section {
                    Toggle("Send a webhook", isOn: Binding(
                        get: { state.config.scopes.privateWebhooks },
                        set: { v in Task { await state.updateConfig(.init(privateWebhooksScope: v)) } }
                    ))
                    if state.inAppAgentEnabled {
                        Toggle("Review my programme", isOn: Binding(get: { state.reviewSince != nil },
                            set: { enabled in Task { await state.setReviewEnabled(enabled) } }))
                            .disabled(!state.canReview)
                        if let review = state.lastReview { Text(review.answer).font(.subheadline) }
                    }
                } header: { Text("After a workout") } footer: {
                    Text("Choose a private receiver to trigger a workflow after each completed lift or run.")
                    if state.inAppAgentEnabled {
                        if state.config.aiMode == .chatGPT && !state.chatGPT.isSignedIn {
                            Text("Connect ChatGPT or choose an available provider to review workouts.")
                        } else {
                            Text(state.canReview ? "When Ballast is active, the assistant can review the session. It cannot edit the programme." : "Allow the assistant to read training to enable reviews.")
                        }
                    }
                }
            }
            if state.config.scopes.privateWebhooks && state.features.training {
                Section("Private webhook") {
                    Picker("Event", selection: $state.finishesOnly) {
                        Text("Workout finished").tag(true)
                        Text("Full Health deltas").tag(false)
                    }
                    Text(state.finishesOnly ? "Sends only the workout identifiers, type and time." : "Shares workout records and daily Health summaries with this endpoint.")
                        .font(.footnote).foregroundStyle(.secondary)
                    SecureField("Private HTTPS webhook URL", text: $state.webhookURLText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    Picker("Authentication", selection: $state.webhookAuthMode) {
                        ForEach(WebhookAuthMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    Toggle("Delivery enabled", isOn: $state.webhookEnabled)
                        .onChange(of: state.webhookEnabled) { _, enabled in
                            if !enabled { Task { await state.saveWebhookSettings() } }
                        }
                    if let sent = state.lastFinish {
                        LabeledContent("Last delivery", value: sent.formatted(date: .abbreviated, time: .shortened))
                    }
                    Button("Save Endpoint") {
                        Task { await state.saveWebhookSettings() }
                    }
                    .buttonStyle(.glass)

                    HStack {
                        Label(
                            state.hasStoredWebhookSecret ? "Secret Stored in Keychain" : "No Secret Stored",
                            systemImage: state.hasStoredWebhookSecret ? "key.fill" : "key"
                        )
                        .foregroundStyle(state.hasStoredWebhookSecret ? BulkheadPalette.gaugeEmerald : .secondary)
                        Spacer()
                        if state.hasStoredWebhookSecret {
                            Button("Clear", role: .destructive) {
                                Task { await state.clearWebhookSecret() }
                            }
                            .font(.caption)
                        }
                    }

                    SecureField("Paste Bearer / HMAC secret", text: $secretInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button("Store in Keychain") {
                        let value = secretInput
                        secretInput = ""
                        Task { await state.saveWebhookSecret(value) }
                    }
                    .disabled(secretInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    GlassEffectContainer(spacing: 10) {
                        HStack {
                            Button {
                                Task { await state.sendWebhookPing() }
                            } label: {
                                Label(state.isPinging ? "Pinging..." : "Test Ping", systemImage: "paperplane.fill")
                            }
                            .buttonStyle(.glassProminent)
                            .disabled(state.isPinging || state.webhookURLText.isEmpty)

                            Spacer()

                            if state.pendingWebhookCount > 0 {
                                Button("Flush (\(state.pendingWebhookCount))") {
                                    Task { await state.flushWebhookQueue() }
                                }
                                .buttonStyle(.glass)
                            }
                        }
                    }

                    if let pingMsg = state.lastPingMessage {
                        Label(
                            pingMsg,
                            systemImage: state.lastPingSucceeded == true ? "checkmark.circle.fill" : "xmark.octagon.fill"
                        )
                        .foregroundStyle(state.lastPingSucceeded == true ? BulkheadPalette.gaugeEmerald : .red)
                        .font(.caption.monospaced())
                    }
                }
            }

            Section("Diagnostics") {
                LabeledContent("Container") {
                    Text(state.isICloudContainer ? "Private iCloud" : "Local Fallback")
                        .foregroundStyle(state.isICloudContainer ? BulkheadPalette.gaugeEmerald : .secondary)
                }
                if state.externalAgentsEnabled {
                    LabeledContent("CloudKit Push", value: state.cloudKitResult.state.rawValue)
                }
                if state.features.running {
                    LabeledContent("Watch Access", value: state.watchAuthState.rawValue)
                    LabeledContent("On Apple Watch", value: "\(state.scheduledWatchPlans.count)")
                }

                if state.features.usesHealthSummary, let lastSync = state.syncStatus.lastSuccessAt {
                    LabeledContent("Last sync", value: lastSync.formatted(date: .abbreviated, time: .shortened))
                }
                if let status = state.statusMessage {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Automations")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ChangeStatusAccessView: View {
    let state: BallastAppState
    @State private var agent = ""
    @State private var confirming = false
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        let active = state.training.statusExpirations()
        Form {
            Section {
                TextField("Agent ID", text: $agent)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Allow for 24 Hours") { confirming = true }
                    .disabled(!TrainingCalendar.validAgentID(agent) || active[agent] != nil ||
                              state.training.agentGrants?[agent] != nil || !state.ownsCalendar || !state.config.scopes.ballastMCP)
                    .confirmationDialog("Allow \(agent) to check its own changes?", isPresented: $confirming,
                                        titleVisibility: .visible) {
                        Button("Allow Status Checks") { change(agent, allowed: true) }
                    } message: {
                        Text("For 24 hours, this agent can check whether its existing changes are queued, accepted, revised or rejected. This gives it no editing rights.")
                    }
            } header: {
                Text("Private Ballast MCP")
            } footer: {
                if !state.ownsCalendar {
                    Text("Manage access on the iPhone that owns your training calendar.")
                } else if !state.config.scopes.ballastMCP {
                    Text("Ballast MCP is off. Turning it back on restores unexpired access.")
                } else if !state.isICloudContainer {
                    Text("Saved only on this device. Connect private iCloud to sync with your Mac.")
                } else if state.training.agentGrants?[agent] != nil {
                    Text("Manage this agent’s permissions in Agents.")
                } else {
                    Text("Enter the exact agent ID configured on your Mac. Use 1–64 letters, digits, dots, underscores or hyphens.")
                }
            }
            if !active.isEmpty {
                Section {
                    ForEach(active.keys.sorted(), id: \.self) { id in
                        if let end = active[id] {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(id)
                                    Text("Until \(end.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Revoke", role: .destructive) { change(id, allowed: false) }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Revoke \(id)")
                                    .disabled(!state.ownsCalendar)
                            }
                        }
                    }
                } header: {
                    Text("Allowed agents")
                } footer: {
                    Text("Revocation takes effect when your Mac syncs. For immediate removal, delete the agent’s credential file on your Mac.")
                }
            }
            if let failure { Text(failure).foregroundStyle(.red) }
        }
        .disabled(saving)
        .navigationTitle("Change Status Access")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func change(_ id: String, allowed: Bool) {
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            do {
                try await state.changeStatusAccess(for: id, allowed: allowed)
                if allowed { agent = "" }
            } catch {
                failure = "Could not update access. Check the managing iPhone and try again."
            }
        }
    }
}
