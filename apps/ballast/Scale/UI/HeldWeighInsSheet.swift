// HeldWeighInsSheet.swift — Quarantine review sheet for unusual weigh-ins held off Apple Health.
// INVARIANT: Keeps Liquid Glass strictly on chrome, header, and empty state; scrolling rows use standard List cells.
// WHY: Lets the user explicitly approve a real weigh-in (writing to Apple Health) or discard a household/guest reading cleanly.

import BulkheadUI
import SwiftUI

struct HeldWeighInsSheet: View {
    @Environment(ScaleEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    @State private var approvingIDs: Set<UUID> = []
    @State private var approvedCount = 0
    @State private var discardedCount = 0
    @State private var showDiscardAllConfirm = false
    @State private var syncErrorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if engine.heldWeighIns.isEmpty {
                    emptyState
                } else {
                    VStack(spacing: 0) {
                        headerChrome
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                            .padding(.bottom, 10)

                        List {
                            ForEach(engine.heldWeighIns) { held in
                                heldRow(held)
                                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                        Button {
                                            approve(held)
                                        } label: {
                                            Label("Sync", systemImage: "checkmark.circle.fill")
                                        }
                                        .tint(BulkheadPalette.gaugeEmerald)
                                    }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        Button(role: .destructive) {
                                            discard(held)
                                        } label: {
                                            Label("Discard", systemImage: "trash")
                                        }
                                    }
                            }
                        }
                        .listStyle(.insetGrouped)
                    }
                }
            }
            .navigationTitle("Held Weigh-Ins")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if engine.heldWeighIns.count > 1 {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Discard All", role: .destructive) {
                            showDiscardAllConfirm = true
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "checkmark")
                    }
                }
            }
            .confirmationDialog(
                "Discard \(engine.heldWeighIns.count) held weigh-ins?",
                isPresented: $showDiscardAllConfirm,
                titleVisibility: .visible
            ) {
                Button("Discard All", role: .destructive) {
                    engine.discardAllHeldWeighIns()
                    discardedCount += 1
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("None of these readings were synced to Apple Health.")
            }
            .alert("Apple Health Sync Failed", isPresented: Binding(
                get: { syncErrorMessage != nil },
                set: { if !$0 { syncErrorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(syncErrorMessage ?? "")
            }
            .sensoryFeedback(.success, trigger: approvedCount)
            .sensoryFeedback(.impact(flexibility: .soft), trigger: discardedCount)
        }
    }

    // MARK: - Liquid Glass Chrome & Empty State

    private var headerChrome: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(BulkheadPalette.marineBrass)

            VStack(alignment: .leading, spacing: 2) {
                Text("\(engine.heldWeighIns.count) Held for Review")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                Text("Not synced to Apple Health · Expires after \(engine.guardSettings.holdExpiryHours) h.")
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(
            .regular.tint(BulkheadPalette.marineBrass.opacity(0.14)),
            in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius - 4, style: .continuous)
        )
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(BulkheadPalette.gaugeEmerald)

            Text("All Clear")
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)

            Text("No unusual weigh-ins waiting for review.")
                .font(.system(size: 13.5, design: .rounded))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 26)
        .glassEffect(
            .regular.tint(BulkheadPalette.gaugeEmerald.opacity(0.10)),
            in: RoundedRectangle(cornerRadius: BulkheadMetrics.cardCornerRadius, style: .continuous)
        )
        .padding(24)
    }

    // MARK: - Standard List Row (No Stacked Glass)

    private func heldRow(_ held: HeldWeighIn) -> some View {
        let preview = BodyComposition.compute(
            weightKg: held.weightKg,
            impedanceOhm: held.impedanceOhm,
            profile: engine.profile
        )
        let isApproving = approvingIDs.contains(held.id)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(held.weightKg, format: .number.precision(.fractionLength(2)))
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Text("kg")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                }

                Text(held.reasonBadgeText)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(BulkheadPalette.marineBrass)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(BulkheadPalette.marineBrass.opacity(0.16), in: Capsule())

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    if held.capturedInBackground {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(BulkheadPalette.marineBrass)
                    }
                    Text(ScaleDashboard.formatCalmTimestamp(held.date))
                        .font(.system(size: 12, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 6) {
                Text(held.reasonDetailText)
                    .font(.system(size: 12, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                if let fat = preview.bodyFatPercent {
                    Text(String(format: "· %.1f%% fat", fat))
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                Button {
                    approve(held)
                } label: {
                    HStack(spacing: 6) {
                        if isApproving {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        Text("Sync")
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(BulkheadPalette.gaugeEmerald)
                .disabled(isApproving)

                Button(role: .destructive) {
                    discard(held)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Discard")
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .disabled(isApproving)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Actions

    private func approve(_ held: HeldWeighIn) {
        guard !approvingIDs.contains(held.id) else { return }
        approvingIDs.insert(held.id)
        Task {
            let ok = await engine.approveHeldWeighIn(held)
            approvingIDs.remove(held.id)
            if ok {
                approvedCount += 1
            } else {
                syncErrorMessage = "Could not write this weigh-in to Apple Health. Check Health permissions and try again."
            }
        }
    }

    private func discard(_ held: HeldWeighIn) {
        engine.discardHeldWeighIn(held)
        discardedCount += 1
    }
}
