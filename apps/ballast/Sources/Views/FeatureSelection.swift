// FeatureSelection — One opt-in surface for the initial setup and later changes.
// INVARIANT: A person can start logging without granting Apple Health, Bluetooth or AI access.
// WHY: Choose a task first. Only selected features can request additional permissions.
import SwiftUI
import BulkheadHealth

struct FeatureSelection: View {
    let state: BallastAppState
    let onboarding: Bool
    let finish: (Bool) -> Void
    @State private var selection: BallastFeatures
    @State private var saving = false
    @State private var error: String?

    init(state: BallastAppState, onboarding: Bool, finish: @escaping (Bool) -> Void) {
        self.state = state
        self.onboarding = onboarding
        self.finish = finish
        _selection = State(initialValue: state.features)
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $selection.strength) { Label("Strength", systemImage: "dumbbell.fill") }
                Toggle(isOn: $selection.running) { Label("Running", systemImage: "figure.run") }
                Toggle(isOn: $selection.recovery) { Label("Recovery and sleep", systemImage: "moon.stars.fill") }
                Toggle(isOn: $selection.scale) { Label("Smart scale", systemImage: "scalemass.fill") }
                Picker(selection: $selection.nutrition) {
                    Text("Off").tag(BallastFeatures.Nutrition.off)
                    Text("Apple Health").tag(BallastFeatures.Nutrition.health)
                    Text("Points").tag(BallastFeatures.Nutrition.points)
                } label: { Label("Nutrition", systemImage: "fork.knife") }
                .accessibilityIdentifier("features.nutrition")
            } header: {
                Text("What do you want to track?")
            } footer: {
                if !selection.active { Text("Choose at least one feature.") }
                else if selection.nutrition == .points { Text("Log portions and meals in Ballast. You can connect Apple Health later.") }
                else if selection.nutrition == .health { Text("Use the dietary totals from Apple Health. Keep logging in your food tracker.") }
                else { Text("You can change this selection in Settings. Your saved history stays intact.") }
            }
            if selection.scale && !state.features.scale {
                Section {
                    Text("If you previously used a scale app, disconnect it before pairing in Ballast to avoid duplicate readings.")
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            if onboarding {
                Section {
                    if selection.usesHealthSummary {
                        Button(BallastOnboarding.connectTitle) { save(connect: true) }
                    }
                    Button(selection.usesHealthSummary ? "Continue without Health" : "Continue") { save(connect: false) }
                } footer: {
                    Text("No account required. AI and webhooks are optional.")
                }
                .disabled(!selection.active || saving)
            }
        }
        .navigationTitle(onboarding ? "Ballast" : "Features")
        .interactiveDismissDisabled(onboarding)
        .toolbar {
            if onboarding {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Dismiss Welcome Guide", systemImage: "xmark") { save(connect: false) }
                        .disabled(saving || !selection.active)
                }
            } else {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(connect: false) }.disabled(!selection.active || saving)
                }
            }
        }
    }

    private func save(connect: Bool) {
        saving = true
        Task {
            do {
                try await state.selectFeatures(selection)
                finish(connect)
            } catch { self.error = error.localizedDescription }
            saving = false
        }
    }
}
