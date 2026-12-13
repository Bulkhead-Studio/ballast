// Ephemeral AI Policy Tuner Sheet — opens fresh for each tuning session (never accumulates
// stale permanent chat history), grounded in the user's current policy and flagged spam,
// and auto-dismisses back to the updated Shield home screen when Apply to Shield succeeds.

import BulkheadUI
import MessanenCore
import SwiftUI

struct PolicyTunerSheet: View {
    @Bindable var store: MessanenStore
    let initialPrompt: String?

    @Environment(\.dismiss) private var dismiss
    @State private var draftText = ""
    @State private var didDispatchInitial = false
    @FocusState private var isFocused: Bool
    @Namespace private var glassNS

    private var quickSuggestions: [(title: String, icon: String, message: String)] {
        if !store.flaggedSpamRecords.isEmpty {
            return [
                ("Tune from flagged", "sparkles", "Analyze the spam messages I flagged and tighten my filter around them."),
                ("Car insurance", "car.fill", "Block car insurance quote offers and renewal promos."),
                ("Political blasts", "megaphone.fill", "Make sure political campaigns and election blasts are blocked."),
            ]
        }
        return [
            ("Political blasts", "megaphone.fill", "Block political campaigns and election blasts."),
            ("Loans & tax", "banknote", "Block loan offers, credit promos, and tax refund spam."),
            ("Car insurance", "car.fill", "Block car insurance quote offers and renewal promos."),
            ("Retail sales", "tag.fill", "Block store sales, club promos, and discount blasts."),
        ]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let error = store.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(store.tunerMessages) { msg in
                                bubble(for: msg)
                                    .id(msg.id)
                            }

                            if store.isThinking {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("Thinking · Apple Intelligence")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(
                                    Color(.secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                                )
                                .id("thinking")
                            }
                        }
                        .padding(16)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .contentShape(Rectangle())
                    .onTapGesture { isFocused = false }
                    .onChange(of: store.tunerMessages.count) { _, _ in
                        if let last = store.tunerMessages.last {
                            withAnimation(.snappy) { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                    .onChange(of: store.isThinking) { _, thinking in
                        if thinking {
                            withAnimation(.snappy) { proxy.scrollTo("thinking", anchor: .bottom) }
                        }
                    }
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                composerBar
            }
            .navigationTitle("Tune Shield")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear") {
                        store.startFreshTunerSession()
                    }
                    .disabled(store.isThinking || store.isDistilling)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        isFocused = false
                        dismiss()
                    }
                }
            }
            .task {
                store.startFreshTunerSession()
                if !didDispatchInitial,
                   let initial = initialPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !initial.isEmpty
                {
                    didDispatchInitial = true
                    await store.sendTunerMessage(initial)
                }
            }
        }
    }

    @ViewBuilder
    private func bubble(for message: PolicyChatMessage) -> some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 44)
                Text(message.text)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                inlineMarkdown(message.text)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                if let proposal = message.proposal {
                    proposalCard(proposal, messageID: message.id)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous)
            )
        }
    }

    private func proposalCard(_ proposal: PolicyProposal, messageID: UUID) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(BulkheadPalette.marineBrass)
                Text(proposal.summary)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
            }

            if !proposal.policyMarkdown.isEmpty {
                MarkdownPolicyView(markdown: proposal.policyMarkdown, compact: true)
            }

            if !proposal.addBlockSenders.isEmpty || !proposal.addAllowSenders.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(proposal.addBlockSenders, id: \.self) { sender in
                            Label(sender, systemImage: "hand.raised.fill")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .foregroundStyle(.red)
                                .background(Color.red.opacity(0.12), in: Capsule())
                        }
                        ForEach(proposal.addAllowSenders, id: \.self) { sender in
                            Label(sender, systemImage: "checkmark.shield.fill")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .foregroundStyle(BulkheadPalette.gaugeEmerald)
                                .background(BulkheadPalette.gaugeEmerald.opacity(0.14), in: Capsule())
                        }
                    }
                }
            }

            Button {
                Task {
                    let applied = await store.applyProposal(messageID: messageID)
                    if applied {
                        dismiss()
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if store.isDistilling {
                        ProgressView().controlSize(.small)
                        Text("Compiling Shield…")
                    } else {
                        Image(systemName: "checkmark.shield.fill")
                        Text("Apply to Shield")
                    }
                }
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
            }
            .buttonStyle(.glassProminent)
            .disabled(store.isDistilling || proposal.applied)
        }
        .padding(12)
        .background(
            Color(.tertiarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: BulkheadMetrics.compactPadding, style: .continuous)
        )
    }

    private var composerBar: some View {
        VStack(spacing: 8) {
            if store.tunerMessages.count <= 1 && !isFocused {
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(quickSuggestions, id: \.title) { item in
                                Button {
                                    Task { await store.sendTunerMessage(item.message) }
                                } label: {
                                    Label(item.title, systemImage: item.icon)
                                        .font(.caption.weight(.medium))
                                }
                                .buttonStyle(.glass)
                                .disabled(store.isThinking || store.isDistilling)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 2)
                    }
                }
            }

            GlassEffectContainer(spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("Describe what to block…", text: $draftText, axis: .vertical)
                        .focused($isFocused)
                        .font(.subheadline)
                        .lineLimit(1...4)
                        .submitLabel(.send)
                        .onSubmit { sendDraft() }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                    Button {
                        sendDraft()
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.subheadline.weight(.bold))
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.isThinking || store.isDistilling)
                    .accessibilityLabel("Send")
                    .glassEffectID("tunerSend", in: glassNS)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }
        }
        .padding(.top, 6)
    }

    private func sendDraft() {
        let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        draftText = ""
        isFocused = false
        Task { await store.sendTunerMessage(trimmed) }
    }

    private func inlineMarkdown(_ raw: String) -> Text {
        if let attr = try? AttributedString(
            markdown: raw,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attr)
        }
        return Text(raw)
    }
}
