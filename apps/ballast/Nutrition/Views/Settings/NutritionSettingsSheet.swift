import BulkheadUI
import SwiftData
import SwiftUI

#Preview {
    NutritionSettingsSheet()
        .modelContainer(previewContainer)
        .environment(HealthKitService())
}

struct NutritionSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(HealthKitService.self) private var healthKit

    @Query private var goalsArray: [UserGoals]
    @Query private var reminderSchedules: [ReminderSchedule]

    @State private var showGoalWizard = false

    private var goals: UserGoals? { goalsArray.first }
    private var activeReminderCount: Int { reminderSchedules.filter(\.isEnabled).count }

    private var reminderSummary: String {
        switch activeReminderCount {
        case 0: "Off"
        case 1: "1 Active"
        default: "\(activeReminderCount.formatted(.number)) Active"
        }
    }

    var body: some View {
        @Bindable var healthKit = healthKit
        NavigationStack {
            List {
                if let goals {
                    QuickGoalsSection(goals: goals, onOpenWizard: { showGoalWizard = true })
                        .onChange(of: goals.baseTargets) {
                            goals.targetsRevision = UUID()
                            goals.updatedAt = .now
                        }

                    Section("Cheat Meal") {
                        NavigationLink {
                            CheatMealSettingsView(goals: goals)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Preset")
                                Text(cheatMealSummary(for: goals))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    PreferencesSection(goals: goals)
                }

                Section("Reminders") {
                    NavigationLink {
                        RemindersSettingsView()
                    } label: {
                        LabeledContent("Daily Reminders", value: reminderSummary)
                    }
                }

                Section {
                    HStack {
                        Toggle("Read Weight", isOn: $healthKit.readWeight)
                            .onChange(of: healthKit.readWeight, initial: false) { _, isEnabled in
                                if isEnabled {
                                    Task {
                                        await healthKit.requestWeightPermission()
                                    }
                                }
                            }
                        permissionIcon(healthKit.weightPermissionStatus)
                    }

                    HStack {
                        Toggle("Write Nutrition", isOn: $healthKit.writeNutrition)
                            .onChange(of: healthKit.writeNutrition, initial: false) { _, isEnabled in
                                if isEnabled {
                                    Task {
                                        await healthKit.requestNutritionPermission()
                                    }
                                }
                            }
                        permissionIcon(healthKit.nutritionPermissionStatus)
                    }
                } header: {
                    Text("Apple Health")
                } footer: {
                    if healthKit.priorSourceOwnsToday {
                        Text("Today’s totals were already sent by the previous app. Changes today stay in Ballast. Health export resumes tomorrow.")
                    } else {
                        Text("Ballast converts points to estimated calories and macros. Use one food tracker per day to avoid counting meals twice.")
                    }
                }

                Section("Reports") {
                    NavigationLink("Weekly Summaries") {
                        WeeklySummaryListView()
                    }
                }

                Section("Privacy & Build") {
                    LabeledContent("Version", value: appVersion)
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "lock.shield.fill")
                            .foregroundStyle(BulkheadPalette.gaugeEmerald)
                        Text("Your food log is stored on this device. You control Apple Health export and agent access.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Nutrition settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                await healthKit.refreshPermissionStatuses()
            }
            .sheet(isPresented: $showGoalWizard) {
                GoalWizardView()
            }
        }
    }

    @ViewBuilder
    private func permissionIcon(_ status: HealthKitService.PermissionStatus) -> some View {
        switch status {
        case .authorized:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(BulkheadPalette.gaugeEmerald)
        case .denied:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .notDetermined:
            Image(systemName: "circle").foregroundStyle(.secondary)
        }
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    private func cheatMealSummary(for goals: UserGoals) -> String {
        let preset = goals.cheatMealTargets
        let frequency = switch goals.cheatMealsPerWeek {
        case 0: "Off"
        case 1: "1/week"
        default: "\(goals.cheatMealsPerWeek.formatted(.number))/week"
        }
        return "\(preset.protein.pointString)P + \(preset.carb.pointString)C + \(preset.fat.pointString)F · \(Int(preset.estimatedCalories).formatted(.number)) kcal · \(frequency)"
    }
}

private struct QuickGoalsSection: View {
    @Bindable var goals: UserGoals
    let onOpenWizard: () -> Void

    var body: some View {
        Section {
            Stepper(value: $goals.proteinTarget, in: 1...20, step: 0.5) {
                HStack {
                    Label("Protein", systemImage: PointCategory.protein.systemImage)
                        .foregroundStyle(PointCategory.protein.color)
                    Spacer()
                    Text("\(goals.proteinTarget.pointString) P")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            Stepper(value: $goals.carbTarget, in: 0.5...20, step: 0.5) {
                HStack {
                    Label("Carbs", systemImage: PointCategory.carb.systemImage)
                        .foregroundStyle(PointCategory.carb.color)
                    Spacer()
                    Text("\(goals.carbTarget.pointString) C")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            Stepper(value: $goals.fatTarget, in: 0.5...20, step: 0.5) {
                HStack {
                    Label("Fat", systemImage: PointCategory.fat.systemImage)
                        .foregroundStyle(PointCategory.fat.color)
                    Spacer()
                    Text("\(goals.fatTarget.pointString) F")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            Button("Goal Setup Wizard", systemImage: "wand.and.stars", action: onOpenWizard)
                .tint(BulkheadPalette.gaugeEmerald)
        } header: {
            Text("Daily Targets")
        } footer: {
            Text("Base target: \(Int(goals.baseTargets.estimatedCalories.rounded()).formatted(.number)) kcal/day")
        }
    }
}

private struct PreferencesSection: View {
    @Bindable var goals: UserGoals

    var body: some View {
        Section("Preferences") {
            HStack {
                Text("Step increment")
                Spacer()
                Picker("Step increment", selection: $goals.minimumIncrement) {
                    Text("0.25").tag(0.25)
                    Text("0.5").tag(0.5)
                    Text("1.0").tag(1.0)
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            Toggle("Imperial Units (lbs / ft)", isOn: $goals.useImperialUnits)
        }
    }
}
