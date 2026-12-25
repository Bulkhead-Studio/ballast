// Connectors — Bind installed clients to explicit iPhone grants, and optionally debrief new runs.
// INVARIANT: Settings never issue a grant or silently replace a client configuration.
// WHY: An installed skill, data access and starting a paid AI run are separate decisions.
import SwiftUI
import BulkheadHealth

struct ConnectorView: View {
    let model: RippleModel
    @State private var changing = false
    @State private var target: ClientSetup.Client?
    private var worker: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ballast-mcp") }

    var body: some View {
        Group {
            if model.clients.isEmpty { ProgressView().controlSize(.small) }
            ForEach(ClientSetup.Client.allCases) { client in
                if let state = model.clients[client], state != .absent {
                    HStack {
                        Text(client.title)
                        Spacer()
                        switch state {
                        case .installed(let id):
                            Menu(String(id.prefix(16))) {
                                Button("Disconnect", role: .destructive) { target = client }
                            }.fixedSize().accessibilityIdentifier("ripple.disconnect." + client.id)
                        case .available:
                            Menu("Connect") {
                                ForEach(model.status.grants) { grant in
                                    Button(grant.agentID) { apply(client, grant) }
                                }
                            }.disabled(!model.canUse || model.status.grants.isEmpty)
                                .fixedSize().accessibilityIdentifier("ripple.connect." + client.id)
                        case .conflict:
                            Text("Check settings").font(.caption).help("Existing registration was left unchanged.")
                        case .absent: EmptyView()
                        }
                    }
                }
            }
            if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.t3tools.t3code") != nil ||
                FileManager.default.isExecutableFile(atPath: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/t3").path) {
                HStack {
                    Text("T3 Code")
                    Spacer()
                    Menu("Copy setup") {
                        ForEach(model.status.grants) { grant in
                            Button(grant.agentID) { copyT3(grant) }
                        }
                    }.disabled(!model.canUse || model.status.grants.isEmpty)
                        .fixedSize().accessibilityIdentifier("ripple.t3")
                }
            }
            if model.status.grants.isEmpty {
                Text("Pair your iPhone and allow an agent in Ballast to connect a client.")
            } else {
                Text("Choose an allowed agent for each client. Its model provider may receive tool results.")
            }
            Divider()
            if model.hasSkill {
                Label("Ballast skill installed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            } else {
                Button("Install Ballast skill") { Task { await model.installSkill() } }
                    .accessibilityIdentifier("ripple.skill")
            }
            if model.status.active != nil && model.login != .enabled {
                Button { model.enableLogin() } label: {
                    Label(
                        model.login == .requiresApproval ? "Allow Ballast in Login Items"
                            : !model.loginItem.isInstalled ? "Move Ballast to Applications for login"
                            : "Turn on Open at login",
                        systemImage: model.login == .requiresApproval ? "exclamationmark.triangle" : "macwindow"
                    )
                }.accessibilityIdentifier("ripple.connectors.login")
            }
        }
        .font(.callout).disabled(changing)
        .task { await model.scanClients() }
        .confirmationDialog("Disconnect this client?", isPresented: Binding(
            get: { target != nil }, set: { if !$0 { target = nil } }
        ), presenting: target) { client in
            Button("Disconnect \(client.title)", role: .destructive) { apply(client, nil) }
        } message: { _ in Text("Removes this client’s Ballast connection. Your iPhone keeps its permissions.") }
    }

    private func apply(_ client: ClientSetup.Client, _ grant: AgentGrant?) {
        changing = true
        Task {
            await model.configure(client, agent: grant)
            changing = false
        }
    }

    private func copyT3(_ grant: AgentGrant) {
        model.ensureLoginForAgent()
        let request = """
        Connect the installed Ballast app to T3 Code. Check t3_mcp_servers_read first. \
        Use t3_mcp_server_update for this environment with name ballast, command \(worker.path), \
        arguments ["--agent-id", "\(grant.agentID)"]. Preserve any unrelated entries. Ask before replacing a different binding.
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(request, forType: .string)
        model.notice = "Paste the setup request in T3 Code."
    }
}

struct RunSetup: View {
    let model: RippleModel
    private struct Choice {
        let client: ClientSetup.Client
        let grant: AgentGrant
        let connect: Bool
        let pairing: UUID
    }

    @State private var confirming: Choice?
    @State private var changing = false

    private func choices(_ client: ClientSetup.Client) -> [Choice] {
        guard let pairing = model.status.active else { return [] }
        return model.status.grants.compactMap { grant in
            guard AfterRun.eligible(grant) else { return nil }
            let state = model.clients[client]
            guard state == .available || state == .installed(grant.agentID) else { return nil }
            return Choice(client: client, grant: grant, connect: state == .available, pairing: pairing)
        }
    }

    private func enable(_ choice: Choice) async {
        changing = true
        defer { changing = false; confirming = nil }
        guard model.canUse, model.status.active == choice.pairing else { return }
        if choice.connect { await model.configure(choice.client, agent: choice.grant) }
        else { await model.scanClients() }
        guard model.canUse, model.status.active == choice.pairing,
              model.clients[choice.client] == .installed(choice.grant.agentID),
              model.status.grants.contains(choice.grant) else { return }
        model.after.select(choice.grant, client: choice.client, pairing: choice.pairing)
        model.ensureLoginForAgent()
    }

    var body: some View {
        Group {
            if let id = model.after.agentID {
                Label(id, systemImage: model.paused ? "pause.circle" : "checkmark.circle")
                if model.after.running { ProgressView("Reviewing run…").controlSize(.small) }
                if let text = model.after.result {
                    ScrollView { Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(height: 124)
                }
                Button("Turn off") {
                    if let pair = model.status.active { model.after.select(nil, client: nil, pairing: pair) }
                }.accessibilityIdentifier("ripple.disableRuns")
            } else if let choice = confirming {
                Text("Start \(choice.client.title) after each new run?").font(.headline)
                if choice.connect {
                    Text("This also connects \(choice.client.title) to recorded workouts as \(choice.grant.agentID).")
                } else {
                    Text("Use the existing connection for \(choice.grant.agentID).")
                }
                Text("Ballast sends duration, distance and pace for review. The model provider may keep history and charge for usage.")
                HStack {
                    Button("Cancel") { confirming = nil }.accessibilityIdentifier("ripple.cancelRuns")
                    Button(choice.connect ? "Connect & enable" : "Enable") {
                        Task { await enable(choice) }
                    }.buttonStyle(.glassProminent).disabled(!model.canUse).accessibilityIdentifier("ripple.enableRuns")
                }.disabled(changing)
            } else {
                if let issue = model.after.result { Text(issue).foregroundStyle(.secondary) }
                Text("Get a short review on this Mac when your iPhone syncs a new run.")
                let clients = ClientSetup.Client.allCases.filter { !choices($0).isEmpty }
                if model.clients.isEmpty {
                    ProgressView().controlSize(.small)
                } else if !model.status.grants.contains(where: { AfterRun.eligible($0) }) {
                    Text("On iPhone, open Settings → Workout notifications → Add read-only agent.").foregroundStyle(.secondary)
                } else if clients.isEmpty {
                    Text("Install Codex or Antigravity, or check its connection in Agent access. Use a dedicated read-only agent for recorded workouts.").foregroundStyle(.secondary)
                } else {
                    ForEach(clients) { client in
                        let options = choices(client)
                        Group {
                            if options.count == 1, let choice = options.first {
                                Button("Use \(client.title)") { confirming = choice }
                            } else {
                                Menu("Use \(client.title)") {
                                    ForEach(options, id: \.grant.id) { choice in
                                        Button(choice.grant.agentID) { confirming = choice }
                                    }
                                }
                            }
                        }.disabled(!model.canUse).accessibilityIdentifier("ripple.runs." + client.id)
                    }
                }
            }
        }.font(.callout).task { await model.scanClients() }
    }
}
