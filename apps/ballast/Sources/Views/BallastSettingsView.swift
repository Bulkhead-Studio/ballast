// BallastSettingsView — Unified Settings hub opened from every tab: Connections (Apple Health, Hevy, Apple Watch, Scale),
// External AI (Ballast MCP + Post-Workout Webhook Wake), Modules & Targets, and Diagnostics.
// INVARIANT: Only explicit settings changes enable external MCP, Hevy API key storage, or outbound webhooks;
// all secrets live exclusively in KeychainStore and are never written to UserDefaults or iCloud.
// WHY: Eliminates competing per-tab settings icons and keeps every integration one tap away from top-right Gear.

import SwiftData
import SwiftUI
import BulkheadUI
import BulkheadHealth

struct BallastSettingsView: View {
    @Bindable var state: BallastAppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var showScaleSettings = false
    @State private var showNutritionSettings = false

    var body: some View {
        NavigationStack {
            Form {
                // MARK: - Connections
                Section("Connections") {
                    if state.features.usesHealthSummary {
                        Button {
                            Task { await state.syncNow(requestAccess: true) }
                        } label: {
                            HStack {
                                Label("Apple Health", systemImage: "heart.fill")
                                    .foregroundStyle(.primary)
                                Spacer()
                                if state.isSyncing {
                                    ProgressView().controlSize(.small)
                                } else if let lastSync = state.syncStatus.lastSuccessAt {
                                    Text(lastSync.formatted(date: .omitted, time: .shortened))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("Sync")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(BallastTheme.seafoam(for: scheme))
                                }
                            }
                        }
                        .disabled(state.isSyncing)
                    }

                    if state.features.strength {
                        NavigationLink {
                            HevySettingsView(state: state)
                        } label: {
                            HStack {
                                Label("Hevy", systemImage: "dumbbell.fill")
                                Spacer()
                                Text(state.isHevyConnected ? "Connected" : "Connect")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(state.isHevyConnected ? BallastTheme.seafoam(for: scheme) : .secondary)
                            }
                        }
                        .accessibilityIdentifier("settings.hevy")
                    }

                    if state.features.running {
                        HStack {
                            Label("Apple Watch Workout", systemImage: "applewatch")
                            Spacer()
                            if state.watchAuthState == .notDetermined {
                                Button("Enable") {
                                    Task { await state.requestWatchSchedulingAccess() }
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.bordered)
                            } else {
                                Text(watchStatusLabel)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(state.watchAuthState == .authorized ? BallastTheme.seafoam(for: scheme) : .secondary)
                            }
                        }
                    }

                    if state.features.scale, ScaleRuntime.shared.engine != nil {
                        Button {
                            showScaleSettings = true
                        } label: {
                            HStack {
                                Label("Smart Scale", systemImage: "scalemass.fill")
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }

                // MARK: - External AI & Post-Workout Wake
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

                    if state.features.training {
                        NavigationLink {
                            WebhookSettingsView(state: state)
                        } label: {
                            HStack {
                                Label("Post-Workout AI Wake", systemImage: "bolt.horizontal.circle")
                                Spacer()
                                Text(state.config.scopes.privateWebhooks && state.webhookEnabled ? "Active" : "Off")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(state.config.scopes.privateWebhooks && state.webhookEnabled ? BallastTheme.seafoam(for: scheme) : .secondary)
                            }
                        }
                        .accessibilityIdentifier("settings.postWorkoutWake")
                    }
                } header: {
                    Text("External AI (MCP & Wake)")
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

                // MARK: - Modules & Targets
                Section("Modules & Targets") {
                    NavigationLink {
                        FeatureSelection(state: state, onboarding: false) { _ in dismiss() }
                    } label: {
                        Label("Features", systemImage: "slider.horizontal.3")
                    }

                    if state.features.nutrition == .points, NutritionRuntime.shared.session != nil {
                        Button {
                            showNutritionSettings = true
                        } label: {
                            HStack {
                                Label("Nutrition Targets & Reminders", systemImage: "fork.knife")
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }

                    if state.features.recovery {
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
            .sheet(isPresented: $showScaleSettings) {
                if let engine = ScaleRuntime.shared.engine {
                    ScaleSettingsSheet().environment(engine)
                }
            }
            .sheet(isPresented: $showNutritionSettings, onDismiss: {
                NutritionRuntime.reconcile()
                Task { await NutritionRuntime.refreshReminders() }
            }) {
                if let session = NutritionRuntime.shared.session {
                    NutritionSettingsSheet()
                        .environment(session.health)
                        .modelContainer(session.container)
                }
            }
        }
    }

    private var watchStatusLabel: String {
        switch state.watchAuthState {
        case .authorized:
            let count = state.scheduledWatchPlans.count
            return count == 0 ? "Authorized" : "\(count) scheduled"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        case .unsupported: return "Unavailable"
        case .notDetermined: return "Not enabled"
        }
    }
}

// MARK: - Hevy Integration Settings (Keychain API Key + Ballast Folder Sync)

private struct HevySettingsView: View {
    @Bindable var state: BallastAppState
    @Environment(\.colorScheme) private var scheme
    @State private var apiKeyInput = ""
    @State private var isConnecting = false
    @State private var confirmDisconnect = false

    var body: some View {
        Form {
            Section {
                HStack {
                    Label(
                        state.isHevyConnected ? "Hevy Connected" : "Not Connected",
                        systemImage: state.isHevyConnected ? "checkmark.circle.fill" : "dumbbell"
                    )
                    .foregroundStyle(state.isHevyConnected ? BallastTheme.seafoam(for: scheme) : .secondary)
                    Spacer()
                    if state.isHevySyncing || isConnecting {
                        ProgressView().controlSize(.small)
                    }
                }

                if state.isHevyConnected {
                    LabeledContent("Routine Folder", value: state.hevyState.folderID != nil ? HevyClient.ballastFolderTitle : "Pending")
                    LabeledContent("Synced Routines", value: "\(state.hevyState.routineIDBySlot.count)")
                    LabeledContent("Synced Workouts", value: "\(max(state.hevyWorkouts.count, state.hevyState.totalWorkoutsSynced))")
                    if let lastSync = state.hevyState.lastSyncedAt {
                        LabeledContent("Last Sync", value: lastSync.formatted(date: .abbreviated, time: .shortened))
                    }

                    Button {
                        Task { await state.syncHevyNow(syncRoutines: true, syncWorkouts: true) }
                    } label: {
                        Label("Sync Routines & Workouts Now", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(state.isHevySyncing)
                }
            } header: {
                Text("Status")
            } footer: {
                if let status = state.hevyStatusMessage {
                    Text(status)
                } else {
                    Text("Ballast pushes your next 7 days of strength workouts to a dedicated \"Ballast\" folder in Hevy. When you finish in Hevy, Apple Health wakes Ballast in the background to pull your sets, RPE, and muscle volume.")
                }
            }

            if let error = state.hevyError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(BallastTheme.coral(for: scheme))
                        .font(.footnote)
                }
            }

            Section {
                Link(destination: HevyClient.developerSettingsURL) {
                    Label("Get API Key in Hevy Developer Settings", systemImage: "arrow.up.right.square")
                }

                SecureField(
                    state.isHevyConnected ? "Replace Hevy Pro API key" : "Paste Hevy Pro API key",
                    text: $apiKeyInput
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("hevy.apiKeyField")

                Button {
                    let key = apiKeyInput
                    isConnecting = true
                    Task {
                        defer { isConnecting = false }
                        do {
                            try await state.connectHevy(apiKey: key)
                            apiKeyInput = ""
                        } catch {
                            state.hevyError = error.localizedDescription
                        }
                    }
                } label: {
                    Text(state.isHevyConnected ? "Update API Key & Sync" : "Connect Hevy")
                        .fontWeight(.semibold)
                }
                .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isConnecting)
                .accessibilityIdentifier("hevy.connectButton")
            } header: {
                Text("Hevy Pro API Key")
            } footer: {
                Text("Stored strictly in your iPhone Keychain. Ballast talks directly to api.hevyapp.com with zero proxy server, and never modifies routines outside your \"Ballast\" folder.")
            }

            if state.isHevyConnected {
                Section {
                    Button("Disconnect Hevy", role: .destructive) {
                        confirmDisconnect = true
                    }
                }
            }
        }
        .navigationTitle("Hevy")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Disconnect Hevy?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect & Keep History", role: .destructive) {
                Task { await state.disconnectHevy(clearCachedWorkouts: false) }
            }
            Button("Disconnect & Clear Cached Workouts", role: .destructive) {
                Task { await state.disconnectHevy(clearCachedWorkouts: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes your Hevy API key from Keychain. Your routines in Hevy and records in Apple Health are untouched.")
        }
    }
}

// MARK: - Post-Workout AI Wake (Webhook)

private struct WebhookSettingsView: View {
    @Bindable var state: BallastAppState
    @Environment(\.colorScheme) private var scheme
    @State private var secretInput = ""

    var body: some View {
        Form {
            Section {
                Toggle("Post-Workout AI Wake", isOn: Binding(
                    get: { state.config.scopes.privateWebhooks },
                    set: { v in Task { await state.updateConfig(.init(privateWebhooksScope: v)) } }
                ))
            } header: {
                Text("Automations")
            } footer: {
                Text("Fires a signed HTTPS workout.finished event (with execution UUID, Hevy set count & tonnage — never vitals or GPS) to wake T3 Code, n8n, or your AI coach immediately after a lift or run.")
            }

            if state.config.scopes.privateWebhooks {
                Section("Private Endpoint") {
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
                        .foregroundStyle(state.hasStoredWebhookSecret ? BallastTheme.seafoam(for: scheme) : .secondary)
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
                        .foregroundStyle(state.lastPingSucceeded == true ? BallastTheme.seafoam(for: scheme) : BallastTheme.coral(for: scheme))
                        .font(.caption.monospaced())
                    }
                }
            }
        }
        .navigationTitle("Post-Workout Wake")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Advanced & Diagnostics

private struct AdvancedSettingsView: View {
    @Bindable var state: BallastAppState
    @Environment(\.colorScheme) private var scheme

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
                    Text("Refreshes this iPhone’s local cache from Apple Health without touching your programs, Hevy sets, or notes.")
                }
            }

            Section("Diagnostics") {
                LabeledContent("Container") {
                    Text(state.isICloudContainer ? "Private iCloud" : "Local Fallback")
                        .foregroundStyle(state.isICloudContainer ? BallastTheme.seafoam(for: scheme) : .secondary)
                }
                if state.externalAgentsEnabled {
                    LabeledContent("CloudKit Push", value: state.cloudKitResult.state.rawValue)
                }
                if state.features.running {
                    LabeledContent("WorkoutKit Auth", value: state.watchAuthState.rawValue)
                    LabeledContent("Watch Scheduled", value: "\(state.scheduledWatchPlans.count)")
                }
                if state.features.strength {
                    LabeledContent("Hevy Synced Workouts", value: "\(max(state.hevyWorkouts.count, state.hevyState.totalWorkoutsSynced))")
                    LabeledContent("Hevy Templates Cached", value: "\(state.hevyState.cachedTemplates.count)")
                }
                if state.features.usesHealthSummary, let lastSync = state.syncStatus.lastSuccessAt {
                    LabeledContent("Last Health Sync", value: lastSync.formatted(date: .abbreviated, time: .shortened))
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
