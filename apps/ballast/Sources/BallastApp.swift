// BallastApp — SwiftUI entry and HealthKit / CloudKit lifecycle.
// INVARIANT: Refreshes follow operating system callbacks, never a timer.
// WHY: Agents should be able to schedule workouts without an open screen.
import SwiftUI
import UIKit
import BackgroundTasks
import BulkheadCore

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
        let work = Task { @MainActor [weak self] in
            guard let state = self?.appState else {
                task.setTaskCompleted(success: false)
                return
            }
            guard state.isConnected else {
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
                if let state, state.ready {
                    BridgeView(state: state)
                        .onChange(of: scenePhase) { _, phase in
                            switch phase {
                            case .active: Task { await state.onBecomeActive() }
                            case .background:
                                state.mac.stopObserving()
                                if state.ready && state.isConnected { BallastAppDelegate.scheduleNextBackgroundRefresh() }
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
                    ProgressView("Opening Ballast")
                }
            }
            .modifier(BallastAppearance())
            .task {
                guard state == nil else { return }
                // Resolving a ubiquitous container can block while iCloud wakes.
                let storage = await Task.detached(priority: .userInitiated) { BallastAppState.resolveStorage() }.value
                guard !Task.isCancelled else { return }
                let next = BallastAppState(resolved: storage)
                state = next
                delegate.appState = next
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
