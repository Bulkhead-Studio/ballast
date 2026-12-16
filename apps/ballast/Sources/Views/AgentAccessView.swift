// AgentAccessView — Explicit, revocable authority for each named Mac client.
// INVARIANT: New clients start read-only. Changing a grant rotates its identity.
// WHY: A calendar writer needs calendar context, never implicit access to health history.
import SwiftUI
import BulkheadHealth

struct AccessDraft {
    var name: String
    var permissions: Set<AgentCapability>
    var expires: Bool
    var date: Date

    init(_ grant: AgentGrant?, workoutsOnly: Bool = false) {
        name = grant?.agentID ?? ""
        permissions = grant?.capabilities.intersection(AgentCapability.bridge) ??
            (workoutsOnly ? [.workoutsRead] : [.settingsRead, .trainingRead])
        expires = grant?.expiresAt != nil
        date = grant?.expiresAt ?? Date().addingTimeInterval(86_400)
    }

    var canSave: Bool {
        TrainingCalendar.validAgentID(name) && name != AgentGrant.builtInID &&
        !permissions.subtracting([.privateAccess]).isEmpty && (!expires || date > .now)
    }

    mutating func set(_ capability: AgentCapability, to enabled: Bool) {
        guard AgentCapability.bridge.contains(capability) else { return }
        if enabled {
            permissions.insert(capability)
            if capability == .trainingWrite { permissions.insert(.trainingRead) }
        } else {
            permissions.remove(capability)
            if capability == .trainingRead { permissions.remove(.trainingWrite) }
        }
    }
}

struct AgentAccessView: View {
    let state: BallastAppState
    @State private var confirmEnable = false

    var body: some View {
        List {
            Section {
                Toggle(isOn: Binding(get: { state.config.scopes.ballastMCP }, set: { enable in
                    if enable { confirmEnable = true }
                    else { Task { await state.setMCPEnabled(false) } }
                })) {
                    Label("Ballast MCP", image: "AgentMark")
                }
                .disabled(state.isSaving || state.mac.changing || (!state.isICloudContainer && !state.config.scopes.ballastMCP))
                .accessibilityIdentifier("bridge.mcp")
                .confirmationDialog("Enable Ballast MCP?", isPresented: $confirmEnable, titleVisibility: .visible) {
                    Button("Enable MCP") { Task { await state.setMCPEnabled(true) } }
                } message: {
                    Text("Pair a Mac to send approved Health snapshots directly over your local network. iCloud syncs permissions and workout requests. Agents can forward results to their models.")
                }
                if state.config.scopes.ballastMCP {
                    NavigationLink { MacPairingView(state: state) } label: {
                        Label(state.mac.paired ? "Paired Mac" : "Pair a Mac", systemImage: "macbook")
                    }
                    .disabled(!state.ownsCalendar || !state.isICloudContainer || state.bridgeError != nil)
                    .accessibilityIdentifier("bridge.mac")
                }
            }
            Section {
                ForEach(state.agents) { agent in
                    NavigationLink { EditAgent(state: state, grant: agent) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(agent.agentID)
                            Text(summary(agent)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                NavigationLink { EditAgent(state: state, grant: nil) } label: {
                    Label("Add agent", systemImage: "plus.circle")
                }.disabled(!state.config.scopes.ballastMCP || !state.ownsCalendar)
            } footer: {
                Text(state.config.scopes.ballastMCP
                    ? "Use the same agent ID on your Mac. Changes sync through iCloud. Pause access on the Mac for an immediate stop."
                    : "Enable Ballast MCP to connect an agent. Existing grants stay paused.")
            }
            Section {
                Toggle("Require approval for changes", isOn: Binding(
                    get: { state.config.scopes.requireAgentApproval },
                    set: { value in Task { await state.updateConfig(.init(requireAgentApprovalScope: value)) } }
                )).disabled(state.isSaving || !state.ownsCalendar)
            } footer: {
                Text("When off, authorized agents can change the Watch schedule automatically. You can undo the last change.")
            }
            Section("Privacy") {
                Text("Your paired Mac keeps an encrypted copy of approved Health data so agents can read it while this iPhone is locked. Manage Health permissions in Apple Health.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Agent access")
        .navigationBarTitleDisplayMode(.inline)
        .task { await state.checkMac(retry: false) }
    }

    private func summary(_ agent: AgentGrant) -> String {
        if !state.config.scopes.ballastMCP { return "Paused" }
        if let expiry = agent.expiresAt, expiry <= .now { return "Expired" }
        return agent.allows(.trainingWrite) ? "Can schedule workouts" : "Read only"
    }
}

struct EditAgent: View {
    let state: BallastAppState
    let grant: AgentGrant?
    let workoutsOnly: Bool
    @State private var draft: AccessDraft
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var confirm = false
    @State private var error: String?

    init(state: BallastAppState, grant: AgentGrant?, workoutsOnly: Bool = false) {
        self.state = state
        self.grant = grant
        self.workoutsOnly = workoutsOnly && grant == nil
        _draft = State(initialValue: AccessDraft(grant, workoutsOnly: workoutsOnly))
    }

    private var exists: Bool {
        grant == nil && state.agents.contains { $0.agentID == draft.name }
    }

    var body: some View {
        Form {
            Section {
                TextField("Agent ID", text: $draft.name)
                    .autocorrectionDisabled().textInputAutocapitalization(.never).disabled(grant != nil)
            } footer: {
                if exists { Text("This ID is already in use.") }
                else { Text("Choose a name to use on your Mac, such as coach.") }
            }
            if workoutsOnly {
                Section("Read only") {
                    LabeledContent("Recorded workouts", value: "All sports")
                    Text(AgentCapability.workoutsRead.detail).font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Section("Apple Health") {
                    controls([.recoveryRead, .workoutsRead, .bodyRead, .nutritionRead, .medicationsRead])
                }
                Section("Apple Watch") { controls([.trainingRead, .trainingWrite]) }
                Section("Connection") { controls([.settingsRead, .sync, .privateAccess]) }
            }
            Section {
                Toggle("Expires", isOn: $draft.expires)
                if draft.expires { DatePicker("Until", selection: $draft.date, in: Date.now...) }
            }
            if grant != nil {
                Button("Revoke access", role: .destructive) { confirm = true }
                    .confirmationDialog("Revoke access for \(draft.name)?", isPresented: $confirm, titleVisibility: .visible) {
                        Button("Revoke", role: .destructive) { save(nil) }
                    }
            }
        }
        .disabled(saving || !state.ownsCalendar)
        .navigationTitle(grant == nil ? "Add agent" : "Permissions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    save(AgentGrant(agentID: draft.name, capabilities: draft.permissions, expiresAt: draft.expires ? draft.date : nil))
                }.disabled(saving || exists || !draft.canSave || !state.ownsCalendar || !state.config.scopes.ballastMCP)
            }
        }
        .alert("Couldn’t update access", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func controls(_ capabilities: [AgentCapability]) -> some View {
        ForEach(capabilities, id: \.self) { capability in
            Toggle(isOn: Binding(get: { draft.permissions.contains(capability) }, set: { draft.set(capability, to: $0) })) {
                Text(capability.title)
                Text(capability.detail)
            }
        }
    }

    private func save(_ updated: AgentGrant?) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await state.changeAgentAccess(for: draft.name, grant: updated)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct BridgeSettings: View {
    let state: BallastAppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Connections") {
                    health
                    watch
                    NavigationLink("Watch schedule") { WatchSchedule(state: state) }
                        .accessibilityIdentifier("bridge.schedule")
                }
                Section("Sync") {
                    LabeledContent("Schedule & permissions", value: state.isICloudContainer ? "Private iCloud" : "This iPhone")
                    LabeledContent("Health snapshots", value: state.mac.paired ? "iPhone & Mac" : "This iPhone")
                    LabeledContent("Background updates", value: state.syncStatus.backgroundDeliveryEnabled ? "On" : "Inactive")
                    LabeledContent("Agent wake", value: state.cloudKitResult.state == .active ? "Active" : "Inactive")
                    if let earliest = state.syncStatus.earliestAuthorizedSampleDate {
                        LabeledContent("History since", value: earliest.formatted(date: .abbreviated, time: .omitted))
                    }
                    Button("Review Health access") { Task { await state.syncNow(requestAccess: true) } }
                        .disabled(state.isSyncing)
                }
                Section {
                    NavigationLink("Workout notifications") { WorkoutNotificationsView(state: state) }
                        .accessibilityIdentifier("bridge.notifications")
                }
                BallastAppearanceSettings()
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var health: some View {
        Button {
            switch state.healthSetup {
            case .reviewed: state.openHealth()
            case .reviewChanges, .firstRequest: Task { await state.syncNow(requestAccess: true) }
            default: Task { await state.onBecomeActive() }
            }
        } label: {
            LabeledContent("Apple Health", value: state.healthLabel)
        }.disabled(state.isSyncing).accessibilityIdentifier("bridge.health")
    }

    private var watch: some View {
        Button {
            if state.watchAuthState == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            } else if state.watchAuthState == .notDetermined {
                Task { await state.requestWatchSchedulingAccess() }
            } else { Task { await state.refreshTraining() } }
        } label: {
            LabeledContent("Apple Watch", value: state.watchLabel)
        }.disabled(state.isRequestingWatch || state.watchAuthState == .unsupported || state.watchAuthState == .restricted)
        .accessibilityIdentifier("bridge.watch")
    }
}

extension BallastAppState {
    var healthLabel: String {
        switch healthSetup {
        case .reviewed: "Reviewed"
        case .reviewChanges: "Review access"
        case .firstRequest: "Connect"
        case .unavailable: "Unavailable"
        case .locked: "Locked"
        case nil: "Checking"
        }
    }

    var watchLabel: String {
        switch watchAuthState {
        case .authorized: "Authorized"
        case .denied: "Denied"
        case .notDetermined: "Connect"
        case .restricted: "Restricted"
        case .unsupported: "Unavailable"
        }
    }
}
