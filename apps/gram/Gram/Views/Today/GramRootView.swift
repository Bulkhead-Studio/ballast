// GramRootView — Full-bleed Bulkhead Studio Naval Metal + Liquid Glass single-canvas nutrition instrument.
// INVARIANT: Zero overlapping scroll collisions; balanced non-scrolling instrument frame matching Tare's calm geometry.
// WHY: Keeps the hero dial, macro telemetry, latest-entry strip, and unified glass dock cleanly separated with zero clipped text.

import BulkheadUI
import SwiftData
import SwiftUI
import WidgetKit

#Preview {
    GramRootView()
        .modelContainer(previewContainer)
        .environment(previewHealthKitService)
}

struct GramRootView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(HealthKitService.self) private var healthKit
    @Namespace private var chromeNS

    @Query private var allLogs: [DailyLog]
    @Query private var goalsArray: [UserGoals]
    @Query private var reminderSchedules: [ReminderSchedule]

    @State private var selectedDateString: String = Date().isoDateString
    @State private var showTrends = false
    @State private var showHistory = false
    @State private var showGuide = false
    @State private var showSettings = false
    @State private var showCustomDial = false
    @State private var showDatePicker = false
    @State private var showLogMeal = false
    @State private var showCheatMeal = false
    @State private var showUndoAlert = false
    @State private var showMacroGrams = false
    @State private var macroUnitTick = 0
    @State private var balanceBanner: String?
    @State private var targetReachedTrigger = 0
    @State private var overTargetTrigger = 0
    @State private var undoTrigger = 0
    @State private var notifications = NotificationService()

    private var goals: UserGoals? { goalsArray.first }
    private var increment: Double { goals?.minimumIncrement ?? 0.5 }
    private var isViewingToday: Bool { selectedDateString == Date().isoDateString }
    private var canTrackSelectedDate: Bool { selectedDate <= Calendar.current.startOfDay(for: .now) }

    private var currentLog: DailyLog? {
        allLogs.first { $0.dateString == selectedDateString }
    }

    private var selectedDate: Date {
        Date.fromISODateString(selectedDateString) ?? Calendar.current.startOfDay(for: .now)
    }

    private var targets: DayTargets {
        guard let goals else { return .default }
        let base = goals.targetsFor(date: selectedDate)
        let carbAdj = currentLog?.carbTargetAdjustment ?? 0
        let fatAdj = currentLog?.fatTargetAdjustment ?? 0
        return DayTargets(
            protein: base.protein,
            carb: max(0.5, base.carb + carbAdj),
            fat: max(0.5, base.fat + fatAdj)
        )
    }

    private var currentCalories: Double { currentLog?.estimatedCalories ?? 0 }
    private var targetCalories: Double { targets.estimatedCalories }

    private var statusTint: Color {
        guard targetCalories > 0 else { return BulkheadPalette.gaugeEmerald }
        let ratio = currentCalories / targetCalories
        if ratio > 1.10 { return PointCategory.cheat.color }
        if ratio >= 0.95 { return BulkheadPalette.marineBrass }
        return BulkheadPalette.gaugeEmerald
    }

    private var ringMetrics: [HeroTelemetryDial.MacroRingMetric] {
        [PointCategory.protein, .carb, .fat].map { category in
            HeroTelemetryDial.MacroRingMetric(
                category: category,
                current: currentLog?.points(for: category) ?? 0,
                target: target(for: category)
            )
        }
    }

    private var latestRow: EntryRow? {
        guard let entries = currentLog?.entries, !entries.isEmpty else { return nil }
        let sorted = entries.sorted { $0.timestamp > $1.timestamp }
        guard let newest = sorted.first else { return nil }
        if let gid = newest.mealGroupId {
            return .meal(sorted.filter { $0.mealGroupId == gid })
        }
        return .single(newest)
    }

    private var cheatMealPreset: DayTargets {
        goals?.cheatMealTargets ?? GoalCalculator.cheatMealPreset(dailyTargets: .default)
    }

    private var cheatMealsUsedThisWeek: Int {
        guard let weekInterval = Calendar.current.dateInterval(of: .weekOfYear, for: selectedDate) else { return 0 }
        let groupedEntries = allLogs
            .flatMap(\.entries)
            .filter { $0.isCheatMealComponent && weekInterval.contains($0.timestamp) }
        return Set(groupedEntries.map { $0.mealGroupId?.uuidString ?? $0.id.uuidString }).count
    }

    private var availableDateStrings: [String] {
        let yesterdayString = Calendar.current.date(byAdding: .day, value: -1, to: .now)?.isoDateString
        return allLogs.map(\.dateString) + [Date().isoDateString, yesterdayString].compactMap { $0 }
    }

    private var dayTypeBadge: String? {
        guard let goals, goals.useWeeklyDistribution else { return nil }
        let weekday = Calendar.current.component(.weekday, from: selectedDate)
        let mondayBased = weekday == 1 ? 7 : weekday - 1
        return goals.dayTypeAssignments[mondayBased]?.emoji
    }

    private var formattedDateLabel: String {
        if Calendar.current.isDateInToday(selectedDate) { return "Today" }
        if Calendar.current.isDateInYesterday(selectedDate) { return "Yesterday" }
        return selectedDate.formatted(.dateTime.month(.abbreviated).day())
    }

    var body: some View {
        ZStack {
            ambientCanvas
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topChrome
                    .padding(.horizontal, 18)
                    .padding(.top, 8)

                Spacer(minLength: 16)

                HeroTelemetryDial(
                    currentCalories: currentCalories,
                    targetCalories: targetCalories,
                    metrics: ringMetrics,
                    statusTint: statusTint
                )

                macroTelemetryRow
                    .padding(.top, 22)
                    .padding(.horizontal, 18)

                if hasExtrasOrBanner {
                    extrasAndStatusRibbon
                        .padding(.top, 14)
                        .padding(.horizontal, 20)
                }

                Spacer(minLength: 20)

                latestEntryBar
                    .padding(.horizontal, 18)
                    .padding(.bottom, 14)

                if canTrackSelectedDate {
                    TodayActionDockView(
                        increment: increment,
                        proteinCurrent: currentLog?.proteinPoints ?? 0,
                        carbCurrent: currentLog?.carbPoints ?? 0,
                        fatCurrent: currentLog?.fatPoints ?? 0,
                        onAddMacro: { category, delta in
                            addPoints(delta, to: category)
                        },
                        onCustom: { showCustomDial = true }
                    )
                }
            }
        }
        .onShake {
            if isViewingToday && !(currentLog?.entries.isEmpty ?? true) {
                undoTrigger += 1
                showUndoAlert = true
            }
        }
        .task {
            ensureDefaultGoalsExist()
            reconcileWidgetDeltas()
            reconcileExternalMealsAndInbox()
            syncSharedSnapshot(for: currentLog)
            await healthKit.refreshPermissionStatuses()
            await healthKit.syncWeightHistory()
            await refreshScheduledReminders()
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                reconcileWidgetDeltas()
                reconcileExternalMealsAndInbox()
                Task {
                    await healthKit.refreshPermissionStatuses()
                    await healthKit.syncWeightHistory()
                }
            case .background:
                Task {
                    await healthKit.flushPendingNutritionWrites()
                }
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .sheet(isPresented: $showTrends) {
            TrendsSheet()
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showHistory) {
            HistorySheet(initialDateString: selectedDateString)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showGuide) {
            GuideSheet { meal in
                logMeal(meal)
                showGuide = false
            }
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            _ = try? GramInboxIngestor.makeDefault().reconcileTargets(in: context)
            syncSharedSnapshot(for: currentLog)
            Task { await refreshScheduledReminders() }
        }) {
            SettingsSheet()
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showCustomDial) {
            CustomDialSheet(
                cheatMealPreset: cheatMealPreset,
                initialFiberGrams: currentLog?.fiberGrams ?? 0,
                initialWaterMilliliters: currentLog?.waterMilliliters ?? 0,
                onLog: logCustomEntries,
                onLogMeal: { showLogMeal = true },
                onCheatMeal: { showCheatMeal = true }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showDatePicker) {
            DatePickerSheet(
                selectedDateString: $selectedDateString,
                availableDateStrings: availableDateStrings
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showCheatMeal) {
            CheatMealConfirmationSheet(
                preset: cheatMealPreset,
                usedThisWeek: cheatMealsUsedThisWeek,
                maxPerWeek: max(1, goals?.cheatMealsPerWeek ?? 1),
                onConfirm: logCheatMeal
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showLogMeal) {
            NavigationStack {
                MealsReferenceView { meal in
                    logMeal(meal)
                    Task {
                        try? await Task.sleep(for: .milliseconds(550))
                        showLogMeal = false
                    }
                }
                .navigationTitle("Quick Meals")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showLogMeal = false }
                    }
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .alert("Undo last entry?", isPresented: $showUndoAlert) {
            Button("Undo", role: .destructive) { undoLastEntry() }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let last = currentLog?.entries.sorted(by: { $0.timestamp > $1.timestamp }).first {
                let sign = last.delta >= 0 ? "+" : ""
                Text("Remove \(sign)\(last.delta.pointString) \(last.category.displayName)")
            }
        }
        .animation(.snappy, value: balanceBanner)
        .sensoryFeedback(.success, trigger: targetReachedTrigger)
        .sensoryFeedback(.warning, trigger: overTargetTrigger)
        .sensoryFeedback(.error, trigger: undoTrigger)
        .sensoryFeedback(.selection, trigger: macroUnitTick)
    }

    // MARK: - Ambient Naval Metal Refraction Backdrop (matches Tare)

    private var ambientCanvas: some View {
        ZStack {
            (colorScheme == .dark
                ? Color(red: 0.04, green: 0.05, blue: 0.08)
                : Color(red: 0.95, green: 0.97, blue: 0.99))

            Circle()
                .fill(statusTint.opacity(colorScheme == .dark ? 0.26 : 0.18))
                .frame(width: 340, height: 340)
                .blur(radius: 96)
                .offset(x: -95, y: -200)

            Circle()
                .fill(PointCategory.protein.color.opacity(colorScheme == .dark ? 0.18 : 0.12))
                .frame(width: 300, height: 300)
                .blur(radius: 104)
                .offset(x: 115, y: 195)
        }
        .animation(.easeInOut(duration: 0.75), value: statusTint)
    }

    // MARK: - Top Floating Liquid Glass Chrome

    private var topChrome: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    showDatePicker = true
                } label: {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(healthKit.nutritionPermissionStatus == .authorized ? BulkheadPalette.gaugeEmerald : statusTint)
                            .frame(width: 7, height: 7)

                        Text(formattedDateLabel)
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.primary)

                        if let badge = dayTypeBadge {
                            Text(badge)
                                .font(.caption)
                        }

                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .glassEffect(.regular.tint(statusTint.opacity(0.10)).interactive(), in: .capsule)
                }
                .buttonStyle(.plain)
                .glassEffectID("datePill", in: chromeNS)

                Spacer()

                Button {
                    showTrends = true
                } label: {
                    Image(systemName: "chart.line.uptrend.xyaxis")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .glassEffectID("trends", in: chromeNS)
                .accessibilityLabel("Trends")

                Button {
                    showGuide = true
                } label: {
                    Image(systemName: "book.pages")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .glassEffectID("guide", in: chromeNS)
                .accessibilityLabel("Portion Guide & Meals")

                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .glassEffectID("settings", in: chromeNS)
                .accessibilityLabel("Settings")
            }
        }
    }

    // MARK: - Shared BulkheadUI Liquid Glass Macro Telemetry Deck

    private var macroTelemetryRow: some View {
        let items = ringMetrics.map { metric in
            let percent = Int((max(0, metric.progress) * 100).rounded())
            return BulkheadTelemetryTileItem(
                id: metric.category.rawValue,
                badgeGlyph: metric.category.letter,
                title: metric.category.displayName,
                primaryValue: showMacroGrams ? "\(Int(metric.grams.rounded()))g" : metric.current.pointString,
                primaryNumeric: showMacroGrams ? metric.grams : metric.current,
                targetSuffix: showMacroGrams ? "/\(Int(metric.targetGrams.rounded()))" : "/\(metric.target.pointString)",
                footerValue: showMacroGrams ? "\(metric.current.pointString) pt" : "~\(Int(metric.grams.rounded()))g",
                footerNumeric: showMacroGrams ? metric.current : metric.grams,
                progress: metric.progress,
                palette: metric.category.ringPalette(for: colorScheme),
                accessibilityLabel: "\(metric.category.displayName), \(metric.current.pointString) of \(metric.target.pointString) points, approximately \(Int(metric.grams.rounded())) grams, \(percent) percent",
                accessibilityHint: "Tap to toggle between points and grams."
            )
        }

        return BulkheadTelemetryDeck(items: items) { _ in
            macroUnitTick += 1
            withAnimation(.spring(duration: 0.30, bounce: 0.20)) {
                showMacroGrams.toggle()
            }
        }
    }

    // MARK: - Extras & Auto-Balance Ribbon

    private var hasExtrasOrBanner: Bool {
        balanceBanner != nil ||
        (currentLog?.alcoholPoints ?? 0) > 0 ||
        (currentLog?.cheatPoints ?? 0) > 0 ||
        (currentLog?.fiberGrams ?? 0) > 0 ||
        (currentLog?.waterMilliliters ?? 0) > 0
    }

    private var extrasAndStatusRibbon: some View {
        VStack(spacing: 8) {
            if let banner = balanceBanner {
                Text(banner)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassEffect(.regular.tint(BulkheadPalette.marineBrass.opacity(0.24)), in: .capsule)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            let alcohol = currentLog?.alcoholPoints ?? 0
            let cheat = currentLog?.cheatPoints ?? 0
            let fiber = currentLog?.fiberGrams ?? 0
            let water = currentLog?.waterMilliliters ?? 0

            if alcohol > 0 || cheat > 0 || fiber > 0 || water > 0 {
                HStack(spacing: 8) {
                    if alcohol > 0 {
                        statusPill(icon: PointCategory.alcohol.systemImage, text: "\(alcohol.pointString)A", tint: PointCategory.alcohol.color)
                    }
                    if cheat > 0 {
                        statusPill(icon: PointCategory.cheat.systemImage, text: "\(cheat.pointString)X", tint: PointCategory.cheat.color)
                    }
                    if fiber > 0 {
                        statusPill(icon: "leaf.fill", text: "\(Int(fiber.rounded()))g fiber", tint: BulkheadPalette.gaugeEmerald)
                    }
                    if water > 0 {
                        statusPill(icon: "drop.fill", text: "\(Int(water.rounded())) mL", tint: .cyan)
                    }
                }
            }
        }
    }

    private func statusPill(icon: String, text: String, tint: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(tint.opacity(0.14), in: .capsule)
    }

    // MARK: - Compact Single-Row Activity Bar (Zero Scroll Collision)

    private var latestEntryBar: some View {
        HStack(spacing: 10) {
            if let latestRow {
                Button {
                    showHistory = true
                } label: {
                    HStack(spacing: 10) {
                        latestRowBadge(for: latestRow)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(latestRowTitle(latestRow))
                                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            Text(latestRowSubtitle(latestRow))
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        HStack(spacing: 3) {
                            Text("\(currentLog?.entries.count ?? 0)")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.06), in: .capsule)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)

                if isViewingToday {
                    Button {
                        undoTrigger += 1
                        undoLastEntry()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .background(Color.primary.opacity(0.06), in: .circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Undo last entry")
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "hand.tap")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(statusTint)

                    Text("Tap to add · Swipe down to subtract · Hold for wheel")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            Color(.secondarySystemGroupedBackground).opacity(colorScheme == .dark ? 0.50 : 0.78),
            in: .capsule
        )
    }

    @ViewBuilder
    private func latestRowBadge(for row: EntryRow) -> some View {
        switch row {
        case .single(let entry):
            if let emoji = entry.emoji {
                Text(emoji)
                    .font(.subheadline)
                    .frame(width: 30, height: 30)
                    .background(entry.category.color.opacity(0.14), in: .circle)
            } else {
                Text(entry.category.letter)
                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                    .foregroundStyle(entry.category.color)
                    .frame(width: 30, height: 30)
                    .background(entry.category.color.opacity(0.15), in: .circle)
            }
        case .meal(let group):
            Text(group.first?.emoji ?? "🍽️")
                .font(.subheadline)
                .frame(width: 30, height: 30)
                .background(BulkheadPalette.gaugeEmerald.opacity(0.14), in: .circle)
        }
    }

    private func latestRowTitle(_ row: EntryRow) -> String {
        switch row {
        case .single(let entry):
            let sign = entry.delta >= 0 ? "+" : ""
            return "\(entry.label ?? entry.category.displayName)  \(sign)\(entry.delta.pointString)\(entry.category.letter)"
        case .meal(let group):
            return group.first?.label ?? "Meal"
        }
    }

    private func latestRowSubtitle(_ row: EntryRow) -> String {
        switch row {
        case .single(let entry):
            return entry.timestamp.formatted(.dateTime.hour().minute())
        case .meal(let group):
            let chips = group
                .sorted { $0.category.sortOrder < $1.category.sortOrder }
                .map { "\($0.delta >= 0 ? "+" : "")\($0.delta.pointString)\($0.category.letter)" }
                .joined(separator: " ")
            let time = (group.first?.timestamp ?? .now).formatted(.dateTime.hour().minute())
            return "\(chips) · \(time)"
        }
    }

    // MARK: - Data & Sync Mutations

    private func ensureDefaultGoalsExist() {
        guard goalsArray.isEmpty else { return }
        context.insert(UserGoals())
    }

    private func addPoints(_ delta: Double, to category: PointCategory) {
        let log = getOrCreateSelectedLog()
        if delta < 0 && log.points(for: category) <= 0 {
            return
        }

        let appliedDelta = delta < 0 ? max(delta, -log.points(for: category)) : delta
        let entry = PointEntry(category: category, delta: appliedDelta)
        entry.log = log
        log.entries.append(entry)
        log.apply(delta: appliedDelta, to: category)

        let newTotal = log.points(for: category)
        let t = target(for: category)
        if appliedDelta > 0 && t > 0 {
            if newTotal >= t && (newTotal - appliedDelta) < t {
                targetReachedTrigger += 1
            } else if newTotal > t * 1.1 {
                overTargetTrigger += 1
            }
        }

        checkAutoBalance(log: log)
        commitSync(for: log)
    }

    private func undoLastEntry() {
        guard let log = currentLog,
              let last = log.entries.sorted(by: { $0.timestamp > $1.timestamp }).first else { return }
        if let gid = last.mealGroupId {
            let mealEntries = log.entries.filter { $0.mealGroupId == gid }
            log.entries.removeAll { $0.mealGroupId == gid }
            for entry in mealEntries {
                context.delete(entry)
            }
        } else {
            log.entries.removeAll { $0.id == last.id }
            context.delete(last)
        }
        log.recalculateTotals()
        commitSync(for: log)
    }

    private func logCustomEntries(
        _ entries: [PointCategory: Double],
        _ label: String,
        _ fiberGrams: Double,
        _ waterMilliliters: Double
    ) {
        let log = getOrCreateSelectedLog()
        let timestamp = Date()
        for (category, delta) in entries {
            let entry = PointEntry(category: category, delta: delta, timestamp: timestamp)
            entry.label = label
            entry.log = log
            log.entries.append(entry)
            log.apply(delta: delta, to: category)
        }
        log.fiberGrams = max(0, fiberGrams)
        log.waterMilliliters = max(0, waterMilliliters)
        checkAutoBalance(log: log)
        commitSync(for: log)
    }

    private func logMeal(_ meal: MealExample) {
        let log = getOrCreateSelectedLog()
        let timestamp = Date()
        let groupId = UUID()
        let pairs: [(PointCategory, Double)] = [
            (.protein, meal.p), (.carb, meal.c), (.fat, meal.f)
        ].filter { $0.1 > 0 }
        for (category, delta) in pairs {
            let entry = PointEntry(category: category, delta: delta, timestamp: timestamp)
            entry.label = meal.name
            entry.emoji = meal.emoji
            entry.mealGroupId = groupId
            entry.log = log
            log.entries.append(entry)
            log.apply(delta: delta, to: category)
        }
        checkAutoBalance(log: log)
        commitSync(for: log)
    }

    private func logCheatMeal(_ preset: DayTargets) {
        let log = getOrCreateSelectedLog()
        let timestamp = Date()
        let groupId = UUID()
        let pairs: [(PointCategory, Double)] = [
            (.protein, preset.protein), (.carb, preset.carb), (.fat, preset.fat)
        ].filter { $0.1 > 0 }

        for (category, delta) in pairs {
            let entry = PointEntry(category: category, delta: delta, timestamp: timestamp)
            entry.label = "Cheat Meal"
            entry.emoji = "🍕"
            entry.mealGroupId = groupId
            entry.isCheatMealComponent = true
            entry.log = log
            log.entries.append(entry)
            log.apply(delta: delta, to: category)
        }

        checkAutoBalance(log: log)
        commitSync(for: log)
    }

    private func checkAutoBalance(log: DailyLog) {
        guard let result = BalanceService.autoBalance(log: log, targets: targets) else { return }
        if result.carbAdjustment != 0 { log.carbTargetAdjustment += result.carbAdjustment }
        if result.fatAdjustment != 0 { log.fatTargetAdjustment += result.fatAdjustment }
        withAnimation { balanceBanner = result.bannerMessage }
        Task {
            try? await Task.sleep(for: .seconds(4))
            withAnimation { balanceBanner = nil }
        }
    }

    private func target(for category: PointCategory) -> Double {
        switch category {
        case .protein: targets.protein
        case .carb: targets.carb
        case .fat: targets.fat
        default: 0
        }
    }

    @discardableResult
    private func getOrCreateSelectedLog() -> DailyLog {
        if let existing = currentLog {
            return existing
        }
        let newLog = DailyLog(dateString: selectedDateString)
        context.insert(newLog)
        return newLog
    }

    private func commitSync(for log: DailyLog) {
        syncSharedSnapshot(for: log)
        healthKit.scheduleNutritionWrite(log: log)
        if log.dateString == Date().isoDateString {
            Task {
                await refreshScheduledReminders(using: log)
            }
        }
    }

    private func syncSharedSnapshot(for log: DailyLog?) {
        let todayString = Date().isoDateString
        let todayLog = if log?.dateString == todayString {
            log
        } else {
            allLogs.first { $0.dateString == todayString }
        }
        let todayBaseTargets = goals?.targetsFor(date: .now) ?? .default
        let todayTargets = DayTargets(
            protein: todayBaseTargets.protein,
            carb: max(0.5, todayBaseTargets.carb + (todayLog?.carbTargetAdjustment ?? 0)),
            fat: max(0.5, todayBaseTargets.fat + (todayLog?.fatTargetAdjustment ?? 0))
        )

        GramSharedStore.saveSnapshot(
            GramWidgetSnapshot(
                proteinCurrent: todayLog?.proteinPoints ?? 0,
                carbCurrent: todayLog?.carbPoints ?? 0,
                fatCurrent: todayLog?.fatPoints ?? 0,
                alcoholCurrent: todayLog?.alcoholPoints ?? 0,
                cheatCurrent: todayLog?.cheatPoints ?? 0,
                totalCalories: todayLog?.estimatedCalories ?? 0,
                proteinTarget: todayTargets.protein,
                carbTarget: todayTargets.carb,
                fatTarget: todayTargets.fat,
                targetCalories: todayTargets.estimatedCalories,
                dateString: todayString
            )
        )
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func reconcileWidgetDeltas() {
        let pending = GramSharedStore.drainPendingDeltas()
        guard !pending.isEmpty else { return }

        var touchedLogs: [String: DailyLog] = [:]
        for item in pending {
            guard let category = PointCategory(rawValue: item.categoryRaw) else { continue }
            let log: DailyLog
            if let cached = touchedLogs[item.dateString] {
                log = cached
            } else if let existing = allLogs.first(where: { $0.dateString == item.dateString }) {
                log = existing
                touchedLogs[item.dateString] = existing
            } else {
                let created = DailyLog(dateString: item.dateString)
                context.insert(created)
                touchedLogs[item.dateString] = created
                log = created
            }

            let entry = PointEntry(category: category, delta: item.delta, timestamp: item.timestamp)
            entry.label = "Widget"
            entry.log = log
            log.entries.append(entry)
            log.apply(delta: item.delta, to: category)
        }

        syncSharedSnapshot(for: touchedLogs[Date().isoDateString] ?? currentLog)
        for log in touchedLogs.values {
            healthKit.scheduleNutritionWrite(log: log)
        }
    }

    private func reconcileExternalMealsAndInbox() {
        var touchedByDate: [String: DailyLog] = [:]
        let inbox = GramInboxIngestor.makeDefault()
        let editedTargets = !showSettings && (try? inbox.reconcileTargets(in: context)) == true

        if let externalLogs = try? GramInboxIngestor.reconcilePendingExternalMeals(in: context) {
            for log in externalLogs {
                touchedByDate[log.dateString] = log
            }
        }

        if let inboxResult = try? inbox.reconcile(in: context) {
            for log in inboxResult.touchedLogs {
                touchedByDate[log.dateString] = log
            }
        }

        guard editedTargets || !touchedByDate.isEmpty else { return }
        syncSharedSnapshot(for: touchedByDate[Date().isoDateString] ?? currentLog)
        if editedTargets { Task { await refreshScheduledReminders() } }
        for log in touchedByDate.values {
            healthKit.scheduleNutritionWrite(log: log)
        }
    }

    private func refreshScheduledReminders(using log: DailyLog? = nil) async {
        guard let goals else { return }
        await notifications.refreshPermissionStatus()
        guard notifications.permissionStatus == .authorized else { return }

        let enabledReminders = reminderSchedules.filter(\.isEnabled)
        let activeLog = log ?? allLogs.first { $0.dateString == Date().isoDateString }
        let baseTargets = goals.targetsFor(date: .now)
        let reminderTargets = DayTargets(
            protein: baseTargets.protein,
            carb: max(0.5, baseTargets.carb + (activeLog?.carbTargetAdjustment ?? 0)),
            fat: max(0.5, baseTargets.fat + (activeLog?.fatTargetAdjustment ?? 0))
        )
        await notifications.scheduleReminders(
            reminders: enabledReminders,
            log: activeLog,
            targets: reminderTargets
        )
    }
}
