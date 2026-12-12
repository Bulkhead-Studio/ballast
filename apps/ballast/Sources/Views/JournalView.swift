// JournalView — Quick check-ins and paired next-day differences.
// INVARIANT: Never use a stale Health snapshot as the date of a new check-in.
// WHY: Rank by prior days so tapping a habit cannot move another button under the user's finger.

import SwiftUI
import BulkheadUI
import BulkheadHealth

struct HabitPreset: Identifiable {
    let tag: String
    let label: String
    let icon: String
    var id: String { tag }

    private static let all: [Self] = [
        Self(tag: "caffeine", label: "Caffeine", icon: "cup.and.saucer.fill"),
        Self(tag: "alcohol", label: "Alcohol", icon: "wineglass.fill"),
        Self(tag: "late_meal", label: "Late Meal", icon: "moon.stars.fill"),
        Self(tag: "sauna", label: "Sauna", icon: "flame.fill"),
        Self(tag: "cold_plunge", label: "Cold Plunge", icon: "snowflake"),
        Self(tag: "magnesium", label: "Magnesium", icon: "pills.fill"),
        Self(tag: "creatine", label: "Creatine", icon: "bolt.fill"),
        Self(tag: "sunlight", label: "Sunlight", icon: "sun.max.fill"),
        Self(tag: "hydrated", label: "Hydrated", icon: "drop.fill"),
        Self(tag: "soreness", label: "Soreness", icon: "figure.strengthtraining.traditional"),
        Self(tag: "high_stress", label: "Stress", icon: "brain.head.profile"),
        Self(tag: "travel", label: "Travel", icon: "airplane")
    ]

    static func ranked(by entries: [JournalEntry], today: String) -> [Self] {
        var counts: [String: Int] = [:]
        for entry in entries where entry.day < today {
            for tag in Set(entry.tags.map(\.tag)) { counts[tag, default: 0] += 1 }
        }
        return all.sorted { counts[$0.tag, default: 0] > counts[$1.tag, default: 0] }
    }
}

struct JournalView: View {
    @Bindable var state: BallastAppState
    @State private var quickInput = ""
    @State private var isParsing = false
    @State private var logError: String?
    @State private var feedbackTick = 0
    @State private var showAll = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        TextField("Coffee at 4 pm, sauna…", text: $quickInput)
                            .submitLabel(.done)
                            .onSubmit { submitQuickInput() }
                        Button("Log habits", systemImage: isParsing ? "hourglass" : "plus.circle.fill") {
                            submitQuickInput()
                        }
                        .labelStyle(.iconOnly)
                        .font(.title2)
                        .disabled(isParsing || quickInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if let logError {
                    Label(logError, systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.red)
                }

                Section("Today’s Habits") {
                    if let error = state.journalReadError {
                        Text(error).font(.subheadline)
                        Button("Retry") { Task { await state.loadJournal() } }
                    } else if !state.canEditHabits && state.journalEntries.isEmpty {
                        ProgressView("Loading habits…")
                    } else {
                        let today = BulkheadHealthCodec.dayString(from: Date())
                        let tags = Set(state.journalEntries.first { $0.day == today }?.tags.map(\.tag) ?? [])
                        let presets = HabitPreset.ranked(by: state.journalEntries, today: today)
                        let visible = presets.prefix(showAll ? presets.count : 6)
                        let hidden = tags.subtracting(visible.map(\.tag))
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: textSize >= .xxLarge ? 1 : 2), spacing: 8) {
                            ForEach(visible) { preset in
                                habitButton(preset, active: tags.contains(preset.tag))
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                        Button(showAll ? "Fewer Habits" : "More Habits", systemImage: showAll ? "chevron.up" : "chevron.down") {
                            withAnimation(.snappy) { showAll.toggle() }
                        }
                        .font(.subheadline)
                        if !hidden.isEmpty {
                            Text("Also logged · \(hidden.sorted().map(tagTitle).joined(separator: ", "))")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }

                if state.config.bodyOutlierDiscovery, !state.weightTagImpacts.isEmpty {
                    Section {
                        ForEach(state.weightTagImpacts) { impact in
                            DisclosureGroup {
                                LabeledContent("With habit · \(impact.withTagPairs) days",
                                               value: impact.transientRateWithTag.formatted(.percent.precision(.fractionLength(0))))
                                LabeledContent("Other logs · \(impact.comparisonPairs) days",
                                               value: impact.transientRateWithoutTag.formatted(.percent.precision(.fractionLength(0))))
                            } label: {
                                LabeledContent(tagTitle(impact.tag), value: String(format: "%+.2f kg", impact.residualDeltaKg))
                            }
                        }
                    } header: {
                        Text("Next-Day Weight")
                    } footer: {
                        Text("Compared with other logged days, after adjusting for your trend. Tap a habit for spike rates.")
                    }
                }

                Section("Next-Day Differences") {
                    if state.journalReadError != nil {
                        Text("Waiting for journal access.").foregroundStyle(.secondary)
                    } else if !state.journalLoaded {
                        ProgressView("Loading history…")
                    } else if state.journalImpacts.isEmpty {
                        Text("Compare at least 3 days with a habit and 3 days without it.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        ForEach(state.journalImpacts) { impact in
                            DisclosureGroup {
                                LabeledContent("Days logged", value: "\(impact.withTagDays)")
                                LabeledContent("Days without", value: "\(impact.withoutTagDays)")
                                LabeledContent("Confidence", value: impact.confidence.rawValue.capitalized)
                                if let rec = impact.nextDayRecoveryDelta {
                                    LabeledContent("Recovery", value: String(format: "%+.1f points", rec))
                                }
                                if let hrv = impact.nextDayHRVPercentDelta {
                                    LabeledContent("HRV", value: String(format: "%+.1f%%", hrv))
                                }
                                if let sleep = impact.nextDaySleepHoursDelta {
                                    LabeledContent("Sleep", value: String(format: "%+.2f h", sleep))
                                }
                            } label: {
                                HStack {
                                    Text(tagTitle(impact.tag)).font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text(deltaLabel(impact))
                                        .font(.caption.bold().monospacedDigit())
                                        .padding(.horizontal, 9).padding(.vertical, 5)
                                        .background(.quaternary, in: Capsule())
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Journal")
            .task(id: state.reportRevision) { await state.loadJournal() }
            .sensoryFeedback(.selection, trigger: feedbackTick)
        }
    }

    private func habitButton(_ preset: HabitPreset, active: Bool) -> some View {
        Button {
            Task {
                do {
                    try await state.toggleJournalTag(preset.tag)
                    logError = nil
                    feedbackTick += 1
                } catch {
                    logError = error.localizedDescription
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: preset.icon)
                Text(preset.label)
                Spacer(minLength: 0)
                if active { Image(systemName: "checkmark.circle.fill") }
            }
            .font(.footnote.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 8)
            .background(active ? BulkheadPalette.gaugeEmerald.opacity(0.22) : Color.secondary.opacity(0.1),
                        in: .rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(!state.canEditHabits)
        .accessibilityLabel(preset.label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func tagTitle(_ tag: String) -> String {
        tag.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private func deltaLabel(_ impact: JournalTagImpact) -> String {
        if let rec = impact.nextDayRecoveryDelta { return String(format: "%+.1f pts recovery", rec) }
        if let hrv = impact.nextDayHRVPercentDelta { return String(format: "%+.1f%% HRV", hrv) }
        if let sleep = impact.nextDaySleepHoursDelta { return String(format: "%+.2f h sleep", sleep) }
        return "No comparison"
    }

    private func submitQuickInput() {
        let text = quickInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isParsing else { return }
        isParsing = true
        Task {
            defer { isParsing = false }
            do {
                try await state.logJournalQuickInput(text)
                if quickInput.trimmingCharacters(in: .whitespacesAndNewlines) == text { quickInput = "" }
                logError = nil
                feedbackTick += 1
            } catch BallastCommandError.emptyTags {
                logError = "No habits recognized. Try a shorter entry or choose a habit below."
            } catch {
                logError = error.localizedDescription
            }
        }
    }
}
