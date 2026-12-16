// WebhookSettings — Set up a running agent or an optional HTTPS destination.
// INVARIANT: Endpoint and authentication remain in the device Keychain.
// WHY: A trusted automation can react without polling Ballast.
import SwiftUI
import BulkheadUI
import BulkheadHealth

struct WorkoutNotificationsView: View {
    let state: BallastAppState

    var body: some View {
        Form {
            Section {
                if state.mac.paired, state.config.scopes.ballastMCP, state.ownsCalendar {
                    NavigationLink("Add read-only agent") { EditAgent(state: state, grant: nil, workoutsOnly: true) }
                        .accessibilityIdentifier("bridge.afterRun.add")
                }
                NavigationLink("Agent access") { AgentAccessView(state: state) }
                    .accessibilityIdentifier("bridge.afterRun.access")
            } header: {
                Text("After a run")
            } footer: {
                Text("Pair your Mac and give a dedicated read-only agent access to Recorded workouts. On your Mac, choose that agent in Ballast → Settings → After a run.")
            }
            Section {
                NavigationLink {
                    WebhookSettingsView(state: state)
                } label: {
                    LabeledContent("HTTPS webhooks", value: state.config.scopes.privateWebhooks && state.webhookEnabled ? "On" : "Off")
                }
                .accessibilityIdentifier("bridge.webhooks")
            } header: {
                Text("Advanced")
            } footer: {
                Text("Optional. Use your own HTTPS endpoint for custom automations.")
            }
        }
        .navigationTitle("Workout notifications")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct WebhookSettingsView: View {
    @Bindable var state: BallastAppState
    @Environment(\.colorScheme) private var scheme
    @State private var secretInput = ""

    var body: some View {
        Form {
            Section {
                Toggle("Allow HTTPS webhooks", isOn: Binding(
                    get: { state.config.scopes.privateWebhooks },
                    set: { v in Task { await state.updateConfig(.init(privateWebhooksScope: v)) } }
                ))
            } header: {
                Text("Automations")
            } footer: {
                Text("Send completed runs to your HTTPS endpoint. Full Health deltas can include all sports, recovery and dietary totals.")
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
        .navigationTitle("HTTPS webhooks")
        .navigationBarTitleDisplayMode(.inline)
    }
}
