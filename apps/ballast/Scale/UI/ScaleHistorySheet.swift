// ScaleHistorySheet.swift — Apple Health weigh-in ledger with Held for Review queue, All/Ballast/Waist filter, and Waist attachment.
// INVARIANT: Uses standard lazy List (no stacked glass on rows); only Ballast-owned rows permit swipe delete.
// WHY: Leads immediately with Held weigh-ins and actual records (source breakdown moved to Settings diagnostics).

import BulkheadSignals
import BulkheadUI
import SwiftUI

struct ScaleHistorySheet: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case ballast = "Ballast"
        case waist = "Waist"
        var id: String { rawValue }
    }

    @Environment(ScaleEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    let isEmbeddedTab: Bool
    let hideNavigationChrome: Bool
    var onOpenSettings: (() -> Void)?
    var close: (() -> Void)?

    @State private var selectedFilter: Filter = .all
    @State private var cachedFilteredWeighIns: [Row] = []
    @State private var hasLoaded = false
    @State private var readOnlyNotice: String?
    @State private var attachTarget: HealthWeighIn?
    @State private var showLogSheet = false
    @State private var approvingIDs: Set<UUID> = []
    @State private var heldSyncError: String?

    init(isEmbeddedTab: Bool = false, hideNavigationChrome: Bool = false, onOpenSettings: (() -> Void)? = nil, close: (() -> Void)? = nil) {
        self.isEmbeddedTab = isEmbeddedTab
        self.hideNavigationChrome = hideNavigationChrome
        self.onOpenSettings = onOpenSettings
        self.close = close
    }

    struct Row: Identifiable {
        let item: HealthWeighIn
        let info: PointOutlierInfo?
        var id: UUID { item.id }
    }

    static func rows(for entries: [HealthWeighIn], points: [MetricTrendPoint], calendar: Calendar = .current) -> [Row] {
        let statuses = Dictionary(points.compactMap { point in
            point.outlier.map { (point.dayKey, $0) }
        }, uniquingKeysWith: { _, latest in latest })
        return entries.map { item in
            let info = statuses.isEmpty ? nil : statuses[BodyMeasurementTrendEngine.dayKey(for: item.date, calendar: calendar)]
            return Row(item: item, info: info)
        }
    }

    private func computeFilteredWeighIns() -> [Row] {
        let entries = switch selectedFilter {
        case .all: engine.weighIns
        case .ballast: engine.weighIns.filter(\.isOwnedByBallast)
        case .waist: engine.weighIns.filter { $0.waistCm != nil }
        }
        let points = engine.outlierSettings.isEnabled ? engine.trendAnalysis(for: .weight).dailyPoints : []
        return Self.rows(for: entries, points: points)
    }

    private var displayedWeighIns: [Row] {
        hasLoaded ? cachedFilteredWeighIns : computeFilteredWeighIns()
    }

    private func refreshFilteredWeighIns() {
        cachedFilteredWeighIns = computeFilteredWeighIns()
        hasLoaded = true
    }

    var body: some View {
        if hideNavigationChrome {
            historyList
        } else {
            NavigationStack {
                historyList
                    .navigationTitle("History")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        if isEmbeddedTab {
                            if let close {
                                ToolbarItem(placement: .topBarLeading) {
                                    Button("Close scale", systemImage: "xmark", action: close)
                                }
                            }
                            ToolbarItemGroup(placement: .topBarTrailing) {
                                Button {
                                    showLogSheet = true
                                } label: {
                                    Image(systemName: "plus")
                                }
                                .accessibilityLabel("Log Measurement")

                                if let onOpenSettings {
                                    Button(action: onOpenSettings) {
                                        Image(systemName: "slider.horizontal.3")
                                    }
                                    .accessibilityLabel("Settings")
                                }
                            }
                        } else {
                            ToolbarItem(placement: .confirmationAction) {
                                Button { dismiss() } label: {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
            }
        }
    }

    private var historyList: some View {
        let rows = displayedWeighIns
        return List {
                if !engine.heldWeighIns.isEmpty {
                    Section {
                        ForEach(engine.heldWeighIns) { held in
                            let preview = BodyComposition.compute(
                                weightKg: held.weightKg,
                                impedanceOhm: held.impedanceOhm,
                                profile: engine.profile
                            )
                            let isApproving = approvingIDs.contains(held.id)

                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text(held.weightKg, format: .number.precision(.fractionLength(2)))
                                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(.primary)
                                        Text("kg")
                                            .font(.system(size: 12, weight: .medium, design: .rounded))
                                            .foregroundStyle(.secondary)

                                        Text(held.reasonBadgeText)
                                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(BulkheadPalette.marineBrass)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(BulkheadPalette.marineBrass.opacity(0.16), in: Capsule())

                                        if let fat = preview.bodyFatPercent {
                                            Text(String(format: "· %.1f%%", fat))
                                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                                .foregroundStyle(.secondary)
                                                .monospacedDigit()
                                        }
                                    }

                                    HStack(spacing: 6) {
                                        Text(ScaleDashboard.formatCalmTimestamp(held.date))
                                            .font(.system(size: 12, design: .rounded))
                                            .foregroundStyle(.secondary)

                                        if held.capturedInBackground {
                                            Image(systemName: "lock.fill")
                                                .font(.system(size: 10))
                                                .foregroundStyle(BulkheadPalette.marineBrass)
                                        }
                                    }
                                }

                                Spacer(minLength: 8)

                                HStack(spacing: 8) {
                                    Button {
                                        approveHeld(held)
                                    } label: {
                                        if isApproving {
                                            ProgressView()
                                                .controlSize(.small)
                                        } else {
                                            Text("Sync")
                                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .tint(BulkheadPalette.gaugeEmerald)
                                    .disabled(isApproving)

                                    Button(role: .destructive) {
                                        engine.discardHeldWeighIn(held)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 12.5, weight: .semibold))
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(isApproving)
                                    .accessibilityLabel("Discard Held Weigh-In")
                                }
                            }
                            .padding(.vertical, 2)
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button {
                                    approveHeld(held)
                                } label: {
                                    Label("Sync", systemImage: "checkmark.circle.fill")
                                }
                                .tint(BulkheadPalette.gaugeEmerald)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    engine.discardHeldWeighIn(held)
                                } label: {
                                    Label("Discard", systemImage: "trash")
                                }
                            }
                        }
                    } header: {
                        Label("Held for Review", systemImage: "exclamationmark.shield.fill")
                            .foregroundStyle(BulkheadPalette.marineBrass)
                    }
                }

                Section {
                    Picker("Filter", selection: $selectedFilter) {
                        ForEach(Filter.allCases) { f in
                            Text(f.rawValue).tag(f)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                }

                Section {
                    if rows.isEmpty {
                        if !engine.hasLoadedInitialArchive {
                            HStack {
                                Spacer()
                                ProgressView("Loading weigh-ins…")
                                    .padding(.vertical, 24)
                                Spacer()
                            }
                            .listRowBackground(Color.clear)
                        } else {
                            ContentUnavailableView(
                                selectedFilter == .all ? "No Weigh-Ins Yet" : "No \(selectedFilter.rawValue) Entries",
                                systemImage: selectedFilter == .waist ? "ruler" : "scalemass",
                                description: Text(
                                    selectedFilter == .waist
                                        ? "Tap any weigh-in to attach a Waist measurement."
                                        : "Step on your scale or tap + to log manually."
                                )
                            )
                            .listRowBackground(Color.clear)
                        }
                    } else {
                        ForEach(rows) { row in
                            let item = row.item
                            let info = row.info
                            Button {
                                attachTarget = item
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                                            Text(String(format: "%.2f", item.weightKg))
                                                .font(.system(size: 17, weight: .semibold, design: .rounded))
                                                .monospacedDigit()
                                                .foregroundStyle(.primary)
                                            Text("kg")
                                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                                .foregroundStyle(.secondary)

                                            if let fat = item.bodyFatPercent {
                                                Text(String(format: "· %.1f%%", fat))
                                                    .font(.system(size: 13, weight: .medium, design: .rounded))
                                                    .foregroundStyle(.secondary)
                                                    .monospacedDigit()
                                            }

                                            if let waist = item.waistCm {
                                                Text(String(format: "· %.1f cm", waist))
                                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                                                    .foregroundStyle(.indigo)
                                                    .monospacedDigit()
                                            }
                                        }

                                        HStack(spacing: 6) {
                                            Text(ScaleDashboard.formatCalmTimestamp(item.date))
                                                .font(.system(size: 12, design: .rounded))
                                                .foregroundStyle(.secondary)

                                            if let info, info.isFlagged {
                                                let manual = info.confirmation == .manualOutlier
                                                let dip = info.kind == .dip
                                                let tint = dip && !manual ? Color.cyan : BulkheadPalette.marineBrass
                                                Text(manual ? "Outlier" : dip ? "Dip" : "Spike")
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(tint)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(tint.opacity(0.12), in: Capsule())
                                            }

                                            if item.capturedInBackground {
                                                Image(systemName: "lock.fill")
                                                    .font(.system(size: 10))
                                                    .foregroundStyle(BulkheadPalette.gaugeEmerald)
                                            }
                                        }
                                    }

                                    Spacer()

                                    if !item.isOwnedByBallast {
                                        Text(item.sourceName)
                                            .font(.system(size: 11, weight: .medium, design: .rounded))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(.quaternary, in: Capsule())
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .leading) {
                                if let info {
                                    let manual = info.isManual
                                    let flagged = info.isFlagged
                                    Button {
                                        engine.setOutlierOverride(info.nextOverride, for: item.date)
                                    } label: {
                                        Label(manual ? "Reset Auto" : flagged ? "Normal" : "Mark Outlier",
                                              systemImage: manual ? "arrow.uturn.backward" : flagged ? "checkmark" : "flag")
                                    }
                                    .tint(manual ? .secondary : flagged ? BulkheadPalette.gaugeEmerald : BulkheadPalette.marineBrass)
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: item.isOwnedByBallast) {
                                if item.isOwnedByBallast {
                                    Button(role: .destructive) {
                                        Task { _ = await engine.deleteWeighIn(item) }
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                } else {
                                    Button {
                                        readOnlyNotice = "Recorded by \(item.sourceName). Apple Health only lets each app delete its own entries — remove it in the Health app."
                                    } label: {
                                        Label("Health", systemImage: "heart")
                                    }
                                    .tint(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("\(rows.count) Entries")
                        Spacer()
                        Text("Tap to attach Waist")
                            .textCase(nil)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(BallastTheme.canvas(for: colorScheme))
            .onAppear { refreshFilteredWeighIns() }
            .onChange(of: engine.archiveVersion) { _, _ in refreshFilteredWeighIns() }
            .onChange(of: selectedFilter) { _, _ in refreshFilteredWeighIns() }
            .refreshable {
                await engine.reloadFromHealth()
            }
            .sheet(isPresented: $showLogSheet) {
                LogMeasurementSheet()
                    .presentationDetents([.medium, .large])
            }
            .sheet(item: $attachTarget) { target in
                LogMeasurementSheet(attachTo: target)
                    .presentationDetents([.medium, .large])
            }
            .alert("Owned by Another App", isPresented: Binding(
                get: { readOnlyNotice != nil },
                set: { if !$0 { readOnlyNotice = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(readOnlyNotice ?? "")
            }
            .alert("Apple Health Sync Failed", isPresented: Binding(
                get: { heldSyncError != nil },
                set: { if !$0 { heldSyncError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(heldSyncError ?? "")
            }
    }

    private func approveHeld(_ held: HeldWeighIn) {
        guard !approvingIDs.contains(held.id) else { return }
        approvingIDs.insert(held.id)
        Task {
            let ok = await engine.approveHeldWeighIn(held)
            approvingIDs.remove(held.id)
            if !ok {
                heldSyncError = "Could not write this weigh-in to Apple Health. Check Health permissions and try again."
            }
        }
    }
}
