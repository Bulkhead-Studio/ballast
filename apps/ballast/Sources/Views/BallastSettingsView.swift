// BallastSettingsView — Simplified feature selection, single Apple Health sync, single Ballast MCP toggle, and calibration.
// INVARIANT: Only explicit settings changes enable external MCP or outbound webhooks; Medications follow Apple Health permissions.
// WHY: Expose only decisions that matter and eliminate multi-screen agent configuration overhead.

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
                    } label: {
                        Label("Features", systemImage: "slider.horizontal.3")
                    }
                }

                if state.features.usesHealthSummary {
                    Section {
                        Button {
                            Task { await state.syncNow(requestAccess: true) }
                        } label: {
                            HStack {
                                Label("Sync Apple Health", systemImage: "heart.fill")
                                    .foregroundStyle(.primary)
                                Spacer()
                                if state.isSyncing {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                            }
                        }
                        .disabled(state.isSyncing)
                    } header: {
                        Text("Apple Health")
                    } footer: {
                        if let lastSync = state.syncStatus.lastSuccessAt {
                            Text("Last synced \(lastSync.formatted(date: .abbreviated, time: .shortened)). Manage shared categories—including Medications—directly in Apple Health.")
                        } else {
                            Text("Apple Health is the source of truth. Manage shared categories—including Medications—directly in Apple Health.")
                        }
                    }
                }

                Section {
                    Toggle("Ballast MCP", isOn: Binding(
                        get: { state.externalAgentsEnabled },
                        set: { enabled in Task { await state.setMCPEnabled(enabled) } }
                    ))
                    .accessibilityIdentifier("mcp.master")

                    if state.externalAgentsEnabled {
                        Toggle("Require approval for changes", isOn: Binding(
                            get: { state.config.scopes.requireAgentApproval },
                            set: { required in Task { await state.setRequireAgentApproval(required) } }
                        ))
                        .accessibilityIdentifier("mcp.requireApproval")
                    }
                } header: {
                    Text("External AI (MCP)")
                } footer: {
                    if state.externalAgentsEnabled {
                        let approvalNote = state.config.scopes.requireAgentApproval
                            ? "Program changes wait for your review in Train."
                            : "Program changes apply automatically with Undo."
                        let syncNote = state.isICloudContainer
                            ? "Syncs via your private iCloud container (supports local Mac or Tailscale Serve)."
                            : "iCloud container unavailable — local device only."
                        Text("\(approvalNote) \(syncNote)")
                    } else {
                        Text("Connect external AI coaches via one Ballast MCP endpoint. Turn off to revoke access and remove mirrored Health snapshots.")
                    }
                }

                if state.features.recovery {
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

                Section {
                    NavigationLink {
                        AdvancedSettingsView(state: state)
                    } label: {
                        Label("Advanced & Diagnostics", systemImage: "wrench.and.screwdriver")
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

private struct AdvancedSettingsView: View {
    @Bindable var state: BallastAppState
    @State private var secretInput = ""

    var body: some View {
        Form {
            if state.features.usesHealthSummary {
                Section {
                    Button("Rebuild Health Cache", systemImage: "arrow.triangle.2.circlepath") {
                        Task { await state.rebuildHealthCache() }
                    }
                    .disabled(state.isSyncing)
                } header: {
                    Text("Health Cache")
                } footer: {
                    Text("Refreshes this iPhone’s local cache from Apple Health without touching your programs, sets, or notes.")
                }
            }

            if state.features.training {
                Section {
                    Toggle("Workout-finished webhook", isOn: Binding(
                        get: { state.config.scopes.privateWebhooks },
                        set: { v in Task { await state.updateConfig(.init(privateWebhooksScope: v)) } }
                    ))
                } header: {
                    Text("Automations")
                } footer: {
                    Text("Notify your own private HTTPS endpoint after each completed lift or run.")
                }

                if state.config.scopes.privateWebhooks {
                    Section("Private Webhook") {
                        Picker("Event", selection: $state.finishesOnly) {
                            Text("Workout finished").tag(true)
                            Text("Full Health deltas").tag(false)
                        }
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
                    LabeledContent("Ballast Watch", value: state.isWatchAppAvailable ? "Installed" : "Not paired")
                    LabeledContent("Synced Workouts", value: "\(WatchRunPlan.upcoming(in: state.training).count)")
                }
                if state.features.usesHealthSummary, let lastSync = state.syncStatus.lastSuccessAt {
                    LabeledContent("Last sync", value: lastSync.formatted(date: .abbreviated, time: .shortened))
                }
                if let status = state.statusMessage {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Advanced")
        .navigationBarTitleDisplayMode(.inline)
    }
}
