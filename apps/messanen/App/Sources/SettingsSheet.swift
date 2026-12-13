// Native iOS Settings sheet: On-Device Apple Intelligence status, Shield Mode,
// Interactive iOS Setup Guide, and zero-network Privacy proof.

import BulkheadUI
import MessanenAI
import MessanenCore
import SwiftUI

struct SettingsSheet: View {
    @Bindable var store: MessanenStore
    @Environment(\.dismiss) private var dismiss

    @State private var showSetupGuide = false

    var body: some View {
        NavigationStack {
            Form {
                onDeviceIntelligenceSection
                gateSection
                iosSetupSection
                privacySection
                resetSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                store.refreshStorageStatus()
            }
            .sheet(isPresented: $showSetupGuide) {
                SetupGuideView(store: store) {
                    showSetupGuide = false
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }

    private var onDeviceIntelligenceSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "apple.intelligence")
                    .font(.title3)
                    .foregroundStyle(AppleIntelligenceBridge.isAvailable ? BulkheadPalette.gaugeEmerald : BulkheadPalette.marineBrass)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Intelligence")
                        .font(.subheadline.weight(.semibold))
                    Text(AppleIntelligenceBridge.availabilityLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: AppleIntelligenceBridge.isAvailable ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(AppleIntelligenceBridge.isAvailable ? BulkheadPalette.gaugeEmerald : BulkheadPalette.marineBrass)
            }
        } header: {
            Text("On-Device Tuner")
        } footer: {
            Text("Runs 100% locally via Apple Foundation Models — zero login, zero API keys, and zero network requests.")
        }
    }

    private var gateSection: some View {
        Section("Shield") {
            Picker("Unknown SMS", selection: Binding(
                get: { store.pack.gateMode },
                set: { store.setGateMode($0) }
            )) {
                Text("Standard").tag(GateMode.standard)
                Text("Strict Vault").tag(GateMode.strictVault)
            }

            Toggle("2FA / OTP Rescue", isOn: Binding(
                get: { store.pack.protectOTPs },
                set: { store.setProtectOTPs($0) }
            ))
        }
    }

    private var iosSetupSection: some View {
        Section("iOS Activation") {
            Button {
                showSetupGuide = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "wand.and.stars")
                        .foregroundStyle(BulkheadPalette.gaugeEmerald)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Interactive Setup Guide")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Text("Enable SMS Shield in Messages Settings")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var privacySection: some View {
        Section {
            packSyncRow
            if let error = store.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            Label("Zero network calls · 0 data collected · 100% on-device", systemImage: "lock.shield.fill")
                .font(.footnote)
            LabeledContent("Compiled Rules", value: "\(store.pack.rules.count)")
                .font(.footnote)
            LabeledContent("Holdout Accuracy", value: "\(store.cvAccuracyPercent)%")
                .font(.footnote)
            LabeledContent("On-Device Model", value: "\(store.packSizeKB) KB")
                .font(.footnote)
        } header: {
            Text("Privacy & Engine")
        } footer: {
            Text("Live SMS filter verdicts log non-PII diagnostics to iOS Console (MessanenFilter · category filter).")
        }
    }

    private var packSyncRow: some View {
        let status = store.storageStatus
        return HStack(spacing: 12) {
            Image(systemName: status.isSharedWithExtension ? "externaldrive.badge.checkmark" : "exclamationmark.triangle.fill")
                .font(.body)
                .foregroundStyle(status.isSharedWithExtension ? BulkheadPalette.gaugeEmerald : .orange)

            VStack(alignment: .leading, spacing: 2) {
                Text(packSyncTitle(status))
                    .font(.subheadline.weight(.semibold))
                Text(packSyncDetail(status))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if !status.isSharedWithExtension {
                Button("Sync") {
                    store.syncPackNow()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func packSyncTitle(_ status: PackStorageStatus) -> String {
        if status.isSharedWithExtension {
            return "App Group Pack Synced"
        }
        switch status.location {
        case .appGroup:
            return "Filter Pack Missing"
        case .localFallback:
            return "Local Fallback Only"
        case .unavailable:
            return "Pack Storage Unavailable"
        }
    }

    private func packSyncDetail(_ status: PackStorageStatus) -> String {
        if status.isSharedWithExtension {
            let kb = max(1, (status.byteCount + 512) / 1024)
            if let modified = status.modifiedAt {
                return "\(kb) KB · \(modified.formatted(date: .abbreviated, time: .shortened))"
            }
            return "\(kb) KB on disk"
        }
        switch status.location {
        case .appGroup:
            return "compiled_pack.json not written yet — extension uses Starter Pack."
        case .localFallback:
            return "App Group unavailable — MessanenFilter cannot read custom rules."
        case .unavailable:
            return "Unable to access shared container."
        }
    }

    private var resetSection: some View {
        Section {
            Button("Reset Starter Shield", role: .destructive) {
                store.resetToStarterPack()
            }
        }
    }
}
