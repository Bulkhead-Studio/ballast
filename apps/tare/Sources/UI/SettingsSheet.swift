// SettingsSheet.swift — OSS-ready Goal, Wrong-Person Guard, Smart Body Fat Calibration, Apple Health Profile, and Welcome Guide.
// INVARIANT: Zero private brand leaks; Apple Health Profile stays calm/synced by default; raw calibration dials live in subpages.
// WHY: Keeps Settings approachable for public OSS users while retaining full anthropometric & BIA calibration control.

import BulkheadUI
import SwiftUI

enum TareOnboarding {
    static let hasSeenKey = "tare.hasSeenWelcome.v1"

    static func config(isPaired: Bool) -> BulkheadOnboardingConfig {
        BulkheadOnboardingConfig(
            appName: "Tare",
            tagline: "Zero-battery Bluetooth scale sync & honest body-trend analytics for Apple Health.",
            symbolName: "scalemass.fill",
            accentColor: BulkheadPalette.gaugeEmerald,
            features: [
                BulkheadOnboardingFeature(
                    icon: "heart.fill",
                    title: "Apple Health Is the Source of Truth",
                    subtitle: "Writes Weight, Body Fat, Lean Mass, BMI, and Waist straight to Apple Health — zero accounts or cloud databases.",
                    tint: .pink
                ),
                BulkheadOnboardingFeature(
                    icon: "bolt.horizontal.circle.fill",
                    title: "0% Idle Battery & Wrong-Person Guard",
                    subtitle: "Wakes silently when you step on, holds unexpected weights locally until approved, and lets you confirm from Lock Screen or Watch.",
                    tint: BulkheadPalette.gaugeEmerald
                ),
                BulkheadOnboardingFeature(
                    icon: "chart.xyaxis.line",
                    title: "Trend Weight, Goals & Weekly Momentum",
                    subtitle: "Filters daily water swings with period-aware trends, locale weekly averages, dieting momentum, and Smart tape-anchored body fat.",
                    tint: Color(red: 0.28, green: 0.56, blue: 0.94)
                )
            ],
            footnote: "100% offline · Zero network entitlements · Open source",
            primaryActionTitle: "Continue",
            secondaryActionTitle: isPaired ? nil : "Pair Bluetooth Scale"
        )
    }
}

struct SettingsSheet: View {
    @Environment(ScaleEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    @State private var showGoalEditor = false
    @State private var showWelcomeGuide = false

    private var activeGoalSummary: String {
        guard engine.weightGoal.isEnabled else { return "Off" }
        let startRef = engine.latestWeighIn?.weightKg ?? engine.weightGoal.targetWeightKg
        let phase = engine.weightGoal.resolvedPhase(startWeightKg: startRef)
        return String(format: "%@ · %.1f kg", phase.shortLabel, engine.weightGoal.targetWeightKg)
    }

    private var profileSummary: String {
        let sexLabel = engine.profile.sex == .male ? "Male" : "Female"
        return "\(Int(engine.profile.heightCm.rounded())) cm · \(engine.profile.ageYears) yr · \(sexLabel)"
    }

    private var smartFatSubtitle: String {
        if let anchor = engine.profile.lastTapeAnchor {
            return String(format: "%@ · %.1f%% anchor", anchor.method.label, anchor.estimatedFatPercent)
        }
        if let est = engine.currentSmartTapeEstimate {
            return String(format: "%@ · %.1f%% ready", est.method.label, est.bodyFatPercent)
        }
        return "Anchors scale consistency to Waist measures"
    }

    private func guardFooterSummary(settings: WeighInGuardSettings, band: WeighInGuardBand?) -> String {
        guard settings.isEnabled else {
            return "Disabled. All stable scale readings sync directly to Apple Health."
        }
        guard let band else {
            return "Activates automatically after your first weigh-in sets a baseline. Held readings expire after \(settings.holdExpiryHours) h."
        }

        var parts: [String] = []
        if settings.confirmAllInBackground {
            parts.append("Background weigh-ins ask on Watch & Lock Screen before syncing")
        } else {
            parts.append(String(
                format: "Auto-syncs %.1f–%.1f kg (±%.1f kg)",
                band.minAcceptedKg,
                band.maxAcceptedKg,
                band.thresholdKg
            ))
        }

        if settings.impedanceGuardEnabled, let z = band.medianImpedanceOhm, let zTol = band.impedanceThresholdOhm {
            parts.append("\(z) ± \(zTol) Ω")
        }
        if settings.proximityGuardEnabled, let rssi = band.medianNearRSSIDbm, let far = band.farRSSIThresholdDbm {
            parts.append("Near \(rssi) dBm (holds < \(far) dBm)")
        }
        if settings.ignoreExtremeOutliers {
            if band.allowsSilentIgnore {
                parts.append(String(format: "Silently drops > ±%.1f kg in background", band.hardIgnoreThresholdKg))
            } else {
                parts.append("Silent drop paused after >30 d gap")
            }
        }
        parts.append("Held suggestions expire after \(settings.holdExpiryHours) h.")
        return parts.joined(separator: " · ")
    }

    var body: some View {
        @Bindable var eng = engine

        NavigationStack {
            Form {
                // Weight Goal
                Section {
                    Button {
                        showGoalEditor = true
                    } label: {
                        HStack {
                            Label("Weight Goal", systemImage: "target")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(activeGoalSummary)
                                .font(.system(.subheadline, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(eng.weightGoal.isEnabled ? BulkheadPalette.gaugeEmerald : .secondary)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                } header: {
                    Label("Goal", systemImage: "flag.checkered")
                } footer: {
                    if eng.weightGoal.isEnabled {
                        Text("Adds a Goal filter to Trends and aligns progress colors with Cutting, Bulking, or Maintenance.")
                    } else {
                        Text("Optional. Without a goal, Tare keeps trend colors strictly neutral.")
                    }
                }

                Section {
                    Toggle("Robust Trends & Outliers", isOn: Binding(
                        get: { eng.outlierSettings.isEnabled },
                        set: eng.setRobustTrendsEnabled
                    ))
                    let count = eng.outlierSettings.manualOverrides.count
                    if count > 0 {
                        Button("Reset \(count) Manual Override\(count == 1 ? "" : "s")") {
                            eng.clearAllOutlierOverrides()
                        }
                    }
                } header: {
                    Label("Outlier-Aware Trends", systemImage: "chart.line.uptrend.xyaxis")
                } footer: {
                    Text("Damp unusual highs and lows. Typical uses the weekly median with 3 or more days. Pace uses the median of trend slopes. Overrides apply to all five measurements for that day on this device. Apple Health stays untouched.")
                }

                // Wrong-Person Weigh-In Guard
                Section {
                    Toggle(isOn: Binding(
                        get: { eng.guardSettings.isEnabled },
                        set: {
                            var s = eng.guardSettings
                            s.isEnabled = $0
                            eng.updateGuardSettings(s)
                        }
                    )) {
                        Label("Hold Unusual Weigh-Ins", systemImage: "exclamationmark.shield.fill")
                    }

                    if eng.guardSettings.isEnabled {
                        Picker("Sensitivity", selection: Binding(
                            get: { eng.guardSettings.sensitivity },
                            set: {
                                var s = eng.guardSettings
                                s.sensitivity = $0
                                eng.updateGuardSettings(s)
                            }
                        )) {
                            ForEach(WeighInGuardSensitivity.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }

                        if eng.guardSettings.sensitivity == .custom {
                            BulkheadVernierDial(
                                title: "Custom Limit",
                                systemImage: "plusminus.circle",
                                value: Binding(
                                    get: { eng.guardSettings.customThresholdKg },
                                    set: {
                                        var s = eng.guardSettings
                                        s.customThresholdKg = ($0 * 2.0).rounded() / 2.0
                                        eng.updateGuardSettings(s)
                                    }
                                ),
                                scale: VernierDialScale(
                                    range: WeighInGuardSettings.minCustomThresholdKg...WeighInGuardSettings.maxCustomThresholdKg,
                                    step: 0.5,
                                    majorStride: 2,
                                    halfStride: 1
                                ),
                                unit: "kg",
                                tint: BulkheadPalette.marineBrass,
                                style: .compact,
                                customDisplayText: { String(format: "±%.1f kg", $0) }
                            )
                            .padding(.vertical, 4)
                        }

                        Toggle(isOn: Binding(
                            get: { eng.guardSettings.ignoreExtremeOutliers },
                            set: {
                                var s = eng.guardSettings
                                s.ignoreExtremeOutliers = $0
                                eng.updateGuardSettings(s)
                            }
                        )) {
                            Label("Ignore >10% Outliers", systemImage: "eye.slash")
                        }

                        Toggle(isOn: Binding(
                            get: { eng.guardSettings.impedanceGuardEnabled },
                            set: {
                                var s = eng.guardSettings
                                s.impedanceGuardEnabled = $0
                                eng.updateGuardSettings(s)
                            }
                        )) {
                            Label("Impedance Guard (Ω)", systemImage: "waveform.path.ecg")
                        }

                        Toggle(isOn: Binding(
                            get: { eng.guardSettings.proximityGuardEnabled },
                            set: {
                                var s = eng.guardSettings
                                s.proximityGuardEnabled = $0
                                eng.updateGuardSettings(s)
                            }
                        )) {
                            Label("Adaptive BLE Proximity", systemImage: "dot.radiowaves.left.and.right")
                        }

                        Toggle(isOn: Binding(
                            get: { eng.guardSettings.confirmAllInBackground },
                            set: {
                                var s = eng.guardSettings
                                s.confirmAllInBackground = $0
                                eng.updateGuardSettings(s)
                            }
                        )) {
                            Label("Confirm All in Background", systemImage: "applewatch.radiowaves.left.and.right")
                        }
                    }
                } header: {
                    Label("Wrong-Person Guard", systemImage: "shield.lefthalf.filled")
                } footer: {
                    Text(guardFooterSummary(settings: eng.guardSettings, band: eng.currentGuardBand))
                }

                // Body Fat & Smart Tape Calibration
                Section {
                    Toggle(isOn: Binding(
                        get: { eng.profile.smartBodyFatEnabled },
                        set: { enabled in
                            var p = eng.profile
                            p.smartBodyFatEnabled = enabled
                            eng.updateProfile(p)
                            if enabled {
                                _ = eng.applySmartBodyFatAnchor()
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("Smart Body Fat", systemImage: "sparkles")
                            Text(smartFatSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    NavigationLink {
                        BodyFatCalibrationView()
                    } label: {
                        HStack {
                            Label("Calibration & Formula", systemImage: "dial.medium")
                            Spacer()
                            Text(eng.profile.formula.label)
                                .font(.system(.subheadline, design: .rounded))
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Label("Body Fat", systemImage: "percent")
                } footer: {
                    Text("Smart Body Fat combines your scale's day-to-day impedance consistency with periodic tape measurements for accurate absolute tracking.")
                }

                // Calm Apple Health Profile (auto-synced; overrides tucked inside subpage)
                Section {
                    NavigationLink {
                        HealthProfileOverridesView()
                    } label: {
                        HStack {
                            Label("Apple Health Profile", systemImage: "heart.text.square")
                            Spacer()
                            Text(profileSummary)
                                .font(.system(.footnote, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Label("Profile", systemImage: "person.fill")
                } footer: {
                    Text("Height, age, and biological sex sync automatically from Apple Health.")
                }

                // Scale & Diagnostics
                Section {
                    LabeledContent("Driver", value: eng.driverName)
                    if let mac = eng.scaleMAC {
                        LabeledContent("MAC", value: mac)
                            .font(.system(.footnote, design: .monospaced))
                    }
                    if let diag = eng.lastImpedanceDiagnostic {
                        LabeledContent("Last Impedance", value: "\(diag.impedanceOhm) Ω")
                            .font(.system(.footnote, design: .monospaced))
                    }
                    if let rssi = eng.lastRSSIDbm {
                        LabeledContent("Last Signal", value: "\(rssi) dBm")
                            .font(.system(.footnote, design: .monospaced))
                    }
                    if eng.isPaired {
                        Button(role: .destructive) {
                            eng.forgetScale()
                            dismiss()
                        } label: {
                            Label("Forget Scale", systemImage: "trash")
                        }
                    }
                } header: {
                    Label("Scale", systemImage: "scalemass")
                }

                // About & Welcome Guide
                Section {
                    Button {
                        showWelcomeGuide = true
                    } label: {
                        Label("Welcome Guide", systemImage: "hand.wave")
                    }
                } header: {
                    Label("About", systemImage: "info.circle")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "checkmark")
                    }
                }
            }
            .sheet(isPresented: $showGoalEditor) {
                GoalEditorSheet()
                    .presentationDetents([.large])
            }
            .sheet(isPresented: $showWelcomeGuide) {
                BulkheadOnboardingSheet(
                    config: TareOnboarding.config(isPaired: engine.isPaired),
                    onPrimaryAction: {},
                    onSecondaryAction: engine.isPaired ? nil : {
                        dismiss()
                        engine.startPairing()
                    }
                )
            }
        }
    }
}

// MARK: - Body Fat Calibration & Smart Tape Subpage

private struct BodyFatCalibrationView: View {
    @Environment(ScaleEngine.self) private var engine

    private static let neckScale = VernierDialScale(range: 25.0...60.0, step: 0.1, majorStride: 10, halfStride: 5)
    private static let hipScale = VernierDialScale(range: 60.0...160.0, step: 0.1, majorStride: 10, halfStride: 5)

    var body: some View {
        @Bindable var eng = engine

        Form {
            Section {
                Toggle(isOn: Binding(
                    get: { eng.profile.isAthlete },
                    set: { var p = eng.profile; p.isAthlete = $0; eng.updateProfile(p) }
                )) {
                    Label("Athlete Mode", systemImage: "figure.run")
                }

                Picker("Formula", selection: Binding(
                    get: { eng.profile.formula },
                    set: { var p = eng.profile; p.formula = $0; eng.updateProfile(p) }
                )) {
                    ForEach(BodyFatFormula.allCases) { f in
                        Text(f.label).tag(f)
                    }
                }
            } header: {
                Text("BIA Engine")
            } footer: {
                if let learned = eng.profile.learnedBaseline, eng.profile.formula == .learned {
                    Text("Uses a personal curve fitted on-device from \(learned.sampleCount) Apple Health records so readings stay continuous with your history.")
                } else {
                    Text("Standard BIA computes body fat directly from raw scale impedance using your Apple Health profile.")
                }
            }

            // Smart Tape Calibration (U.S. Navy when Neck[+Hip] entered, RFM fallback with Waist+Height only)
            Section {
                if let waist = eng.latestWaistEntry {
                    LabeledContent("Latest Waist (Apple Health)") {
                        Text(String(format: "%.1f cm", waist.waistCm))
                            .monospacedDigit()
                    }
                } else {
                    LabeledContent("Latest Waist (Apple Health)", value: "Not logged yet")
                }

                Toggle(isOn: Binding(
                    get: { eng.profile.calibrationNeckCm != nil },
                    set: { include in
                        var p = eng.profile
                        p.calibrationNeckCm = include ? (p.calibrationNeckCm ?? (p.sex == .male ? 38.0 : 33.0)) : nil
                        eng.updateProfile(p)
                        if p.smartBodyFatEnabled { _ = eng.applySmartBodyFatAnchor() }
                    }
                )) {
                    Label("Include Neck (U.S. Navy)", systemImage: "ruler")
                }

                if let neck = eng.profile.calibrationNeckCm {
                    BulkheadVernierDial(
                        title: "Neck",
                        systemImage: "ruler",
                        value: Binding(
                            get: { neck },
                            set: {
                                var p = eng.profile
                                p.calibrationNeckCm = ($0 * 10.0).rounded() / 10.0
                                eng.updateProfile(p)
                            }
                        ),
                        scale: Self.neckScale,
                        unit: "cm",
                        tint: .indigo,
                        style: .compact
                    )
                    .padding(.vertical, 4)
                }

                if eng.profile.sex == .female {
                    Toggle(isOn: Binding(
                        get: { eng.profile.calibrationHipCm != nil },
                        set: { include in
                            var p = eng.profile
                            p.calibrationHipCm = include ? (p.calibrationHipCm ?? 96.0) : nil
                            eng.updateProfile(p)
                            if p.smartBodyFatEnabled { _ = eng.applySmartBodyFatAnchor() }
                        }
                    )) {
                        Label("Include Hip (U.S. Navy)", systemImage: "ruler")
                    }

                    if let hip = eng.profile.calibrationHipCm {
                        BulkheadVernierDial(
                            title: "Hip",
                            systemImage: "ruler",
                            value: Binding(
                                get: { hip },
                                set: {
                                    var p = eng.profile
                                    p.calibrationHipCm = ($0 * 10.0).rounded() / 10.0
                                    eng.updateProfile(p)
                                }
                            ),
                            scale: Self.hipScale,
                            unit: "cm",
                            tint: .indigo,
                            style: .compact
                        )
                        .padding(.vertical, 4)
                    }
                }

                if let est = eng.currentSmartTapeEstimate {
                    LabeledContent("Estimated Body Fat (\(est.method.label))") {
                        Text(String(format: "%.1f%%", est.bodyFatPercent))
                            .font(.system(.body, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(BulkheadPalette.gaugeEmerald)
                    }

                    Button {
                        _ = eng.applySmartBodyFatAnchor()
                    } label: {
                        Label("Anchor Scale to Tape Now", systemImage: "sparkles")
                    }
                }
            } header: {
                Text("Smart Tape Calibration")
            } footer: {
                Text("Apple Health stores Waist Circumference natively; optional Neck\(eng.profile.sex == .female ? " and Hip" : "") values stay local as calibration constants for the U.S. Navy formula. Without Neck, Smart Body Fat uses Apple Health-only RFM (Waist + Height).")
            }

            // Manual Offset & Apple Health Continuity
            Section {
                if let suggestion = eng.suggestedExternalCalibration {
                    Button {
                        eng.applyExternalCalibration()
                    } label: {
                        HStack {
                            Label(
                                String(format: "Align to History (%.1f%%)", suggestion.targetFat),
                                systemImage: "wand.and.stars"
                            )
                            Spacer()
                            Text(String(format: "%+.1f%%", suggestion.newOffset))
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let ext = eng.audit.latestExternalFat, eng.lastImpedanceDiagnostic == nil {
                    Button {
                        eng.applyExternalCalibration()
                    } label: {
                        HStack {
                            Label(
                                String(format: "Auto-Align to History (%.1f%%)", ext.fatPercent),
                                systemImage: "wand.and.stars"
                            )
                            Spacer()
                            Text(eng.pendingTargetFatPercent != nil ? "Armed" : "Next weigh-in")
                                .font(.system(.footnote, design: .rounded))
                                .foregroundStyle(BulkheadPalette.gaugeEmerald)
                        }
                    }
                }

                BulkheadVernierDial(
                    title: "Manual Offset",
                    systemImage: "dial.medium",
                    value: Binding(
                        get: { eng.profile.bodyFatOffsetPercent },
                        set: {
                            var p = eng.profile
                            p.bodyFatOffsetPercent = ($0 * 10).rounded() / 10
                            p.hasCalibratedBaseline = true
                            eng.updateProfile(p)
                        }
                    ),
                    scale: VernierDialScale(range: -15.0...15.0, step: 0.1, majorStride: 10, halfStride: 5),
                    unit: "%",
                    tint: BulkheadPalette.marineBrass,
                    style: .compact,
                    showsSign: true
                )
                .padding(.vertical, 4)
            } header: {
                Text("Offset & Continuity")
            } footer: {
                Text("Shifts scale BIA output to match a DXA scan, tape anchor, or prior Apple Health history.")
            }
        }
        .navigationTitle("Body Fat Calibration")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Apple Health Profile & Optional Manual Overrides

private struct HealthProfileOverridesView: View {
    @Environment(ScaleEngine.self) private var engine
    @State private var showManualOverrides = false

    var body: some View {
        @Bindable var eng = engine

        Form {
            Section {
                LabeledContent("Height", value: "\(Int(eng.profile.heightCm.rounded())) cm")
                LabeledContent("Age", value: "\(eng.profile.ageYears) yr")
                LabeledContent("Biological Sex", value: eng.profile.sex == .male ? "Male" : "Female")

                Button {
                    Task { await eng.bootstrapOnActive(force: true) }
                } label: {
                    Label("Refresh from Apple Health", systemImage: "arrow.clockwise")
                }
            } header: {
                Text("Synced from Apple Health")
            } footer: {
                Text("Update these in the Health app under Health Details. Tare uses them for BMI and BIA calculations.")
            }

            Section {
                DisclosureGroup("Manual Overrides", isExpanded: $showManualOverrides) {
                    BulkheadVernierDial(
                        title: "Height",
                        systemImage: "ruler",
                        value: Binding(
                            get: { eng.profile.heightCm.rounded() },
                            set: { var p = eng.profile; p.heightCm = $0.rounded(); eng.updateProfile(p) }
                        ),
                        scale: VernierDialScale(range: 120...220, step: 1, majorStride: 10, halfStride: 5),
                        unit: "cm",
                        tint: BulkheadPalette.gaugeEmerald,
                        style: .compact
                    )
                    .padding(.vertical, 4)

                    BulkheadVernierDial(
                        title: "Age",
                        systemImage: "calendar",
                        value: Binding(
                            get: { Double(eng.profile.ageYears) },
                            set: { var p = eng.profile; p.ageYears = Int($0.rounded()); eng.updateProfile(p) }
                        ),
                        scale: VernierDialScale(range: 12...100, step: 1, majorStride: 10, halfStride: 5),
                        unit: "yr",
                        tint: BulkheadPalette.hullSteel,
                        style: .compact
                    )
                    .padding(.vertical, 4)

                    Picker("Biological Sex", selection: Binding(
                        get: { eng.profile.sex },
                        set: { var p = eng.profile; p.sex = $0; eng.updateProfile(p) }
                    )) {
                        Text("Male").tag(BiologicalSexChoice.male)
                        Text("Female").tag(BiologicalSexChoice.female)
                    }
                    .pickerStyle(.segmented)
                }
            } footer: {
                Text("Only needed if you prefer not to share Health Details with Tare.")
            }

            if !eng.audit.sources.isEmpty {
                Section {
                    NavigationLink {
                        HealthDataSourcesView()
                    } label: {
                        HStack {
                            Label("Data Sources", systemImage: "heart.fill")
                            Spacer()
                            Text("\(eng.audit.totalWeighIns) records")
                                .font(.system(.footnote, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Archive")
                }
            }
        }
        .navigationTitle("Apple Health Profile")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct HealthDataSourcesView: View {
    @Environment(ScaleEngine.self) private var engine

    private static let spanFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .none
        return fmt
    }()

    var body: some View {
        List(engine.audit.sources) { src in
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(src.name)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                    let start = Self.spanFormatter.string(from: src.earliestDate)
                    let end = Self.spanFormatter.string(from: src.latestDate)
                    Text(start == end ? start : "\(start) – \(end)")
                        .font(.system(size: 12, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(src.weightCount) weight")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("\(src.fatCount) fat · \(src.waistCount) waist")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(src.fatCount > 0 ? Color.secondary : BulkheadPalette.marineBrass)
                        .monospacedDigit()
                }
            }
            .padding(.vertical, 2)
        }
        .navigationTitle("Data Sources")
        .navigationBarTitleDisplayMode(.inline)
    }
}
