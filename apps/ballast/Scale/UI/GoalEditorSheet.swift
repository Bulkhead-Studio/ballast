// GoalEditorSheet.swift — Tactile Vernier dial editor for Ballast's Weight Goal, Start Date, and Cut/Bulk/Maintain phase.
// INVARIANT: Supports both auto-inferred phase (from Target vs Start Trend) and explicit Cutting/Bulking/Maintenance overrides.
// WHY: Lets OSS users cutting, bulking, or maintaining filter Trends to their exact goal window with honest direction semantics.

import BulkheadUI
import SwiftUI

struct GoalEditorSheet: View {
    @Environment(ScaleEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private static let targetScale = VernierDialScale(
        range: WeightGoal.minTargetKg...WeightGoal.maxTargetKg,
        step: 0.1,
        majorStride: 10,
        halfStride: 5,
        precision: 1
    )

    private static let bandScale = VernierDialScale(
        range: WeightGoal.minMaintenanceBandKg...WeightGoal.maxMaintenanceBandKg,
        step: 0.1,
        majorStride: 5,
        halfStride: 1,
        precision: 1
    )

    @State private var targetWeightKg: Double = 75.0
    @State private var startDate: Date = Calendar.current.startOfDay(for: Date())
    @State private var phasePreference: GoalPhasePreference = .auto
    @State private var maintenanceBandKg: Double = WeightGoal.defaultMaintenanceBandKg
    @State private var referenceStartWeightKg: Double = 75.0

    private func refreshReferenceStartWeight() {
        let analysis = engine.trendAnalysis(for: .weight)
        referenceStartWeightKg = analysis.anchorPoint(near: startDate, maxLookbackDays: 14)?.rollingAverage
            ?? analysis.latestEligiblePoint?.rollingAverage
            ?? targetWeightKg
    }

    private var draftGoal: WeightGoal {
        WeightGoal(
            isEnabled: true,
            targetWeightKg: targetWeightKg,
            startDate: startDate,
            phasePreference: phasePreference,
            maintenanceBandKg: maintenanceBandKg
        )
    }

    private var resolvedPhase: ResolvedGoalPhase {
        draftGoal.resolvedPhase(startWeightKg: referenceStartWeightKg)
    }

    private var phaseTint: Color {
        switch resolvedPhase {
        case .cutting: return BulkheadPalette.gaugeEmerald
        case .bulking: return Color(red: 0.28, green: 0.56, blue: 0.94)
        case .maintenance: return BulkheadPalette.marineBrass
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(spacing: 12) {
                        BulkheadVernierDial(
                            title: "Target Weight",
                            systemImage: "target",
                            value: $targetWeightKg,
                            scale: Self.targetScale,
                            unit: "kg",
                            tint: phaseTint,
                            style: .hero,
                            referenceValue: engine.latestWeighIn?.weightKg
                        )

                        phasePreviewBadge
                    }
                    .padding(16)
                    .glassEffect(.regular.tint(phaseTint.opacity(0.08)), in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                    VStack(alignment: .leading, spacing: 10) {
                        Label("Phase", systemImage: "arrow.up.arrow.down.circle")
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)

                        Picker("Phase", selection: $phasePreference) {
                            ForEach(GoalPhasePreference.allCases) { pref in
                                Text(pref.label).tag(pref)
                            }
                        }
                        .pickerStyle(.segmented)

                        Text(phaseExplanation)
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                    )

                    if resolvedPhase == .maintenance {
                        VStack(spacing: 8) {
                            BulkheadVernierDial(
                                title: "Maintenance Band",
                                systemImage: "plusminus.circle",
                                value: $maintenanceBandKg,
                                scale: Self.bandScale,
                                unit: "kg",
                                tint: BulkheadPalette.marineBrass,
                                style: .compact,
                                customDisplayText: { String(format: "±%.1f kg", $0) }
                            )
                        }
                        .padding(16)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                        )
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    HStack {
                        Label("Start Date", systemImage: "calendar")
                            .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                        Spacer()
                        DatePicker(
                            "Start Date",
                            selection: $startDate,
                            in: ...Date(),
                            displayedComponents: .date
                        )
                        .labelsHidden()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                    )

                    if engine.weightGoal.isEnabled {
                        Button(role: .destructive) {
                            engine.clearWeightGoal()
                            dismiss()
                        } label: {
                            Label("Clear Goal", systemImage: "trash")
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 24)
            }
            .animation(.snappy(duration: 0.25), value: resolvedPhase)
            .navigationTitle(engine.weightGoal.isEnabled ? "Edit Goal" : "Set Goal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        engine.updateWeightGoal(draftGoal)
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                }
            }
            .onAppear {
                if engine.weightGoal.isEnabled {
                    targetWeightKg = Self.targetScale.value(forStep: Self.targetScale.stepIndex(for: engine.weightGoal.targetWeightKg))
                    startDate = engine.weightGoal.startDate
                    phasePreference = engine.weightGoal.phasePreference
                    maintenanceBandKg = Self.bandScale.value(forStep: Self.bandScale.stepIndex(for: engine.weightGoal.maintenanceBandKg))
                } else {
                    let current = engine.latestWeighIn?.weightKg ?? 75.0
                    let defaultTarget = max(WeightGoal.minTargetKg, current - 3.0)
                    targetWeightKg = Self.targetScale.value(forStep: Self.targetScale.stepIndex(for: defaultTarget))
                    startDate = Calendar.current.startOfDay(for: Date())
                    phasePreference = .auto
                    maintenanceBandKg = WeightGoal.defaultMaintenanceBandKg
                }
                refreshReferenceStartWeight()
            }
            .onChange(of: startDate) { _, _ in
                refreshReferenceStartWeight()
            }
        }
    }

    private var phasePreviewBadge: some View {
        let diff = targetWeightKg - referenceStartWeightKg
        let summaryText: String
        switch resolvedPhase {
        case .cutting:
            summaryText = String(format: "Cutting · %.1f kg from %.1f kg", diff, referenceStartWeightKg)
        case .bulking:
            summaryText = String(format: "Bulking · %+.1f kg from %.1f kg", diff, referenceStartWeightKg)
        case .maintenance:
            summaryText = String(format: "Maintenance · %.1f ± %.1f kg", targetWeightKg, maintenanceBandKg)
        }

        return HStack(spacing: 6) {
            Image(systemName: resolvedPhase.symbolName)
                .font(.system(size: 11, weight: .bold))
            Text(summaryText)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .foregroundStyle(phaseTint)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(phaseTint.opacity(colorScheme == .dark ? 0.16 : 0.11), in: Capsule())
    }

    private var phaseExplanation: String {
        switch phasePreference {
        case .auto:
            return "Auto detects Cutting, Bulking, or Maintenance by comparing your target to your trend weight on the start date."
        case .cutting:
            return "Tracks progress downward toward your target and highlights downward momentum."
        case .bulking:
            return "Tracks progress upward toward your target and highlights steady surplus momentum."
        case .maintenance:
            return "Tracks staying comfortably within your ±\(String(format: "%.1f", maintenanceBandKg)) kg target band."
        }
    }
}
