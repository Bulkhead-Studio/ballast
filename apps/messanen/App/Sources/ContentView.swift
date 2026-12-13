// Shield-First Home Screen for Messanen (iOS 26/27 Liquid Glass).
// Your live Active Blocking Policy, Blocked Senders, and Recently Flagged spam sit directly on
// Home — no raw prompt TextEditor, no permanent stale chat log, no "Allow" clutter.
// The bottom floating Liquid Glass command bar handles 1-tap offline sender blocking or launches
// a clean, ephemeral AI Tuning session sheet that clears on close and updates Home live on Apply.

import BulkheadCore
import BulkheadUI
import MessanenCore
import SwiftUI

struct ContentView: View {
    @Bindable var store: MessanenStore

    @State private var commandText = ""
    @State private var showTunerSheet = false
    @State private var pendingTunerPrompt: String?
    @State private var showTestSheet = false
    @State private var showSettings = false
    @State private var showBlockSenderAlert = false
    @State private var quickSenderDraft = ""
    @State private var showAllowSenderAlert = false
    @State private var quickAllowDraft = ""
    @FocusState private var isCommandFocused: Bool
    @Namespace private var glassNS

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    headerBar

                    if let error = store.errorMessage {
                        statusBanner(text: error, icon: "exclamationmark.triangle.fill", color: .red)
                    } else if let status = store.statusMessage {
                        statusBanner(
                            text: status,
                            icon: store.isDistilling ? "sparkles" : "checkmark.circle.fill",
                            color: store.isDistilling ? BulkheadPalette.hullSteel : BulkheadPalette.gaugeEmerald
                        )
                    }

                    if !store.flaggedSpamRecords.isEmpty {
                        flaggedInboxCard
                    }

                    activePolicyCard

                    blockedSendersCard

                    rescuedExceptionsCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .contentShape(Rectangle())
            .onTapGesture {
                if isCommandFocused { isCommandFocused = false }
            }
            .safeAreaInset(edge: .bottom) {
                bottomCommandBar
            }
            .navigationBarHidden(true)
            .sheet(isPresented: $showTunerSheet, onDismiss: { pendingTunerPrompt = nil }) {
                PolicyTunerSheet(store: store, initialPrompt: pendingTunerPrompt)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showTestSheet) {
                TestTeachSheet(store: store)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showSettings) {
                SettingsSheet(store: store)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .alert("Block Sender", isPresented: $showBlockSenderAlert) {
                TextField("Sender ID or +972…", text: $quickSenderDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Block", role: .destructive) {
                    store.blockSender(quickSenderDraft)
                    quickSenderDraft = ""
                }
                Button("Cancel", role: .cancel) {
                    quickSenderDraft = ""
                }
            } message: {
                Text("Future SMS from this sender go silently to Spam with zero notifications.")
            }
            .alert("Trust / Rescue Sender", isPresented: $showAllowSenderAlert) {
                TextField("Sender ID or +972…", text: $quickAllowDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Allow") {
                    store.allowSender(quickAllowDraft)
                    quickAllowDraft = ""
                }
                Button("Cancel", role: .cancel) {
                    quickAllowDraft = ""
                }
            } message: {
                Text("Future SMS from this sender always stay in your Inbox and override all spam rules.")
            }
            .sensoryFeedback(.success, trigger: store.pack.compiledAt)
            .sensoryFeedback(.impact(weight: .light), trigger: store.pack.gateMode)
        }
    }

    // MARK: - Top Header & Mode Switch

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(BulkheadVessel.messanen.displayName)
                    .font(.title2.weight(.bold))
                    .lineLimit(1)
                Text("SMS Shield · מסנן")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(BulkheadPalette.hullSteel)
                    .lineLimit(1)
            }
            .minimumScaleFactor(0.85)

            Spacer(minLength: 4)

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(.spring(duration: 0.32, bounce: 0.22)) {
                            let next: GateMode = (store.pack.gateMode == .standard) ? .strictVault : .standard
                            store.setGateMode(next)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: store.pack.gateMode == .strictVault ? "lock.shield.fill" : "shield.lefthalf.filled")
                                .symbolEffect(.bounce, value: store.pack.gateMode)
                            Text(store.pack.gateMode == .strictVault ? "Vault" : "Shield")
                                .lineLimit(1)
                        }
                        .font(.caption.weight(.semibold))
                        .fixedSize()
                    }
                    .buttonStyle(.glass)
                    .tint(store.pack.gateMode == .strictVault ? BulkheadPalette.marineBrass : BulkheadPalette.gaugeEmerald)
                    .glassEffectID("modeBtn", in: glassNS)

                    Button {
                        isCommandFocused = false
                        showTestSheet = true
                    } label: {
                        Image(systemName: "waveform.path.ecg")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel("Test SMS")
                    .glassEffectID("testBtn", in: glassNS)

                    Button {
                        isCommandFocused = false
                        showSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel("Settings")
                    .glassEffectID("settingsBtn", in: glassNS)
                }
            }
        }
    }

    // MARK: - Card 1: Recently Flagged from Messages (Shown Only When Non-Empty)

    private var flaggedInboxCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Flagged Spam (\(store.flaggedSpamRecords.count))", systemImage: "exclamationmark.bubble.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
                Spacer()
                Button {
                    openTuner(with: "Analyze the spam messages I flagged and tighten my filter around them.")
                } label: {
                    Label("Tune Rules", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            }

            VStack(spacing: 8) {
                ForEach(store.flaggedSpamRecords.reversed().prefix(4)) { rec in
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rec.sender.isEmpty ? "Unknown Sender" : rec.sender)
                                .font(.caption.weight(.semibold))
                            if !rec.body.isEmpty {
                                Text(rec.body)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer(minLength: 8)
                        Button {
                            withAnimation(.snappy) {
                                store.removeFeedback(id: rec.id)
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove flagged message")
                    }
                    .padding(10)
                    .background(
                        Color(.tertiarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                }
            }
        }
        .padding(BulkheadMetrics.compactPadding)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous)
        )
    }

    // MARK: - Card 2: Active Blocking Policy (Formatted Markdown Directly on Home)

    private var activePolicyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.headline)
                    .foregroundStyle(BulkheadPalette.gaugeEmerald)
                Text("Active Policy")
                    .font(.headline)
                Spacer()
                Button {
                    openTuner(with: nil)
                } label: {
                    Label("Tune", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }

            MarkdownPolicyView(markdown: store.pack.effectivePolicyMarkdown) { lineIndex in
                withAnimation(.snappy) {
                    store.removePolicyLine(at: lineIndex)
                }
            }
        }
        .padding(BulkheadMetrics.compactPadding)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous)
        )
    }

    // MARK: - Card 3: Blocked Senders (First-Class Sender Control)

    private var blockedSendersCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(
                    "Blocked Senders",
                    systemImage: "hand.raised.fill"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)

                if !store.pack.userBlockedSenders.isEmpty {
                    Text("\(store.pack.userBlockedSenders.count)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.red.opacity(0.13), in: Capsule())
                        .contentTransition(.numericText())
                }

                Spacer()

                Button {
                    isCommandFocused = false
                    showBlockSenderAlert = true
                } label: {
                    Label("Add", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundStyle(.red)
                        .background(Color.red.opacity(0.13), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if store.pack.userBlockedSenders.isEmpty {
                Text("Add any sender ID or +972… to silence all future texts immediately (<1 ms, leetspeak-aware).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(store.pack.userBlockedSenders, id: \.self) { sender in
                        HStack(spacing: 10) {
                            Image(systemName: "person.crop.circle.badge.xmark")
                                .font(.subheadline)
                                .foregroundStyle(.red)
                            Text(sender)
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Button {
                                withAnimation(.snappy) {
                                    store.unblockSender(sender)
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Unblock \(sender)")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            Color(.tertiarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                }
            }
        }
        .padding(BulkheadMetrics.compactPadding)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous)
        )
    }

    // MARK: - Card 4: Trusted / Rescued Senders (1-Tap False-Positive Rescue)

    private var rescuedExceptionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Trusted Senders", systemImage: "checkmark.shield.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(BulkheadPalette.gaugeEmerald)

                if !store.pack.userAllowedSenders.isEmpty {
                    Text("\(store.pack.userAllowedSenders.count)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(BulkheadPalette.gaugeEmerald)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(BulkheadPalette.gaugeEmerald.opacity(0.14), in: Capsule())
                        .contentTransition(.numericText())
                }

                Spacer()

                Button {
                    isCommandFocused = false
                    showAllowSenderAlert = true
                } label: {
                    Label("Allow", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundStyle(BulkheadPalette.gaugeEmerald)
                        .background(BulkheadPalette.gaugeEmerald.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if store.pack.userAllowedSenders.isEmpty {
                Text("Rescued a message in Messages Spam? Add its sender here (or type 'allow Sender') so future texts stay in Inbox.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(store.pack.userAllowedSenders, id: \.self) { sender in
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(BulkheadPalette.gaugeEmerald)
                            Text(sender)
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Button {
                                withAnimation(.snappy) {
                                    store.removeAllowedSender(sender)
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove trusted sender \(sender)")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            Color(.tertiarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                }
            }
        }
        .padding(BulkheadMetrics.compactPadding)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous)
        )
    }

    // MARK: - Floating Liquid Glass Bottom Command Bar

    private var bottomCommandBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                PasteButton(payloadType: String.self) { items in
                    guard let raw = items.first else { return }
                    isCommandFocused = false
                    store.flagPastedSMS(raw)
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.circle)
                .controlSize(.regular)

                TextField("Tune shield, 'block X', or 'allow X'…", text: $commandText)
                    .focused($isCommandFocused)
                    .font(.subheadline)
                    .submitLabel(.send)
                    .onSubmit { handleCommandSubmit() }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: Capsule())

                Button {
                    handleCommandSubmit()
                } label: {
                    Image(systemName: commandText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "sparkles" : "arrow.up")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.glassProminent)
                .accessibilityLabel(commandText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Open AI Tuner" : "Run Command")
                .glassEffectID("commandAction", in: glassNS)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private func handleCommandSubmit() {
        let trimmed = commandText.trimmingCharacters(in: .whitespacesAndNewlines)
        commandText = ""
        isCommandFocused = false

        if trimmed.isEmpty {
            openTuner(with: nil)
            return
        }

        // Direct sender block/allow execute instantaneously right on Home (zero chat needed).
        if let senders = DirectCommandParser.parseBlockSenders(trimmed) {
            withAnimation(.snappy) {
                for s in senders {
                    store.blockSender(s)
                }
            }
            return
        }
        if let senders = DirectCommandParser.parseAllowSenders(trimmed) {
            withAnimation(.snappy) {
                for s in senders {
                    store.allowSender(s)
                }
            }
            return
        }

        // Any natural-language filter tuning launches a fresh ephemeral Tuner Sheet.
        openTuner(with: trimmed)
    }

    private func openTuner(with initialPrompt: String?) {
        isCommandFocused = false
        pendingTunerPrompt = initialPrompt
        showTunerSheet = true
    }

    private func statusBanner(text: String, icon: String, color: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .symbolEffect(.pulse, isActive: store.isDistilling)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }
}
