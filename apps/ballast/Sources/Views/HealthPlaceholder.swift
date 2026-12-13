// HealthPlaceholder — Explain Today while a daily summary is unavailable.
// INVARIANT: Missing readings alone never trigger a consent request.
// WHY: A returning phone may be unlocking, downloading its archive or simply have no data.

import SwiftUI
import BulkheadHealth

enum HealthPlaceholderState: Equatable {
    case loading, syncing, connect, review, locked, empty
    case failure(String)

    init(setup: HealthSetup?, syncing: Bool, waitingForUnlock: Bool, error: String?) {
        if syncing { self = .syncing; return }
        switch setup {
        case nil: self = .loading
        case .firstRequest: self = .connect
        case .reviewChanges: self = .review
        case .locked: self = .locked
        case .unavailable: self = .failure("Apple Health is unavailable right now.")
        case .reviewed:
            if waitingForUnlock { self = .locked }
            else if let error { self = .failure(error) }
            else { self = .empty }
        }
    }
}

struct HealthPlaceholder: View {
    let state: BallastAppState
    var nutrition = false

    var body: some View {
        let screen = HealthPlaceholderState(setup: state.healthSetup, syncing: state.isSyncing,
                                            waitingForUnlock: state.waitingForUnlock,
                                            error: state.healthError ?? state.snapshotError)
        switch screen {
        case .loading:
            BallastLoadingView(title: nutrition ? "Loading Nutrition" : "Loading Today")
        case .syncing:
            BallastLoadingView(title: "Syncing Apple Health", subtitle: "Updating sleep, recovery, and workouts")
        case .connect, .review:
            ContentUnavailableView {
                Label(nutrition ? "Daily nutrition" : "Your daily check-in", systemImage: nutrition ? "fork.knife" : "heart.text.square")
            } description: {
                Text(state.healthError ?? (screen == .connect
                    ? (nutrition ? "See energy and protein totals from Apple Health." : "See your sleep, recovery and workouts here.")
                    : "Apple Health has more data types to review."))
            } actions: {
                Button(screen == .connect ? BallastOnboarding.connectTitle : "Review Apple Health Access") {
                    Task { await state.syncNow(requestAccess: true) }
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
            }
        case .locked:
            ContentUnavailableView("Waiting for Unlock", systemImage: "lock",
                                   description: Text("Ballast will retry when your iPhone unlocks."))
        case .failure(let reason):
            ContentUnavailableView {
                Label("Couldn’t Sync Apple Health", systemImage: "exclamationmark.triangle")
            } description: { Text(reason) } actions: {
                Button("Try Again") { Task { await state.retryHealth() } }
                    .buttonStyle(.glassProminent).controlSize(.large)
            }
        case .empty:
            ContentUnavailableView {
                Label("No Readings Yet", systemImage: "heart.text.square")
            } description: {
                Text(nutrition ? "No energy or protein readings are available. Check access in Health." : "Your daily check-in will appear when readings are available. You can review Ballast’s access in Health.")
            } actions: {
                Button("Open Health") { state.openHealth() }
                    .buttonStyle(.glass).controlSize(.large)
            }
        }
    }
}
