// RippleView — Fold pairing, permissions and automation into the same small popover.
// INVARIANT: The number counts authorized agents, not connections. The time is the phone's read.
// WHY: The Mac offers controls, while the phone owns health information and consent.
import SwiftUI
import BulkheadHealth
import ServiceManagement

struct RippleView: View {
    enum Page: Equatable { case home, settings, phone, agents, clients, afterRun, confirmUnpair, quit }
    let model: RippleModel
    var firstLaunch = false
    @State var page = Page.home
    @State private var elapsed = false
    @State private var phase: CGFloat = 0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque

    private var tide: Color { scheme == .dark ? Color(red: 0.43, green: 0.88, blue: 0.79) : Color(red: 0, green: 0.45, blue: 0.40) }
    private var background: LinearGradient {
        let c: [Color] = scheme == .dark
            ? [.init(red: 0.05, green: 0.094, blue: 0.118), .init(red: 0.043, green: 0.19, blue: 0.21)]
            : [.init(red: 0.969, green: 0.984, blue: 1), .init(red: 0.83, green: 0.965, blue: 0.965)]
        return LinearGradient(colors: c, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        VStack(spacing: 0) {
            if page == .home { home }
            else { details.padding(15) }
            if let note = model.notice {
                Divider()
                Button { model.notice = nil } label: {
                    HStack {
                        Text(note).font(.callout).multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.padding(12)
                }.buttonStyle(.plain).accessibilityIdentifier("ripple.dismiss")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 280)
        .background { background.opacity(opaque ? 1 : scheme == .dark ? 0.87 : 0.78) }
        .tint(tide)
        .onAppear {
            model.refreshLoginStatus()
            Task { await model.reload() }
        }
        .onDisappear { page = .home }
        .onChange(of: model.status.pairing) { _, _ in page = .home }
        .onChange(of: model.receipt) { _, stamp in
            guard stamp != nil, page == .home, !reduceMotion else { return }
            withAnimation(.linear(duration: 1.25)) { phase = 1 - phase }
        }
    }

    @ViewBuilder private var home: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !firstLaunch {
                HStack {
                    Text("Ballast").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    HStack(spacing: 1) {
                        if model.status.active != nil {
                            glyph(model.paused ? "play.fill" : "pause.fill", model.paused ? "Resume agent access" : "Pause agent access",
                                  "pause", action: model.togglePause)
                        }
                        glyph("slider.horizontal.3", "Settings", "settings") { page = .settings }
                    }
                    .padding(.horizontal, 3)
                    .glassEffect(.regular, in: .capsule)
                }
                .padding(.leading, 17).padding(.trailing, 13).padding(.top, 12).padding(.bottom, 6)
            } else { Color.clear.frame(height: 14) }
            if let issue = model.issue {
                intro(issue)
                actionButton("Retry", "retry") { Task { await model.reload() } }
            } else if !model.ready {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 60)
            } else {
                switch model.status.link {
                case .unpaired:
                    setup
                case let .invitation(invite):
                    let code = invite.code
                    Text(code).font(.largeTitle.bold().monospacedDigit()).tracking(4)
                        .accessibilityLabel(code.map(String.init).joined(separator: " "))
                        .frame(maxWidth: .infinity).padding(.top, 4)
                    intro("Confirm this code in Agent access → Pair a Mac on your iPhone.")
                    HStack {
                        Button("Cancel") { Task { await model.reload(.cancelInvitation(invite.id)) } }.accessibilityIdentifier("ripple.cancelPair")
                        Button("Check again") { Task { await model.reload() } }.accessibilityIdentifier("ripple.checkPair")
                    }.buttonStyle(.glass).frame(maxWidth: .infinity)
                case .otherDevice:
                    intro("Another device is paired. Unpair it in Ballast on your iPhone to switch Macs.")
                    actionButton("Check again", "retry") { Task { await model.reload() } }
                case .paired:
                    if firstLaunch {
                        Label("iPhone paired", systemImage: "checkmark.circle.fill")
                            .font(.title2.bold()).foregroundStyle(tide).frame(maxWidth: .infinity)
                        firstLaunchLoginStatus
                        actionButton("Done", "done", action: model.finishSetup)
                    } else { paired }
                }
            }
            Color.clear.frame(height: 53).accessibilityHidden(true)
        }
        .background(alignment: .bottom) {
            // Crop the iPhone surface at its crest, preserving the horizontal water geometry.
            OpenWater(phase: phase).frame(height: 220).offset(y: 89)
                .saturation(model.paused ? 0.12 : 1)
                .opacity(model.paused ? 0.4 : model.status.request == nil ? 1 : 0.58)
        }
        .clipped()
        if model.status.active != nil && (model.status.request != nil || model.status.lastSync == nil) {
            Text("Open Ballast on iPhone to finish syncing.").font(.callout).foregroundStyle(.secondary).padding(10)
        }
    }

    private var setup: some View {
        let phase = model.setup.phase
        let cloudReady = [.checkingNetwork, .networkDenied, .networkUnavailable, .ready].contains(phase)
        return VStack(alignment: .leading, spacing: 13) {
            Text("Connect your iPhone").font(.title2.bold())
            permission("iCloud Drive", symbol: "icloud", detail: "Sync pairing and agent permissions.",
                       active: phase == .checkingCloud, done: cloudReady)
            permission("Local Network", symbol: "wifi", detail: "Receive encrypted Health updates directly from your iPhone.",
                       active: phase == .checkingNetwork, done: phase == .ready)
            Group {
                switch phase {
                case .cloudUnavailable:
                    Text("Open Ballast on iPhone and turn on iCloud Drive on both devices. Check Ballast in System Settings → Privacy & Security → Files & Folders.")
                case .networkDenied:
                    Text("Choose Allow in the prompt, or turn on Ballast in System Settings → Privacy & Security → Local Network.")
                case .networkUnavailable:
                    Text("Check your network connection and try again.")
                case .checkingCloud: Text("Allow access to iCloud Drive when asked.")
                case .checkingNetwork: Text("Allow Local Network access when asked.")
                case .ready: Text("Checking for an existing pairing…")
                case .intro: Text("Use the same Apple Account and Wi-Fi on both devices. Choose Allow when asked.")
                }
            }
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if phase == .checkingCloud || phase == .checkingNetwork {
                Button("Cancel", action: model.setup.stop).buttonStyle(.glass).frame(maxWidth: .infinity)
            } else if phase != .ready {
                actionButton(phase == .intro ? "Pair iPhone" : "Try again", "pair", action: model.pair)
            }
        }.padding(.horizontal, 17).padding(.top, 4)
    }

    private func permission(_ title: String, symbol: String, detail: String, active: Bool, done: Bool) -> some View {
        HStack(spacing: 10) {
            Group {
                if active { ProgressView().controlSize(.small) }
                else { Image(systemName: done ? "checkmark.circle.fill" : symbol).font(.title3) }
            }.frame(width: 23).foregroundStyle(tide)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.accessibilityElement(children: .combine)
    }

    private var paired: some View {
        VStack(spacing: 0) {
            Button { page = .agents } label: {
                HStack(spacing: 8) {
                    mark("AgentMark")
                    Text(model.label)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                }.frame(height: 33).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("ripple.agents")
            HStack(spacing: 4) {
                Button { elapsed.toggle() } label: {
                    HStack(spacing: 8) {
                        mark("HealthPulse")
                        Text("Last Health sync").lineLimit(1)
                        Spacer(minLength: 1)
                        timestamp.foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
                    }.frame(height: 33).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(elapsed ? "Show exact time" : "Show elapsed time")
                .accessibilityIdentifier("ripple.time")
                glyph(model.status.request == nil ? "arrow.triangle.2.circlepath" : "xmark.circle",
                      model.status.request == nil ? "Request a fresh iPhone sync" : "Cancel pending sync", "sync") {
                    Task { await model.sync() }
                }.disabled(model.busy || !model.status.enabled)
            }.padding(.trailing, -7)
            if model.status.active != nil && model.login != .enabled {
                loginBanner
            }
            if model.after.running || model.after.result != nil {
                row(model.after.running ? "Reviewing run…" : "View run review", "figure.run", .afterRun)
            }
        }.padding(.horizontal, 17)
    }

    @ViewBuilder private var firstLaunchLoginStatus: some View {
        switch model.login {
        case .enabled:
            intro("Opens at login so agents stay connected. Look for the wave in your menu bar.")
        case .requiresApproval:
            intro("Allow Ballast in Login Items so agents stay connected after restart.")
            Button("Open Login Items") { model.enableLogin() }
                .buttonStyle(.glass).frame(maxWidth: .infinity).padding(.bottom, 6)
                .accessibilityIdentifier("ripple.firstLaunchLogin")
        default:
            if model.loginItem.isInstalled {
                intro("Turn on Open at login so agents stay connected after restart.")
                Button("Turn on Open at login") { model.enableLogin() }
                    .buttonStyle(.glass).frame(maxWidth: .infinity).padding(.bottom, 6)
                    .accessibilityIdentifier("ripple.firstLaunchLogin")
            } else {
                intro("Move Ballast to Applications so it can open at login. Look for the wave in your menu bar.")
            }
        }
    }

    private var loginBanner: some View {
        let needsApproval = model.login == .requiresApproval
        let uninstalled = !needsApproval && !model.loginItem.isInstalled
        let title = needsApproval ? "Allow in Login Items"
            : uninstalled ? "Move to Applications for login"
            : "Open at login is off"
        let symbol = needsApproval ? "exclamationmark.triangle.fill"
            : uninstalled ? "folder.badge.questionmark"
            : "exclamationmark.circle"
        let actionLabel = needsApproval ? "Open" : uninstalled ? "Info" : "Turn on"
        return Button { model.enableLogin() } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .frame(width: 17)
                    .foregroundStyle(needsApproval ? Color.orange : tide)
                    .accessibilityHidden(true)
                Text(title).lineLimit(1)
                Spacer(minLength: 4)
                Text(actionLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(needsApproval ? Color.orange : tide)
            }.frame(height: 30).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("ripple.loginBanner")
    }

    @ViewBuilder private var timestamp: some View {
        if let date = model.status.lastSync {
            if elapsed { Text(date, style: .relative).accessibilityLabel("Elapsed time since sync") }
            else if Calendar.current.isDateInToday(date) {
                Text(date, format: .dateTime.hour().minute()).monospacedDigit()
            } else {
                Text(date, format: .dateTime.month(.abbreviated).day().hour().minute()).font(.caption)
            }
        } else { Text("No sync yet").font(.callout) }
    }

    private func mark(_ image: String) -> some View {
        Image(image).resizable().frame(width: 17, height: 17).foregroundStyle(tide).accessibilityHidden(true)
    }

    private func intro(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity).padding(.horizontal, 19).padding(.vertical, 9)
    }

    private func actionButton(_ title: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.borderedProminent).controlSize(.large)
            .buttonBorderShape(.capsule).frame(maxWidth: .infinity)
            .disabled(model.busy).accessibilityIdentifier("ripple." + id)
    }

    func glyph(_ symbol: String, _ name: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundStyle(scheme == .dark ? Color.white : Color(white: 0.13))
                .frame(width: 32, height: 32).contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(name).help(name).accessibilityIdentifier("ripple." + id)
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 9) {
            switch page {
            case .settings:
                heading("Settings")
                if model.login == .requiresApproval {
                    Button { model.enableLogin() } label: {
                        HStack {
                            Label("Allow in Login Items", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Spacer()
                            Image(systemName: "arrow.up.forward").font(.caption.bold()).foregroundStyle(.secondary)
                        }.frame(minHeight: 24).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("ripple.login")
                    Text("Turn on Ballast in System Settings → Login Items so agents stay connected after restart.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Toggle(isOn: Binding(get: { model.login == .enabled }, set: { _ in model.toggleLogin() })) {
                        Label("Open at login", systemImage: "macwindow")
                    }.toggleStyle(.switch).controlSize(.small).accessibilityIdentifier("ripple.login")
                    if model.login != .enabled {
                        Text(model.loginItem.isInstalled
                             ? "Agents lose MCP access after a restart until you reopen Ballast."
                             : "Move Ballast to Applications to open at login.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if model.status.pairing != nil {
                    row("Paired iPhone", "iphone", .phone)
                    row("Agent access", "person.2", .agents)
                    row("After a run", "figure.run", .afterRun)
                } else { row("Connectors", "puzzlepiece.extension", .clients) }
                Divider()
                row("Quit Ballast", "power", .quit)
            case .phone:
                heading("Paired iPhone", back: .settings)
                Text("Your iPhone manages permissions. Keep both devices on the same network for fresh Health data.")
                Text("Your Mac can use its last encrypted snapshot for up to seven days.").foregroundStyle(.secondary)
                row("Unpair iPhone", "link.badge.minus", .confirmUnpair)
            case .agents:
                heading("Agent access")
                if model.status.grants.isEmpty {
                    Text("On iPhone, open Ballast → Agent access → Add agent. Choose a name and permissions.")
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 9) {
                            ForEach(model.status.grants) { grant in
                                HStack {
                                    Text(grant.agentID).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(grant.allows(.trainingWrite) ? "Read & schedule" : "Read only")
                                        .font(.caption).foregroundStyle(.secondary)
                                }.help(grant.capabilities.map(\.title).sorted().joined(separator: ", "))
                            }
                        }
                    }.frame(height: CGFloat(min(5, model.status.grants.count)) * 27)
                    Text("Manage permissions on iPhone.").font(.callout).foregroundStyle(.secondary)
                }
                Divider()
                row("Connect an agent", "plus", .clients)
            case .clients:
                heading("Connectors", back: model.status.pairing == nil ? .settings : .agents)
                ConnectorView(model: model)
            case .afterRun:
                heading("After a run", back: .settings)
                RunSetup(model: model)
            case .confirmUnpair:
                heading("Unpair iPhone?", back: .phone)
                Text("This stops local access and removes the encrypted copy on this Mac. Your iPhone keeps its data.")
                Button("Unpair", role: .destructive) {
                    Task { await model.reload(.unpair) }
                }.buttonStyle(.glass).accessibilityIdentifier("ripple.unpair")
            case .quit:
                heading("Quit Ballast?", back: .settings)
                Text("Agents on this Mac will lose access until you reopen Ballast.")
                Button("Quit Ballast") { NSApp.terminate(nil) }.buttonStyle(.glass).accessibilityIdentifier("ripple.quit")
            case .home: EmptyView()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func heading(_ title: String, back: Page = .home) -> some View {
        HStack {
            glyph("chevron.left", "Back", "back") { page = back }.glassEffect()
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
        }
    }

    private func row(_ title: String, _ icon: String, _ to: Page) -> some View {
        Button { page = to } label: {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.frame(minHeight: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("ripple.open.\(to)")
    }
}
