// MorningBriefSheet — Visual morning readiness snapshot with optional bounded follow-up.
// INVARIANT: Discard any ephemeral question and answer on dismissal; zero raw backend enum chrome.
// WHY: Replaces a bare text Form with an immediate visual morning instrument panel matching Today's cockpit.

import SwiftUI
import BulkheadHealth
import BulkheadUI

struct MorningBriefSheet: View {
    @Bindable var state: BallastAppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var question = ""
    @State private var answer: BallastEphemeralAnswer?
    @State private var isThinking = false

    private var quickPrompts: [String] {
        var questions: [String] = []
        if state.features.training {
            questions.append("What is planned for my next session?")
            questions.append("How did the last session compare with the plan?")
        }
        if state.features.nutrition == .points {
            questions.append("How do I estimate portions in a mixed meal?")
        }
        if state.features.recovery && state.config.aiMode != .chatGPT {
            questions.append("Which readings affected my recovery today?")
            if state.config.scopes.journal { questions.append("How do my habits relate to my sleep?") }
        }
        return questions
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let cockpit = state.cockpit, state.features.recovery {
                        readinessStrip(cockpit)
                        targetCard(cockpit)
                        if let drivers = state.recoveryExplanation?.drivers ?? cockpit.recovery?.drivers, !drivers.isEmpty {
                            DivergingImpactBarChart(
                                drivers: Array(drivers.prefix(4)),
                                metricTitle: { DailyDetailSheet.shortMetricName($0) },
                                metricIcon: { DailyDetailSheet.metricIcon($0) }
                            )
                        }
                    }

                    if let brief = state.morningBrief, state.features.recovery {
                        briefCalloutCard(brief)
                    }

                    if state.inAppAgentEnabled {
                        assistantSection
                    }
                }
                .padding(16)
            }
            .background(BallastTheme.canvas(for: scheme))
            .onDisappear { state.assistantTask?.cancel() }
            .navigationTitle(state.inAppAgentEnabled ? "Ask Ballast" : "Morning Brief")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private func readinessStrip(_ cockpit: BallastCockpitSnapshot) -> some View {
        let seafoam = BallastTheme.seafoam(for: scheme)
        let blue = BallastTheme.steelBlue(for: scheme)
        let brass = BallastTheme.brass(for: scheme)
        let coral = BallastTheme.coral(for: scheme)
        let recTint: Color = switch cockpit.recovery?.band {
        case .green: seafoam
        case .yellow: brass
        case .red: coral
        case nil: .secondary
        }
        let energyTint: Color = cockpit.energyBank.currentLevel >= 65
            ? seafoam
            : (cockpit.energyBank.currentLevel >= 35 ? brass : coral)
        let sleepMins = Int(((cockpit.sleep?.totalHours ?? 0) * 60).rounded())

        return HStack(spacing: 10) {
            miniGauge(
                title: "Recovery",
                value: cockpit.recovery.map { "\($0.score)%" } ?? "—",
                progress: Double(cockpit.recovery?.score ?? 0) / 100.0,
                tint: recTint
            )
            miniGauge(
                title: "Sleep",
                value: cockpit.sleep == nil ? "—" : "\(sleepMins / 60)h \(sleepMins % 60)m",
                progress: Double(cockpit.sleep?.score ?? 0) / 100.0,
                tint: blue
            )
            miniGauge(
                title: "Energy",
                value: "\(cockpit.energyBank.currentLevel)%",
                progress: Double(cockpit.energyBank.currentLevel) / 100.0,
                tint: energyTint
            )
        }
    }

    private func miniGauge(title: String, value: String, progress: Double, tint: Color) -> some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(scheme == .dark ? 0.12 : 0.08), lineWidth: 5)
                Circle()
                    .trim(from: 0, to: max(0, min(1, progress)))
                    .stroke(tint, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(value)
                    .font(.system(.footnote, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .padding(.horizontal, 8)
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .frame(width: 72, height: 72)

            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .ballastCard(cornerRadius: 18, padding: 12)
    }

    private func targetCard(_ cockpit: BallastCockpitSnapshot) -> some View {
        let strain = cockpit.strain
        let range = strain.targetRange
        let brass = BallastTheme.brass(for: scheme)
        let seafoam = BallastTheme.seafoam(for: scheme)
        let coral = BallastTheme.coral(for: scheme)

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Today’s Strain Target", systemImage: "flame.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(brass)
                Spacer()
                Text(String(format: "%.1f / %.1f–%.1f", strain.whoopScale, range.minWhoopScale, range.maxWhoopScale))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            TargetZoneGaugeBar(
                valueFraction: strain.whoopScale / 21.0,
                zoneRange: (range.minWhoopScale / 21.0)...(range.maxWhoopScale / 21.0),
                tint: strain.whoopScale > range.maxWhoopScale ? coral : (strain.whoopScale >= range.minWhoopScale ? seafoam : brass),
                leftLabel: "0",
                centerLabel: String(format: "Optimal %.1f–%.1f", range.minWhoopScale, range.maxWhoopScale),
                rightLabel: "21"
            )

            if let sleep = cockpit.sleep {
                HStack(spacing: 10) {
                    let debt = sleep.sleepDebtHours
                    let debtColor = debt >= 1.5 ? coral : (debt > 0.2 ? brass : seafoam)
                    let debtPill: String = if abs(debt) < 0.05 {
                        "0.0h debt"
                    } else if debt < 0 {
                        String(format: "+%.1fh surplus", abs(debt))
                    } else {
                        String(format: "−%.1fh debt", debt)
                    }
                    Image(systemName: "moon.stars.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(BallastTheme.steelBlue(for: scheme))
                    Text("Tonight’s sleep need")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    let needMins = Int((sleep.targetNeedHours * 60).rounded())
                    Text("\(needMins / 60)h \(needMins % 60)m")
                        .font(.caption.weight(.bold).monospacedDigit())
                    Text(debtPill)
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(debtColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(debtColor.opacity(0.14), in: Capsule())
                }
                .padding(10)
                .background(BallastTheme.well(for: scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .ballastCard(cornerRadius: 20, padding: 16)
    }

    private func briefCalloutCard(_ brief: BallastMorningBrief) -> some View {
        let coral = BallastTheme.coral(for: scheme)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sun.horizon.fill")
                    .foregroundStyle(BallastTheme.brass(for: scheme))
                Text("Daily Callout")
                    .font(.subheadline.weight(.bold))
            }
            Text(brief.headline)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Text(brief.focusAction)
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let caution = brief.caution {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(coral)
                    Text(caution)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(coral.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .ballastCard(cornerRadius: 20, padding: 16)
    }

    @ViewBuilder
    private var assistantSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let review = state.lastReview {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Latest Workout · \(review.backend.rawValue)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Text(review.answer).font(.subheadline)
                }
                .ballastCard(cornerRadius: 18, padding: 14)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Ask Ballast")
                    .font(.subheadline.weight(.bold))
                HStack {
                    TextField("Ask a question", text: $question)
                        .submitLabel(.send)
                        .onSubmit { runAsk() }
                    Button {
                        runAsk()
                    } label: {
                        Image(systemName: isThinking ? "hourglass" : "arrow.up.circle.fill")
                            .font(.title3)
                    }
                    .accessibilityLabel("Ask Ballast")
                    .disabled(isThinking || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(10)
                .background(BallastTheme.well(for: scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                if !quickPrompts.isEmpty {
                    ForEach(quickPrompts, id: \.self) { prompt in
                        Button(prompt) {
                            question = prompt
                            runAsk()
                        }
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .ballastCard(cornerRadius: 18, padding: 14)

            if let answer {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Answer · \(answer.backend.rawValue)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Text(answer.answer).font(.subheadline)
                }
                .ballastCard(cornerRadius: 18, padding: 14)
            }
        }
    }

    private func runAsk() {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isThinking else { return }
        isThinking = true
        Task {
            answer = await state.askBoundedQuestion(q)
            isThinking = false
        }
    }
}
