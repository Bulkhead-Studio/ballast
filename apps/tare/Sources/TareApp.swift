// TareApp.swift — App entry point with synchronous CoreBluetooth restoration and notification action bootstrap.
// INVARIANT: TareRuntime.shared.engine and UNUserNotificationCenter.delegate are wired in didFinishLaunching before Scene creation.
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

@MainActor @Observable
final class TareRuntime {
    static let shared = TareRuntime()
    private(set) var engine: ScaleEngine
    private(set) var migrationIssue: String?

    private init() {
        var issue: String?
        _ = Self.receive(into: &issue)
        migrationIssue = issue
        engine = ScaleEngine(defaults: .standard)
    }

    private static func receive(into issue: inout String?) -> Bool {
        issue = nil
        do { return try TareMigration.consume() }
        catch TareMigration.Issue.fullQueue {
            issue = "Review held weigh-ins in History to make room for more readings. Reopen Tare to retry."
        } catch {
            issue = "Scale settings could not transfer. Tare will retry next time you open it."
        }
        return false
    }

    func activate() async {
        if engine.canRestart, Self.receive(into: &migrationIssue) {
            let showHeld = engine.pendingOpenHeldSheet
            engine.stop()
            engine = ScaleEngine(defaults: .standard)
            engine.pendingOpenHeldSheet = showHeld
        }
        await engine.bootstrapOnActive()
    }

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
            _ = TareRuntime.shared
            UNUserNotificationCenter.current().setNotificationCategories(ScaleNotifications.categories)
            UNUserNotificationCenter.current().delegate = self
        }
        return true
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if notification.request.content.categoryIdentifier == ScaleNotifications.heldWeighInCategoryID {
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

        if actionID == ScaleNotifications.undoSyncActionID,
           let syncIDString = userInfo[ScaleNotifications.syncedWeighInIDKey] as? String,
           let syncID = UUID(uuidString: syncIDString) {
            nonisolated(unsafe) let finish = completionHandler
            Task { @MainActor in
                defer { finish() }
                _ = await TareRuntime.shared.engine.undoAutoSyncedWeighIn(id: syncID)
            }
            return
        }

        let heldIDString = userInfo[ScaleNotifications.heldWeighInIDKey] as? String
        guard let heldIDString, let heldID = UUID(uuidString: heldIDString) else {
            completionHandler()
            return
        }

        // SAFETY: UNUserNotificationCenter guarantees completionHandler may be invoked on the main queue.
        nonisolated(unsafe) let finish = completionHandler
        Task { @MainActor in
            defer { finish() }
            switch actionID {
            case ScaleNotifications.approveActionID:
                _ = await TareRuntime.shared.engine.approveHeldWeighIn(id: heldID)
            case ScaleNotifications.dismissActionID:
                TareRuntime.shared.engine.discardHeldWeighIn(id: heldID)
            case UNNotificationDefaultActionIdentifier:
                TareRuntime.shared.engine.pendingOpenHeldSheet = true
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
    @AppStorage(TareOnboarding.hasSeenKey) private var hasSeenWelcome = false

    var body: some Scene {
        WindowGroup {
            if TareRuntime.isRunningUnitTests {
                Color.clear
            } else {
                let runtime = TareRuntime.shared
                ScaleDashboard(migrationIssue: runtime.migrationIssue)
                    .environment(runtime.engine)
                    .task(id: scenePhase == .active && hasSeenWelcome) {
                        if scenePhase == .active && hasSeenWelcome {
                            await runtime.activate()
                        }
                    }
            }
        }
    }
}
