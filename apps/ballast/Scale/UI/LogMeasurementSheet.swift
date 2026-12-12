// LogMeasurementSheet.swift — Tactile Vernier dial manual entry for Apple Health Body Measurements linked to a weigh-in.
// INVARIANT: Only accepts Apple Health-native Body Measurements (Weight, Body Fat %, Waist cm) linked by timestamp/externalUUID.
// WHY: Replaces numeric keypads with 120 Hz machined Vernier ruler dials so Waist and manual weigh-ins take one thumb flick.

import BulkheadUI
import SwiftUI

struct LogMeasurementSheet: View {
    @Environment(ScaleEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    enum EntryMode: String, CaseIterable, Identifiable {
        case attach = "Attach to Weigh-In"
        case manual = "New Weigh-In"
        var id: String { rawValue }
    }

    enum WeightPrecision: String, CaseIterable, Identifiable {
        case scaleStep = "0.05 kg"
        case fineStep = "0.01 kg"
        var id: String { rawValue }

        func dialScale(fineAnchorKg: Double) -> VernierDialScale {
            switch self {
            case .scaleStep:
                return VernierDialScale(range: 20.0...250.0, step: 0.05, majorStride: 20, halfStride: 10, precision: 2)
            case .fineStep:
                // Window 0.01 kg to ±15 kg around the active weight (3,000 steps vs 23,000) for instant scroll-target layout.
                let anchor = min(max(fineAnchorKg.rounded(), 20.0), 250.0)
                let lo = max(20.0, anchor - 15.0)
                let hi = min(250.0, lo + 30.0)
                let adjustedLo = max(20.0, hi - 30.0)
                return VernierDialScale(range: adjustedLo...hi, step: 0.01, majorStride: 10, halfStride: 5, precision: 2)
            }
        }
    }

    private static let fatScale = VernierDialScale(range: 3.0...60.0, step: 0.1, majorStride: 10, halfStride: 5)
    private static let waistScale = VernierDialScale(range: 30.0...220.0, step: 0.1, majorStride: 10, halfStride: 5)

    let preselectedWeighIn: HealthWeighIn?

    @State private var mode: EntryMode
    @State private var weightPrecision: WeightPrecision = .scaleStep
    @State private var fineAnchorKg: Double = 75.0
    @State private var weightKg: Double = 75.00
    @State private var waistCm: Double = 80.0
    @State private var includeBodyFat = false
    @State private var bodyFatPercent: Double = 16.0
    @State private var includeWaistInManual = false
    @State private var updateBallastBodyFat = true
    @State private var date = Date()
    @State private var isSaving = false

    private var liveSmartTapeEstimate: TapeBodyFatEstimate? {
        guard engine.profile.smartBodyFatEnabled else { return nil }
        return SmartBodyFat.estimate(
            waistCm: waistCm,
            heightCm: engine.profile.heightCm,
            sex: engine.profile.sex,
            neckCm: engine.profile.calibrationNeckCm,
            hipCm: engine.profile.calibrationHipCm
        )
    }

    init(attachTo weighIn: HealthWeighIn? = nil, defaultMode: EntryMode = .attach) {
        self.preselectedWeighIn = weighIn
        _mode = State(initialValue: weighIn != nil ? .attach : defaultMode)
    }

    private var targetWeighIn: HealthWeighIn? {
        preselectedWeighIn ?? engine.latestWeighIn
    }

    private var previousWaistCm: Double? {
        targetWeighIn?.waistCm ?? engine.latestWaistEntry?.waistCm
    }

    private var canSave: Bool {
        switch mode {
        case .attach:
            return targetWeighIn != nil && (30.0...220.0).contains(waistCm)
        case .manual:
            guard (20.0...300.0).contains(weightKg) else { return false }
            if includeBodyFat && !(3.0...65.0).contains(bodyFatPercent) { return false }
            if includeWaistInManual && !(30.0...220.0).contains(waistCm) { return false }
            return true
        }
    }

    private var waistTint: Color {
        colorScheme == .light ? Color(red: 0.36, green: 0.32, blue: 0.80) : .indigo
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if preselectedWeighIn == nil && engine.latestWeighIn != nil {
                        Picker("Mode", selection: $mode) {
                            ForEach(EntryMode.allCases) { m in
                                Text(m.rawValue).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    if mode == .attach, let target = targetWeighIn {
                        attachContent(target: target)
                    } else {
                        manualContent
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 24)
            }
            .animation(.snappy(duration: 0.28), value: mode)
            .animation(.snappy(duration: 0.25), value: includeBodyFat)
            .animation(.snappy(duration: 0.25), value: includeWaistInManual)
            .navigationTitle(mode == .attach ? "Attach Measurement" : "Log Measurement")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await save() }
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Image(systemName: "checkmark")
                        }
                    }
                    .disabled(!canSave || isSaving)
                }
            }
            .onAppear {
                if targetWeighIn == nil { mode = .manual }
                if let existing = previousWaistCm {
                    waistCm = Self.waistScale.value(forStep: Self.waistScale.stepIndex(for: existing))
                }
                if let latestW = engine.latestWeighIn?.weightKg {
                    let roundedHundredth = (latestW * 100.0).rounded() / 100.0
                    fineAnchorKg = roundedHundredth.rounded()
                    let isFiveHundredthMultiple = abs((roundedHundredth * 20.0).rounded() - (roundedHundredth * 20.0)) < 1e-4
                    weightPrecision = isFiveHundredthMultiple ? .scaleStep : .fineStep
                    let activeScale = weightPrecision.dialScale(fineAnchorKg: fineAnchorKg)
                    weightKg = activeScale.value(forStep: activeScale.stepIndex(for: roundedHundredth))
                }
                if let latestFat = engine.latestBodyFatPercent {
                    bodyFatPercent = Self.fatScale.value(forStep: Self.fatScale.stepIndex(for: latestFat))
                }
            }
            .onChange(of: weightPrecision) { _, newPrecision in
                if newPrecision == .fineStep {
                    fineAnchorKg = weightKg.rounded()
                }
            }
        }
    }

    // MARK: - Attach Waist Dial Mode

    @ViewBuilder
    private func attachContent(target: HealthWeighIn) -> some View {
        HStack(spacing: 10) {
            Label("Weigh-In", systemImage: "scalemass")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
            Spacer()
            Text(String(format: "%.2f kg · %@", target.weightKg, ScaleDashboard.formatCalmTimestamp(target.date)))
                .font(.system(size: 13.5, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

        VStack(spacing: 12) {
            BulkheadVernierDial(
                title: "Waist Circumference",
                systemImage: "ruler",
                value: $waistCm,
                scale: Self.waistScale,
                unit: "cm",
                tint: waistTint,
                style: .hero,
                referenceValue: previousWaistCm
            )

            if let est = liveSmartTapeEstimate {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .bold))
                    Text(String(format: "Smart Body Fat · %.1f%% (%@)", est.bodyFatPercent, est.method.label))
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(BulkheadPalette.gaugeEmerald)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(BulkheadPalette.gaugeEmerald.opacity(colorScheme == .dark ? 0.16 : 0.11), in: Capsule())
            }
        }
        .padding(16)
        .glassEffect(.regular.tint(waistTint.opacity(0.08)), in: RoundedRectangle(cornerRadius: 22, style: .continuous))

        if target.isOwnedByBallast, let est = liveSmartTapeEstimate {
            Toggle(isOn: $updateBallastBodyFat) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "Update Body Fat to %.1f%%", est.bodyFatPercent))
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                    Text("Updates this Ballast weigh-in's Body Fat & Lean Mass in Apple Health")
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }
            .tint(BulkheadPalette.gaugeEmerald)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }

        Text("Saved to Apple Health Waist Circumference at this weigh-in's exact timestamp.")
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 8)
    }

    // MARK: - Manual Weigh-In Dials Mode

    private var manualContent: some View {
        VStack(spacing: 14) {
            VStack(spacing: 12) {
                BulkheadVernierDial(
                    title: "Weight",
                    systemImage: "scalemass",
                    value: $weightKg,
                    scale: weightPrecision.dialScale(fineAnchorKg: fineAnchorKg),
                    unit: "kg",
                    tint: BulkheadPalette.gaugeEmerald,
                    style: .hero,
                    referenceValue: engine.latestWeighIn?.weightKg
                )

                Picker("Step", selection: $weightPrecision) {
                    ForEach(WeightPrecision.allCases) { p in
                        Text(p.rawValue).tag(p)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 190)
            }
            .padding(16)
            .glassEffect(.regular.tint(BulkheadPalette.gaugeEmerald.opacity(0.08)), in: RoundedRectangle(cornerRadius: 22, style: .continuous))

            optionalDialCard(
                title: "Body Fat",
                systemImage: "percent",
                tint: BulkheadPalette.marineBrass,
                isIncluded: $includeBodyFat
            ) {
                BulkheadVernierDial(
                    title: "Body Fat",
                    systemImage: "percent",
                    value: $bodyFatPercent,
                    scale: Self.fatScale,
                    unit: "%",
                    tint: BulkheadPalette.marineBrass,
                    style: .compact,
                    referenceValue: engine.latestBodyFatPercent
                )
            }

            optionalDialCard(
                title: "Waist",
                systemImage: "ruler",
                tint: waistTint,
                isIncluded: $includeWaistInManual
            ) {
                BulkheadVernierDial(
                    title: "Waist",
                    systemImage: "ruler",
                    value: $waistCm,
                    scale: Self.waistScale,
                    unit: "cm",
                    tint: waistTint,
                    style: .compact,
                    referenceValue: previousWaistCm
                )
            }

            HStack {
                Label("Date", systemImage: "calendar")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                Spacer()
                DatePicker("Date", selection: $date, in: ...Date())
                    .labelsHidden()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )

            Text("BMI and Lean Mass are derived automatically and saved together in Apple Health.")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
        }
    }

    @ViewBuilder
    private func optionalDialCard<Dial: View>(
        title: String,
        systemImage: String,
        tint: Color,
        isIncluded: Binding<Bool>,
        @ViewBuilder dial: () -> Dial
    ) -> some View {
        VStack(spacing: 12) {
            Toggle(isOn: isIncluded) {
                Label(title, systemImage: systemImage)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
            }
            .tint(tint)

            if isIncluded.wrappedValue {
                dial()
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }

        let ok: Bool
        switch mode {
        case .attach:
            guard let target = targetWeighIn else { return }
            let shouldUpdateBF = target.isOwnedByBallast && engine.profile.smartBodyFatEnabled && updateBallastBodyFat
            ok = await engine.attachWaist(waistCm, to: target, updateBallastBodyFat: shouldUpdateBF)
        case .manual:
            let fat = includeBodyFat ? bodyFatPercent : nil
            let waist = includeWaistInManual ? waistCm : nil
            ok = await engine.logManualWeighIn(weightKg: weightKg, bodyFatPercent: fat, waistCm: waist, date: date)
        }
        if ok { dismiss() }
    }
}
