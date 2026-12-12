// BallastApp — Entry point, deep-link routing (ballast://), and 0%-idle OS daemon handoffs.
// INVARIANT: <16ms MainActor launch; zero polling timers; locked-phone HealthKit retries fire on
// UIApplication.protectedDataDidBecomeAvailableNotification.
// WHY: Keeps Ballast at 0% idle CPU while powering Liquid Glass cockpit, AppIntents, iCloud sync, and Watch.

import SwiftUI
import UIKit
import BackgroundTasks
import BulkheadCore
import BulkheadUI
import BulkheadHealth

enum BallastTab: CaseIterable, Hashable, Sendable {
    case today, train, trends, journal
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
        case "train", "watch", "plans": self = .tab(.train)
        case "trends", "healthspan": self = .tab(.trends)
        case "journal", "habits": self = .tab(.journal)
        case "settings", "scopes", "telegraph": self = .settings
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
        Self.scheduleNextBackgroundRefresh()
        let work = Task { @MainActor [weak self] in
            guard let state = self?.appState else {
                task.setTaskCompleted(success: false)
                return
            }
            await state.performBackgroundRefresh()
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = {
            work.cancel()
        }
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
    @State private var state = BallastAppState()

    var body: some Scene {
        WindowGroup {
            BallastRootView(state: state)
                .tint(BulkheadPalette.gaugeEmerald)
                .task {
                    delegate.appState = state
                    await state.bootstrap()
                }
                .onOpenURL { url in
                    Task { await state.handleDeepLink(url) }
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        Task { await state.onBecomeActive() }
                    case .background:
                        BallastAppDelegate.scheduleNextBackgroundRefresh()
                    default:
                        break
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                    Task { await state.refreshTraining() }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                    Task { await state.onProtectedDataAvailable() }
                }
        }
    }
}

enum BallastOnboarding {
    static let connectTitle = "Connect Apple Health"
    static let config = BulkheadOnboardingConfig(
        appName: "Ballast",
        tagline: "See how you recovered and what’s on your training schedule.",
        symbolName: "gauge.with.dots.needle.67percent",
        accentColor: BulkheadPalette.gaugeEmerald,
        features: [
            BulkheadOnboardingFeature(
                icon: "waveform.path.ecg",
                title: "Your daily check-in",
                subtitle: "Tap any score to see what changed and how it’s calculated."
            ),
            BulkheadOnboardingFeature(
                icon: "calendar",
                title: "Training in one place",
                subtitle: "Review past workouts and send upcoming sessions to Apple Watch.",
                tint: BulkheadPalette.marineBrass
            ),
            BulkheadOnboardingFeature(
                icon: "lock.shield.fill",
                title: "You choose what to share",
                subtitle: "Choose which Apple Health data Ballast can read.",
                tint: .blue
            )
        ],
        footnote: "No analytics or developer servers",
        primaryActionTitle: connectTitle
    )
}

struct BallastRootView: View {
    @Bindable var state: BallastAppState
    @AppStorage("ballast.hasSeenWelcome") private var hasSeenWelcome = false
    @State private var connectAfterWelcome = false

    var body: some View {
        TabView(selection: $state.selectedTab) {
            Tab("Today", systemImage: "gauge.with.dots.needle.67percent", value: BallastTab.today) {
                TodayCockpitView(state: state)
            }
            Tab("Train", systemImage: "figure.mixed.cardio", value: BallastTab.train) {
                TrainView(state: state)
            }
            Tab("Trends", systemImage: "chart.xyaxis.line", value: BallastTab.trends) {
                TrendsView(state: state)
            }
            if state.config.scopes.journal {
                Tab("Journal", systemImage: "book.closed.fill", value: BallastTab.journal) {
                    JournalView(state: state)
                }
            }
        }
        .sheet(item: $state.sheet, onDismiss: {
            // HealthKit cannot present while the welcome sheet is dismissing.
            guard connectAfterWelcome else { return }
            connectAfterWelcome = false
            Task { await state.syncNow(requestAccess: true) }
        }) { sheet in
            switch sheet {
            case .welcome:
                BulkheadOnboardingSheet(
                    config: BallastOnboarding.config,
                    onPrimaryAction: { connectAfterWelcome = true }
                )
                .disabled(state.isSyncing)
                .onDisappear { hasSeenWelcome = true }
            case .settings:
                BallastSettingsView(state: state)
            case .brief:
                MorningBriefSheet(state: state)
            case .trainingReview:
                TrainingReviewSheet(state: state)
            case .daily(let detail):
                if let cockpit = state.cockpit {
                    DailyDetailSheet(detail: detail, cockpit: cockpit, explanation: state.recoveryExplanation)
                } else {
                    ContentUnavailableView("No daily data", systemImage: "calendar")
                }
            }
        }
        .onChange(of: state.healthSetup, initial: true) { _, setup in
            guard setup == .firstRequest else { return }
            let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            if !isTesting && !hasSeenWelcome && !state.hasDailyData && state.sheet == nil {
                state.sheet = .welcome
            }
        }
    }
}
