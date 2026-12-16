// MacPairingView — Verify the pairing code on the managing phone and its Mac.
// INVARIANT: Pairing never adds an agent or changes its permissions.
// WHY: Sharing an Apple Account does not by itself select a trusted Mac.
import SwiftUI
import BulkheadHealth

struct MacPairingView: View {
    let state: BallastAppState
    @State private var confirmUnpair = false

    var body: some View {
        List {
            switch state.mac.link {
            case .unpaired:
                Section {
                    Text("Open Ballast on your Mac and choose Pair iPhone. Sign in to the same Apple Account on both devices.")
                    checkAgain
                }
            case .invitation(let invite):
                let code = invite.code
                Section {
                    VStack(spacing: 14) {
                        Image(systemName: "macbook").font(.largeTitle).foregroundStyle(.tint)
                        Text("Check the code on your Mac.")
                        Text(code).font(.largeTitle.bold().monospacedDigit()).tracking(4)
                            .accessibilityLabel(code.map(String.init).joined(separator: " "))
                        Button("Codes match") { Task { await state.changeMacPairing(code: code) } }
                            .buttonStyle(.glassProminent)
                            .accessibilityIdentifier("bridge.mac.confirm")
                    }
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 12)
                } footer: {
                    Text("Confirm only if the codes match. This Mac will receive Health snapshots for your approved agents.")
                }
            case .otherDevice:
                Section {
                    Text("Another iPhone is paired. Unpair it from Ballast on the Mac to switch phones.")
                    checkAgain
                }
            case .paired:
                Section {
                    Label("Mac paired", systemImage: "checkmark.circle")
                    if let sent = state.mac.delivered {
                        LabeledContent("Last Health sync sent") {
                            Text(sent, format: .dateTime.month().day().hour().minute())
                        }
                    }
                    if state.waitingForUnlock || state.healthSetup == .locked {
                        Text("Unlock this iPhone to resume syncing.")
                    } else if !state.isConnected {
                        Text("Connect Apple Health on the Ballast home screen.")
                    } else if state.mac.isSending || state.isSyncing {
                        HStack { ProgressView(); Text("Syncing…") }
                    } else {
                        Button("Sync now") { Task { await state.syncNow() } }
                            .accessibilityIdentifier("bridge.mac.sync")
                    }
                } footer: {
                    Text("Keep both devices on the same network. A locked iPhone can delay a new Health read.")
                }
                Section {
                    Button("Unpair Mac", role: .destructive) { confirmUnpair = true }
                        .accessibilityIdentifier("bridge.mac.unpair")
                        .confirmationDialog("Unpair this Mac?", isPresented: $confirmUnpair, titleVisibility: .visible) {
                            Button("Unpair", role: .destructive) { Task { await state.changeMacPairing(code: nil) } }
                        } message: {
                            Text("Access stops when the change reaches your Mac. Your agent permissions stay on this iPhone.")
                        }
                }
            }
            if let issue = state.mac.issue {
                Section { Text(issue).foregroundStyle(.secondary) }
            }
        }
        .disabled(state.mac.changing || state.isSaving || !state.ownsCalendar || !state.config.scopes.ballastMCP)
        .navigationTitle(state.mac.paired ? "Paired Mac" : "Pair a Mac")
        .navigationBarTitleDisplayMode(.inline)
        .task { await state.checkMac(retry: false) }
    }

    private var checkAgain: some View {
        Button("Check again") { Task { await state.checkMac() } }
            .accessibilityIdentifier("bridge.mac.check")
    }
}
