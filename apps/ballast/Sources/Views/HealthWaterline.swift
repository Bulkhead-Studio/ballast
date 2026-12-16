// HealthWaterline — Read the local Health timestamp and request a new snapshot.
// INVARIANT: Only a successful read produces a confirmation, haptic and swell.
// WHY: Neither a Watch delivery nor an agent request establishes Health freshness.
import SwiftUI
import BulkheadHealth

struct HealthWaterline: View {
    let state: BallastAppState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var clockSize = 91.0
    @State private var relative = false
    @State private var phase: CGFloat = 0
    @State private var confirmation: Date?

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 3) {
                HStack(spacing: 6) {
                    Image("HealthPulse").resizable().frame(width: 22, height: 22)
                        .foregroundStyle(.tint).accessibilityHidden(true)
                    Text(state.syncStatus.lastSuccessAt == nil ? "Apple Health" : "Last Health sync")
                        .foregroundStyle(.secondary)
                }
                .font(.system(.title3, weight: .medium))
                .multilineTextAlignment(.center)
                if let last = state.syncStatus.lastSuccessAt {
                    timestamp(last)
                } else {
                    Text("No sync yet").font(.largeTitle.bold()).frame(minHeight: 90)
                }
            }
            .padding(.horizontal, 24)
            syncButton
                .frame(maxWidth: .infinity)
                .background {
                    // The 188-point crest sits 88 points above the button on the 440-point canvas.
                    OpenWater(phase: phase).frame(height: 440).offset(y: -56)
                }
                .padding(.top, 85)
        }
        .onChange(of: state.confirmedSync) { _, receipt in
            confirmation = receipt
            if receipt != nil, !reduceMotion {
                withAnimation(.linear(duration: 1.25)) { phase = 1 - phase }
            }
        }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: state.confirmedSync) { _, receipt in receipt != nil }
        .task(id: confirmation) {
            guard confirmation != nil else { return }
            do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
            confirmation = nil
        }
    }

    private func timestamp(_ last: Date) -> some View {
        Button { relative.toggle() } label: {
            VStack(spacing: 0) {
                if relative {
                    Text(.currentDate, format: Date.AnchoredRelativeFormatStyle(anchor: last, unitsStyle: .abbreviated))
                        .font(.system(size: min(clockSize * 0.68, 92), weight: .semibold))
                } else {
                    Text(last, format: .dateTime.hour().minute())
                        .font(.system(size: min(clockSize, 120), weight: .semibold))
                        .monospacedDigit()
                    if !Calendar.current.isDateInToday(last) {
                        Text(last, format: .dateTime.month().day().year()).font(.headline)
                    }
                }
            }
            .lineLimit(1).minimumScaleFactor(0.45)
            .frame(maxWidth: .infinity, minHeight: min(clockSize, 120) * 1.15)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(relative ? "Show exact time" : "Show elapsed time")
        .accessibilityIdentifier("bridge.timestamp")
    }

    private var syncButton: some View {
        Button {
            Task {
                switch state.healthSetup {
                case .firstRequest, .reviewChanges: await state.syncNow(requestAccess: true)
                case .reviewed: await state.refresh()
                default: await state.onBecomeActive()
                }
            }
        } label: {
            HStack(spacing: 8) {
                if state.isSyncing {
                    ProgressView().tint(.primary)
                    Text("Syncing")
                } else if let confirmation, confirmation == state.confirmedSync {
                    Image(systemName: "checkmark")
                    Text("Synced")
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                    Text(actionTitle)
                }
            }
            .font(.headline)
            .padding(.horizontal, 8)
            .frame(minWidth: 110, minHeight: 32)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .tint(scheme == .dark ? .white : .black)
        .disabled(state.isSyncing || state.bridgeError != nil)
        .accessibilityIdentifier("bridge.sync")
    }

    private var actionTitle: String {
        switch state.healthSetup {
        case .firstRequest: "Connect Health"
        case .reviewChanges: "Review access"
        case .reviewed: "Sync now"
        default: "Check access"
        }
    }
}
