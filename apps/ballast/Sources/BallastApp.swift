// BallastApp — Entry point, deep-link routing (ballast://), and 0%-idle OS daemon handoffs.
// INVARIANT: <16ms MainActor launch; zero polling timers; locked-phone HealthKit retries fire on
// UIApplication.protectedDataDidBecomeAvailableNotification.
// WHY: Keeps Ballast at 0% idle CPU while powering Liquid Glass cockpit, AppIntents, iCloud sync, and Watch.

import SwiftUI
import UIKit
import UserNotifications
import BackgroundTasks
import BulkheadCore
import BulkheadUI
import BulkheadHealth

enum BallastTab: CaseIterable, Hashable, Sendable {
    case today, train, weight, biology, nutrition
}

enum DailyDetail: String {
    case recovery = "Recovery"
    case strain = "Strain"
    case sleep = "Sleep"
    case vitals = "Vitals"
    case dayLog = "Day Log"
}

enum BallastSheet: Hashable, Identifiable {
    case welcome, settings, brief, trainingReview, daily(DailyDetail)
    var id: Self { self }
}

enum BallastRoute: Equatable {
    case tab(BallastTab), settings, sync

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "ballast" else { return nil }
        let host = url.host ?? ""
        let token = host.isEmpty ? url.pathComponents.dropFirst().first ?? "" : host
        switch token.lowercased() {
        case "nutrition": self = .tab(.nutrition)
        case "scale", "weight": self = .tab(.weight)
        case "train", "watch", "plans": self = .tab(.train)
        case "trends", "healthspan", "biology", "journal", "habits", "conditions": self = .tab(.biology)
        case "settings", "scopes", "ballast-mcp": self = .settings
        case "sync": self = .sync
        default: self = .tab(.today)
        }
    }
}

@MainActor
final class BallastAppDelegate: NSObject, UIApplicationDelegate {
    var appState: BallastAppState?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        ScaleRuntime.restore()
        RunMirror.shared.activate()
        UNUserNotificationCenter.current().setNotificationCategories(
            ScaleNotifications.categories.union([NutritionNotifications.reminderCategory])
        )
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: BulkheadContainerLayout.backgroundRefreshTaskIdentifier,
            using: nil
        ) { [weak self] task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self?.handleBackgroundRefresh(refreshTask)
        }

        application.registerForRemoteNotifications()
        return true
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        guard let state = appState else { return .noData }
        let handled = await state.handleRemoteNotification(userInfo: userInfo)
        return handled ? .newData : .noData
    }

    private func handleBackgroundRefresh(_ task: BGAppRefreshTask) {
        let work = Task { @MainActor [weak self] in
            guard let state = self?.appState else {
                task.setTaskCompleted(success: false)
                return
            }
            guard state.features.usesHealthSummary else {
                task.setTaskCompleted(success: true)
                return
            }
            Self.scheduleNextBackgroundRefresh()
            await state.performBackgroundRefresh()
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = {
            work.cancel()
        }
    }

    static func cancelBackgroundRefresh() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: BulkheadContainerLayout.backgroundRefreshTaskIdentifier)
    }

    static func scheduleNextBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(
            identifier: BulkheadContainerLayout.backgroundRefreshTaskIdentifier
        )
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

@main
struct BallastApp: App {
    @UIApplicationDelegateAdaptor(BallastAppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var state: BallastAppState?
    @State private var pendingLink: URL?

    var body: some Scene {
        WindowGroup {
            Group {
                if let state {
                    BallastRootView(state: state)
                        .onChange(of: scenePhase) { _, phase in
                            switch phase {
                            case .active: Task { await state.onBecomeActive() }
                            case .background:
                                if state.ready && state.features.usesHealthSummary { BallastAppDelegate.scheduleNextBackgroundRefresh() }
                            default: break
                            }
                        }
                        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                            Task { await state.refreshTraining() }
                        }
                        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                            Task { await state.onProtectedDataAvailable() }
                        }
                } else {
                    BallastLoadingView(title: "Opening Ballast")
                }
            }
            .tint(BulkheadPalette.gaugeEmerald)
            .task {
                guard state == nil else { return }
                // Resolving a ubiquitous container can block while iCloud wakes.
                let storage = await Task.detached(priority: .userInitiated) { BallastAppState.resolveStorage() }.value
                guard !Task.isCancelled else { return }
                let next = BallastAppState(resolved: storage)
                delegate.appState = next
                state = next
                await next.bootstrap()
                if let url = pendingLink {
                    pendingLink = nil
                    await next.handleDeepLink(url)
                }
            }
            .onOpenURL { url in
                guard let state, state.ready else { pendingLink = url; return }
                Task { await state.handleDeepLink(url) }
            }
        }
    }
}

enum BallastOnboarding {
    static let connectTitle = "Connect Apple Health"
}

extension BallastFeatures {
    func tabs() -> [BallastTab] {
        var result: [BallastTab] = []
        if recovery { result.append(.today) }
        if training { result.append(.train) }
        if scale { result.append(.weight) }
        if recovery { result.append(.biology) }
        if nutrition != .off { result.append(.nutrition) }
        return result
    }
}

struct BallastRootView: View {
    @Bindable var state: BallastAppState
    @AppStorage("ballast.hasSeenWelcome") private var hasSeenWelcome = false
    @State private var connectAfterWelcome = false

    var body: some View {
        Group {
            if !state.ready {
                BallastLoadingView(title: "Opening Ballast")
            } else if state.tabs.count == 1, let tab = state.tabs.first {
                tabContent(tab)
            } else {
                TabView(selection: $state.selectedTab) {
                    ForEach(state.tabs, id: \.self) { tab in
                        Tab(tab.label, systemImage: tab.icon, value: tab) {
                            tabContent(tab)
                        }
                    }
                }
                .tabBarMinimizeBehavior(.onScrollDown)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { if state.features.running { RunMirrorView() } }
        .sheet(item: $state.presentedLift) { target in
            LiftLogger(state: state, sessionID: target.id)
        }
        .sheet(item: $state.sheet, onDismiss: {
            guard connectAfterWelcome else { return }
            connectAfterWelcome = false
            Task { await state.syncNow(requestAccess: true) }
        }) { sheet in
            switch sheet {
            case .welcome:
                NavigationStack {
                    FeatureSelection(state: state, onboarding: true) { connect in
                        hasSeenWelcome = true
                        connectAfterWelcome = connect
                        state.sheet = nil
                    }
                }
            case .settings: BallastSettingsView(state: state)
            case .brief: MorningBriefSheet(state: state)
            case .trainingReview: TrainingReviewSheet(state: state)
            case .daily(let detail):
                if let cockpit = state.cockpit {
                    DailyDetailSheet(detail: detail, cockpit: cockpit, explanation: state.recoveryExplanation)
                } else {
                    ContentUnavailableView("No daily data", systemImage: "calendar")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openScaleReview)) { _ in
            guard state.features.scale, state.tabs.contains(.weight) else { return }
            state.selectedTab = .weight
        }
        .onChange(of: state.ready, initial: true) { _, ready in
            guard ready, !hasSeenWelcome, state.sheet == nil,
                  ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            state.sheet = .welcome
        }
    }

    @ViewBuilder private func tabContent(_ tab: BallastTab) -> some View {
        screen(tab)
            .overlay(alignment: .bottomTrailing) {
                ActiveLiftBubble(state: state)
            }
    }

    @ViewBuilder private func screen(_ tab: BallastTab) -> some View {
        switch tab {
        case .today: TodayCockpitView(state: state)
        case .train: TrainView(state: state)
        case .weight: ScaleRootView(embedded: state.tabs.count > 1, openAppSettings: state.openSettings)
        case .biology: TrendsView(state: state)
        case .nutrition:
            if state.features.nutrition == .points {
                NutritionRootView(openAppSettings: state.openSettings, estimateMeal: nil)
            } else {
                ReadNutritionView(state: state)
            }
        }
    }
}

private extension BallastTab {
    var label: String {
        switch self {
        case .today: "Today"
        case .train: "Train"
        case .weight: "Weight"
        case .biology: "Biology"
        case .nutrition: "Nutrition"
        }
    }
    var icon: String {
        switch self {
        case .today: "gauge.with.dots.needle.67percent"
        case .train: "figure.strengthtraining.traditional"
        case .weight: "scalemass.fill"
        case .biology: "heart.fill"
        case .nutrition: "fork.knife"
        }
    }
}

private struct ReadNutritionView: View {
    let state: BallastAppState
    var body: some View {
        NavigationStack {
            Group {
                if let food = state.healthNutrition {
                    List {
                        Section(state.cockpit?.day ?? "Apple Health") {
                            if let energy = food.energyKcal { LabeledContent("Energy", value: "\(Int(energy)) kcal") }
                            if let protein = food.proteinGrams { LabeledContent("Protein", value: "\(Int(protein)) g") }
                        }
                    }
                } else { HealthPlaceholder(state: state, nutrition: true) }
            }
            .navigationTitle("Nutrition")
            .toolbar {
                Button("Settings", systemImage: "gearshape") { state.openSettings() }
            }
        }
    }
}
