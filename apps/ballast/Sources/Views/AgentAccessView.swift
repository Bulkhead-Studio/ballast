// AgentAccessView — Choose what each Telegraph client may read and change.
// INVARIANT: Only the managing iPhone saves permissions. Private HTTP always requires a separate choice.
// WHY: One explicit grant lets agents finish delegated work without per-action confirmations.
import SwiftUI
import BulkheadHealth

struct AgentAccessView: View {
    let state: BallastAppState

    var body: some View {
        let grants = (state.training.agentGrants ?? [:]).values.sorted { $0.agentID < $1.agentID }
        Form {
            Section {
                NavigationLink {
                    AgentEditor(state: state)
                } label: {
                    Label("Add Agent", systemImage: "person.badge.plus")
                }
                .disabled(!state.ownsCalendar || !state.config.scopes.telegraphMCP)
            } footer: {
                if !state.ownsCalendar {
                    Text("Manage permissions on the iPhone that owns your calendar.")
                } else if !state.config.scopes.telegraphMCP {
                    Text("Telegraph is off. Enabling it restores unexpired permissions.")
                } else if !state.isICloudContainer {
                    Text("Saved on this iPhone only. Connect private iCloud to sync with your Mac.")
                } else {
                    Text("An agent can carry out the actions you allow without asking again.")
                }
            }
            if !grants.isEmpty {
                Section {
                    ForEach(grants) { grant in
                        NavigationLink {
                            AgentEditor(state: state, grant: grant)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(grant.agentID)
                                Text(summary(grant)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("agent." + grant.agentID)
                        .disabled(!state.ownsCalendar)
                    }
                } header: {
                    Text("Permissions")
                } footer: {
                    Text("Changes take effect on the Mac after sync. Remove its credential file to block private HTTP requests immediately.")
                }
            }
        }
        .navigationTitle("Agents")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func summary(_ grant: TelegraphGrant) -> String {
        let route = grant.capabilities.contains(.privateAccess) ? "Mac and private HTTP" : "Mac only"
        guard let end = grant.expiresAt else { return "\(route) · Until revoked" }
        return end > .now ? "\(route) · Until \(end.formatted(date: .abbreviated, time: .shortened))" : "Expired"
    }
}

private struct AgentEditor: View {
    let state: BallastAppState
    let grant: TelegraphGrant?
    @Environment(\.dismiss) private var dismiss
    @State private var agentID: String
    @State private var capabilities: Set<TelegraphCapability>
    @State private var expires: Bool
    @State private var end: Date
    @State private var confirming = false
    @State private var saving = false
    @State private var failure: String?
    @State private var activity: [TelegraphActivity] = []

    init(state: BallastAppState, grant: TelegraphGrant? = nil) {
        self.state = state
        self.grant = grant
        _agentID = State(initialValue: grant?.agentID ?? "")
        _capabilities = State(initialValue: grant?.capabilities ?? [])
        _expires = State(initialValue: grant?.expiresAt != nil)
        _end = State(initialValue: grant?.expiresAt ?? Date.now.addingTimeInterval(86400))
    }

    private var available: Bool {
        state.ownsCalendar && state.config.scopes.telegraphMCP &&
        TrainingCalendar.validAgentID(agentID) && state.training.agentGrants?[agentID]?.id == grant?.id &&
        !capabilities.subtracting([.privateAccess]).isEmpty && (!expires || end > .now)
    }

    var body: some View {
        Form {
            Section {
                if grant == nil {
                    TextField("Agent ID", text: $agentID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } else {
                    LabeledContent("Agent ID", value: agentID)
                }
                Toggle("Set Expiration", isOn: $expires)
                if expires { DatePicker("Until", selection: $end) }
            } footer: {
                if grant == nil && state.training.agentGrants?[agentID] != nil {
                    Text("This agent already exists. Edit its permissions in Agents.")
                } else if expires && end <= .now {
                    Text("Choose a future date or turn off expiration.")
                } else if state.training.grant?.agentID == agentID || state.training.statusExpirations()[agentID] != nil {
                    Text("Saving replaces this agent’s existing status and programme permissions.")
                } else {
                    Text("Use the exact Mac agent ID, with 1–64 letters, digits, dots, underscores or hyphens. Access lasts until revoked unless you set an expiration.")
                }
            }
            Section {
                permission(.privateAccess)
            } header: {
                Text("Connection")
            } footer: {
                Text("Use only on your own devices with local processing. A client can retain or forward any data you share.")
            }
            Section {
                Button("Allow All Except Medications") {
                    capabilities.formUnion(TelegraphCapability.allCases.filter { $0 != .privateAccess && $0 != .medicationsRead })
                }
                ForEach(TelegraphCapability.allCases.filter { $0 != .privateAccess }, id: \.self) {
                    permission($0)
                }
            } header: {
                Text("Permissions")
            } footer: {
                Text("New exercises always need review. Editing or revoking access invalidates queued actions. Choose medication access separately.")
            }
            if !activity.isEmpty {
                Section("Recent Actions") {
                    ForEach(activity.prefix(8)) { item in
                        VStack(alignment: .leading) {
                            Text(item.action.title)
                            Text(item.date, format: .dateTime.month().day().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if grant != nil {
                Button("Revoke Access", role: .destructive) { save(nil) }
                    .disabled(!state.ownsCalendar)
            }
        }
        .task(id: grant?.id) {
            if let grant { activity = await state.agentActivity(grant) }
        }
        .disabled(saving)
        .navigationTitle(grant == nil ? "Add Agent" : "Edit Agent")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { confirming = true }
                    .disabled(!available || saving)
                    .confirmationDialog("Allow \(agentID) to use these permissions?", isPresented: $confirming,
                                        titleVisibility: .visible) {
                        Button("Allow Access") {
                            save(TelegraphGrant(agentID: agentID, capabilities: capabilities, expiresAt: expires ? end : nil))
                        }
                    } message: {
                        Text("The agent can use the selected data and make permitted changes automatically.")
                    }
            }
        }
        .alert("Couldn’t Update Access", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    private func permission(_ item: TelegraphCapability) -> some View {
        Toggle(isOn: Binding(get: { capabilities.contains(item) }, set: { enabled in
            if enabled { capabilities.insert(item) } else { capabilities.remove(item) }
            switch (item, enabled) {
            case (.trainingWrite, true), (.strengthRead, true): capabilities.insert(.trainingRead)
            case (.trainingRead, false): capabilities.subtract([.trainingWrite, .strengthRead])
            case (.settingsWrite, true): capabilities.insert(.settingsRead)
            case (.settingsRead, false): capabilities.remove(.settingsWrite)
            default: break
            }
        })) {
            VStack(alignment: .leading) {
                Text(item.title)
                Text(item.detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("agent." + item.rawValue)
    }

    private func save(_ value: TelegraphGrant?) {
        saving = true
        Task {
            defer { saving = false }
            do {
                try await state.changeAgentAccess(for: agentID, grant: value)
                dismiss()
            } catch { failure = error.localizedDescription }
        }
    }
}
