// BridgeView — The Open water home for Health sync, agents and Watch delivery.
// INVARIANT: A local Health read, an agent grant and Watch confirmation are separate facts.
// WHY: The home shows just the next action. Settings and Activity keep the full controls.
import SwiftUI
import BulkheadHealth

struct BridgeView: View {
    let state: BallastAppState
    @State private var settings = false
    @State private var claim = false
    @State private var pendingRemoval = !(UserDefaults.standard.stringArray(forKey: AccessoryMigration.pendingKey) ?? []).isEmpty
    @State private var confirmRemoval = false

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: 0) {
                        header
                        Spacer(minLength: 36)
                        HealthWaterline(state: state)
                        Spacer(minLength: 54)
                        VStack(spacing: 12) {
                            notices
                            WatchCard(state: state)
                        }
                        .padding(.horizontal, 22)
                        .padding(.bottom, 24)
                    }
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                }
                .scrollIndicators(.hidden)
                .refreshable { await state.refresh() }
            }
            .background { WaterBackdrop().ignoresSafeArea() }
            .navigationTitle("Ballast")
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $settings) { BridgeSettings(state: state) }
            .alert("Ballast", isPresented: Binding(get: { state.statusMessage != nil }, set: { if !$0 { state.statusMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(state.statusMessage ?? "") }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: -4) {
            HStack(spacing: 8) {
                Text("Ballast").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    NavigationLink {
                        BridgeActivity(state: state)
                    } label: {
                        Image(systemName: "clock.arrow.circlepath").frame(width: 48, height: 47)
                    }
                    .accessibilityLabel("Activity")
                    .accessibilityIdentifier("bridge.activity")
                    Button { settings = true } label: {
                        Image(systemName: "slider.horizontal.3").frame(width: 48, height: 47)
                    }
                    .accessibilityLabel("Settings")
                    .accessibilityIdentifier("bridge.settings")
                }
                .buttonStyle(.plain)
                .font(.title3)
                .padding(.horizontal, 3)
                .glassEffect()
            }
            NavigationLink {
                AgentAccessView(state: state)
            } label: {
                HStack(spacing: 5) {
                    Image("AgentMark").resizable().frame(width: 20, height: 20)
                        .foregroundStyle(.tint).accessibilityHidden(true)
                    Text(accessLabel)
                    Image(systemName: "chevron.right").font(.caption2.bold())
                }
                .font(.callout).foregroundStyle(.secondary)
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Manage agent access")
            .accessibilityIdentifier("bridge.access")
        }
        .padding(.horizontal, 24)
        .padding(.top, 10)
    }

    private var accessLabel: String {
        guard state.config.scopes.ballastMCP else { return "MCP off" }
        if state.ownsCalendar && !state.mac.paired { return "Pair a Mac" }
        let count = state.agents.count { $0.expiresAt.map { $0 > .now } ?? true }
        return count == 1 ? "MCP on · 1 agent" : "MCP on · \(count) agents"
    }

    @ViewBuilder private var notices: some View {
        let issues = [state.bridgeError, state.handoffError, state.healthError, state.trainingError,
                      state.waitingForUnlock || state.healthSetup == .locked ? "Sync will resume when you unlock this iPhone." : nil,
                      state.trainingUnreadable > 0 ? "Couldn’t read \(state.trainingUnreadable) requests. They haven’t been applied." : nil,
                      state.isICloudContainer ? nil : "iCloud Drive is unavailable. MCP needs a private container. Reopen Ballast after signing in."].compactMap { $0 }
        if !issues.isEmpty {
            Button { Task { await state.refresh() } } label: {
                HStack {
                    Image(systemName: "exclamationmark.triangle")
                    Text(issues.joined(separator: "\n")).multilineTextAlignment(.leading)
                    Spacer()
                    Text("Retry").bold()
                }
                .font(.footnote).padding(15).frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
            .disabled(state.isSyncing)
        }
        if !state.ownsCalendar {
            Button("Manage on this iPhone", systemImage: "iphone.gen3") { claim = true }
                .buttonStyle(.glass)
                .confirmationDialog("Transfer the calendar and clear agent permissions?", isPresented: $claim, titleVisibility: .visible) {
                    Button("Transfer") { perform { try await state.claimTraining() } }
                }
        }
        if pendingRemoval {
            Button("Finish pending weigh-in undo") { confirmRemoval = true }
                .buttonStyle(.glass)
                .confirmationDialog("Finish removing the weigh-ins previously marked for deletion in Ballast?", isPresented: $confirmRemoval, titleVisibility: .visible) {
                    Button("Finish undo", role: .destructive) {
                        perform { try await AccessoryMigration.finishUndo(); pendingRemoval = false }
                    }
                }
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await operation() }
            catch { state.statusMessage = error.localizedDescription }
        }
    }
}

private struct WaterBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if scheme == .dark {
            LinearGradient(colors: [Color(red: 0.05, green: 0.094, blue: 0.118),
                                    Color(red: 0.043, green: 0.106, blue: 0.133),
                                    Color(red: 0.024, green: 0.063, blue: 0.075)],
                           startPoint: .top, endPoint: .bottom)
                .overlay {
                    EllipticalGradient(colors: [Color(red: 0.14, green: 0.33, blue: 0.32),
                                                Color(red: 0.043, green: 0.19, blue: 0.21), .clear],
                                       center: UnitPoint(x: 0.5, y: 0.47), endRadiusFraction: 0.55)
                }
        } else {
            LinearGradient(colors: [Color(red: 0.969, green: 0.984, blue: 1),
                                    Color(red: 0.89, green: 0.973, blue: 0.988),
                                    Color(red: 0.808, green: 0.914, blue: 0.914),
                                    Color(red: 0.949, green: 0.965, blue: 0.984)],
                           startPoint: UnitPoint(x: 0.4, y: 0), endPoint: UnitPoint(x: 0.6, y: 1))
        }
    }
}
