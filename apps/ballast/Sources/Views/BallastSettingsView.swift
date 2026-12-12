// BallastSettingsView — Synced scopes, bounded Apple AI mode, physiology calibration, sibling vessels,
// Telegraph MCP / Webhooks, and Apple Health bridge diagnostics.
// INVARIANT: Secrets stay write-only in KeychainStore; config mutations persist to iCloud config/ballast-config.json
// through BallastCommandRouter so SwiftUI, AppIntents, and telegraph-mcp stay 100% in sync.
// WHY: Gives users and their personal agents complete control over every Ballast scope and setting.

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
                    Toggle("Journal", isOn: Binding(
                        get: { state.config.scopes.journal },
                        set: { v in Task { await state.updateConfig(BallastConfigPatch(journalScope: v)) } }
                    ))
                    Toggle("Healthspan", isOn: Binding(
                        get: { state.config.scopes.healthspan },
                        set: { v in Task { await state.updateConfig(BallastConfigPatch(healthspanScope: v)) } }
                    ))
                    Button("Show Welcome Guide", systemImage: "hand.wave") { state.sheet = .welcome }
                } header: {
                    Text("Features")
                }

                Section {
                    Picker("Mode", selection: Binding(
                        get: { state.config.aiMode },
                        set: { mode in Task { await state.updateConfig(BallastConfigPatch(aiMode: mode)) } }
                    )) {
                        ForEach(BallastAIMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    LabeledContent("Availability") {
                        Text(state.aiAvailability.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                } header: {
                    Text("Apple Intelligence")
                } footer: {
                    Text("Optional for briefs, questions and habit logging. Ballast keeps no chat history.")
                }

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

                Section("Connected Apps") {
                    Button("Reconnect Apple Health", systemImage: "heart.fill") {
                        Task { await state.syncNow(requestAccess: true) }
                    }
                    .disabled(state.isSyncing)
                    Button("Share Medications", systemImage: "pills.fill") {
                        Task { await state.authorizeMedicationsContext() }
                    }
                    sibling("Tare", icon: "scalemass.fill", installed: state.isTareInstalled)
                    sibling("Gram", icon: "fork.knife", installed: state.isGramInstalled)
                    NavigationLink {
                        BridgeSettingsView(state: state)
                    } label: {
                        Label("Agent Bridge & Diagnostics", systemImage: "gearshape.2")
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

    private func sibling(_ name: String, icon: String, installed: Bool) -> some View {
        LabeledContent {
            if installed {
                Button("Open") { state.openSiblingVessel(name.lowercased()) }
            } else {
                Text("Via Apple Health")
            }
        } label: {
            Label(name, systemImage: icon)
        }
    }
}

private struct BridgeSettingsView: View {
    @Bindable var state: BallastAppState
    @State private var secretInput = ""

    var body: some View {
        Form {
            Section {
                Toggle("Telegraph MCP Bridge", isOn: Binding(
                    get: { state.config.scopes.telegraphMCP },
                    set: { v in Task { await state.updateConfig(BallastConfigPatch(telegraphMCPScope: v)) } }
                ))
                Toggle("Share Strength Log & Gyms", isOn: Binding(
                    get: { state.config.scopes.strength },
                    set: { v in Task { await state.updateConfig(BallastConfigPatch(strengthScope: v)) } }
                ))
                .disabled(!state.config.scopes.telegraphMCP)
                Toggle("Private Delta Webhooks", isOn: Binding(
                    get: { state.config.scopes.privateWebhooks },
                    set: { v in Task { await state.updateConfig(BallastConfigPatch(privateWebhooksScope: v)) } }
                ))
                Toggle("MCP Nutrition Logging", isOn: Binding(
                    get: { state.config.scopes.rawMacroMCPWrite },
                    set: { v in Task { await state.updateConfig(BallastConfigPatch(rawMacroMCPWriteScope: v)) } }
                ))
                if state.config.scopes.rawMacroMCPWrite && state.isGramInstalled {
                    Toggle("Allow Alongside Gram (Caution)", isOn: Binding(
                        get: { state.config.allowRawMacroWriteAlongsideGram },
                        set: { v in Task { await state.updateConfig(BallastConfigPatch(allowRawMacroWriteAlongsideGram: v)) } }
                    ))
                }
            } header: {
                Text("Agent Bridge")
            } footer: {
                Text("Siri, Shortcuts and Telegraph use the same settings. Logging with both Gram and Ballast can duplicate nutrition entries.")
            }

            if state.config.scopes.privateWebhooks {
                Section("Private Webhook") {
                    Toggle("Enable Delta Webhooks", isOn: $state.webhookEnabled)
                        .onChange(of: state.webhookEnabled) { _, _ in
                            Task { await state.saveWebhookSettings() }
                        }

                    TextField("https://hooks.example/api/hooks/ballast", text: $state.webhookURLText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    Picker("Authentication", selection: $state.webhookAuthMode) {
                        ForEach(WebhookAuthMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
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
                LabeledContent("CloudKit Push", value: state.cloudKitResult.state.rawValue)
                LabeledContent("Watch Access", value: state.watchAuthState.rawValue)
                LabeledContent("On Apple Watch", value: "\(state.scheduledWatchPlans.count)")

                if let lastSync = state.syncStatus.lastSuccessAt {
                    LabeledContent("Last sync", value: lastSync.formatted(date: .abbreviated, time: .shortened))
                }
                if let status = state.statusMessage {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Agent Bridge & Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
    }
}
