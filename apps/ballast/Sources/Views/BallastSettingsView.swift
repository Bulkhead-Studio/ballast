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
    @State private var secretInput = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Journal & Impact Matrix", isOn: Binding(
                        get: { state.config.scopes.journal },
                        set: { v in Task { await state.updateConfig(BallastConfigPatch(journalScope: v)) } }
                    ))
                    Toggle("Healthspan Trajectory", isOn: Binding(
                        get: { state.config.scopes.healthspan },
                        set: { v in Task { await state.updateConfig(BallastConfigPatch(healthspanScope: v)) } }
                    ))
                    Toggle("Telegraph MCP Bridge", isOn: Binding(
                        get: { state.config.scopes.telegraphMCP },
                        set: { v in Task { await state.updateConfig(BallastConfigPatch(telegraphMCPScope: v)) } }
                    ))
                    Toggle("Private Delta Webhooks", isOn: Binding(
                        get: { state.config.scopes.privateWebhooks },
                        set: { v in Task { await state.updateConfig(BallastConfigPatch(privateWebhooksScope: v)) } }
                    ))
                    Toggle("Raw-Macro MCP Write (Option B)", isOn: Binding(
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
                    Text("Opt-In Scopes")
                } footer: {
                    Text("Synced via private iCloud config/ballast-config.json so Siri, Shortcuts, and your MCP agent read and mutate the same scopes.")
                }

                Section {
                    Picker("In-App Apple Intelligence", selection: Binding(
                        get: { state.config.aiMode },
                        set: { mode in Task { await state.updateConfig(BallastConfigPatch(aiMode: mode)) } }
                    )) {
                        ForEach(BallastAIMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    LabeledContent("Runtime Status") {
                        Text(state.aiAvailability.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                } header: {
                    Text("Bounded In-App AI")
                } footer: {
                    Text("Stateless single-turn morning brief, NL journal tags, and ephemeral Q&A only. Never stores chat memory or calls third-party APIs.")
                }

                Section("Physiology Calibration") {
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

                Section("Bulkhead Sibling Vessels") {
                    HStack {
                        Label("Tare (BLE Scales)", systemImage: "scalemass.fill")
                        Spacer()
                        if state.isTareInstalled {
                            Button("Open") { state.openSiblingVessel("tare") }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        } else {
                            Text("Read via HealthKit")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack {
                        Label("Gram (Macro Points)", systemImage: "fork.knife")
                        Spacer()
                        if state.isGramInstalled {
                            Button("Open") { state.openSiblingVessel("gram") }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        } else {
                            Text("Read via HealthKit")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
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

                Section("Apple Health & Bridge Daemons") {
                    LabeledContent("Container") {
                        Text(state.isICloudContainer ? "Private iCloud" : "Local Fallback")
                            .foregroundStyle(state.isICloudContainer ? BulkheadPalette.gaugeEmerald : .secondary)
                    }
                    LabeledContent("CloudKit Push", value: state.cloudKitResult.state.rawValue)
                    LabeledContent("Watch Auth", value: state.watchAuthState.rawValue)

                    Button {
                        Task { await state.authorizeHealthKit() }
                    } label: {
                        Label("Reconnect Apple Health & Observers", systemImage: "heart.fill")
                    }

                    Button {
                        Task { await state.authorizeMedicationsContext() }
                    } label: {
                        Label("Share Medications Context (Optional)", systemImage: "pills.fill")
                    }

                    Button {
                        state.showOnboarding = true
                    } label: {
                        Label("Show Welcome Guide", systemImage: "hand.wave.fill")
                    }

                    Button {
                        Task { await state.seedDemoHistory() }
                    } label: {
                        Label("Load 35-Day Sample Dataset", systemImage: "sparkles.rectangle.stack")
                    }
                }
            }
            .navigationTitle("Settings")
        }
    }
}
