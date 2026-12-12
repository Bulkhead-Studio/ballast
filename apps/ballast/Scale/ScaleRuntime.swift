// ScaleRuntime — Ballast owns one optional scale and its notification actions.
// INVARIANT: Only explicit, device-local opt-in may restore Bluetooth in didFinishLaunching.
// WHY: Other features, pending notifications and stale views cannot turn the scale back on.

import BulkheadSignals
import SwiftUI
@preconcurrency import UserNotifications

extension Notification.Name {
    static let openScaleReview = Notification.Name("ballast.scale.openReview")
}

@Observable @MainActor
final class ScaleRuntime {
    static let shared = ScaleRuntime(defaults: .standard)
    private static let enabledKey = "ballast.scale.enabled"
    private let defaults: UserDefaults
    private let notifications = BallastNotificationDelegate()
    private(set) var engine: ScaleEngine?

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    static func restore() {
        UNUserNotificationCenter.current().delegate = shared.notifications
        shared.restoreSelection()
    }

    static func setEnabled(_ enabled: Bool) {
        shared.enable(enabled)
    }

    static func becameActive() async {
        // First authorization happens when the person opens Smart scale.
        guard let engine = shared.engine, engine.didReviewHealth else { return }
        await engine.bootstrapOnActive()
    }

    func restoreSelection() {
        if defaults.bool(forKey: Self.enabledKey) { enable(true) }
    }

    func enable(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.enabledKey)
        guard enabled != (engine != nil) else { return }
        if enabled {
            engine = ScaleEngine(defaults: defaults)
        } else {
            engine?.stop()
            engine = nil
        }

    }
}

struct ScaleNavigation {
    var selectedTab: ScaleTab = .scale
    var trendsMetric: BodyMetric = .weight

    mutating func showTrends(_ metric: BodyMetric) {
        trendsMetric = metric
        selectedTab = .trends
    }
}

struct ScaleRootView: View {
    var initialTab: ScaleTab = .scale
    var embedded = false
    var openAppSettings: (() -> Void)?
    var close: (() -> Void)?

    var body: some View {
        if let engine = ScaleRuntime.shared.engine {
            ScaleDashboard(initialTab: initialTab, embedded: embedded, openAppSettings: openAppSettings, close: close)
                .environment(engine)
        }
    }
}
