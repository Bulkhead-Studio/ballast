// TareApp.swift — App entry point with synchronous CoreBluetooth restoration and notification action bootstrap.
// INVARIANT: ScaleEngine.shared and UNUserNotificationCenter.delegate are wired in didFinishLaunching before Scene creation.
// WHY: Ensures headless bluetooth-central wakes and Lock Screen / Apple Watch held-weigh-in actions run cleanly while locked.

import BulkheadSignals
import SwiftUI
import UIKit
@preconcurrency import UserNotifications

/// Match whole addresses so parameters, extra path components and credentials cannot be commands.
struct TareNavigation {
    var selectedTab: TareTab = .scale
    var trendsMetric: BodyMetric = .weight

    mutating func open(_ url: URL) {
        let address = url.absoluteString
        if address == "tare://trends" {
            showTrends(.weight)
        } else if let metric = BodyMetric.allCases.first(where: { address == "tare://trends/\($0.rawValue.lowercased())" }) {
            showTrends(metric)
        }
    }

    mutating func showTrends(_ metric: BodyMetric) {
        trendsMetric = metric
        selectedTab = .trends
    }
}

enum TareRuntime {
    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}

final class TareAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        if !TareRuntime.isRunningUnitTests {
            let engine = ScaleEngine.shared
            engine.health.registerNotificationCategories()
            UNUserNotificationCenter.current().delegate = self
        }
        return true
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if notification.request.content.categoryIdentifier == TareNotification.heldWeighInCategoryID {
            completionHandler([.banner, .sound])
        } else {
            completionHandler([])
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionID = response.actionIdentifier
        let userInfo = response.notification.request.content.userInfo

        if actionID == TareNotification.undoSyncActionID,
           let syncIDString = userInfo[TareNotification.syncedWeighInIDKey] as? String,
           let syncID = UUID(uuidString: syncIDString) {
            nonisolated(unsafe) let finish = completionHandler
            Task { @MainActor in
                defer { finish() }
                _ = await ScaleEngine.shared.undoAutoSyncedWeighIn(id: syncID)
            }
            return
        }

        let heldIDString = userInfo[TareNotification.heldWeighInIDKey] as? String
        guard let heldIDString, let heldID = UUID(uuidString: heldIDString) else {
            completionHandler()
            return
        }

        // SAFETY: UNUserNotificationCenter guarantees completionHandler may be invoked on the main queue.
        nonisolated(unsafe) let finish = completionHandler
        Task { @MainActor in
            defer { finish() }
            switch actionID {
            case TareNotification.approveActionID:
                _ = await ScaleEngine.shared.approveHeldWeighIn(id: heldID)
            case TareNotification.dismissActionID:
                ScaleEngine.shared.discardHeldWeighIn(id: heldID)
            case UNNotificationDefaultActionIdentifier:
                ScaleEngine.shared.pendingOpenHeldSheet = true
            default:
                break
            }
        }
    }
}

@main
struct TareApp: App {
    @UIApplicationDelegateAdaptor(TareAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var engine = ScaleEngine.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(engine)
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active && !TareRuntime.isRunningUnitTests {
                        Task { await engine.bootstrapOnActive() }
                    }
                }
        }
    }
}
