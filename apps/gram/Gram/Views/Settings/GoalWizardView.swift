import BulkheadUI
import SwiftData
import SwiftUI

/// Six-step goal setup wizard — used during onboarding and from Settings > Recalculate Goals.
struct GoalWizardView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(HealthKitService.self) private var healthKit
    @Query private var goalsArray: [UserGoals]

    @State private var step = 0

    // Step 1 — Body stats
    @State private var heightCm: Double = 175
    @State private var weightKg: Double = 80
    @State private var age: Int = 30
    @State private var sex: BiologicalSex = .male
    @State private var imperialHeightIn: Double = 69
    @State private var imperialWeightLbs: Double = 176

    // Step 2 — Activity
    @State private var activityLevel: ActivityLevel = .active

    // Step 3 — Goal
    @State private var nutritionGoal: NutritionGoal = .maintain

    // Step 4 — Suggested points (editable C/F)
    @State private var proteinPoints: Double = 7.0
    @State private var carbPoints: Double = 3.5
    @State private var fatPoints: Double = 3.5

    // Step 5 — Weekly distribution
    @State private var useWeeklyDistribution: Bool = false
    @State private var dayTypeAssignments: [Int: DayType] = defaultDayAssignments()

    private let totalSteps = 6

    private var useImperial: Bool { goalsArray.first?.useImperialUnits ?? false }

    private var computedTDEE: Double {
        GoalCalculator.tdee(weightKg: weightKg, activityLevel: activityLevel)
    }
    private var computedBMR: Double {
        GoalCalculator.bmr(weightKg: weightKg, heightCm: heightCm, age: age, sex: sex)
    }
    private var computedTarget: Double {
        GoalCalculator.targetCalories(tdee: computedTDEE, goal: nutritionGoal)
    }
    private var liveCalories: Double {
        (proteinPoints * 200) + (carbPoints * 200) + (fatPoints * 120)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    ForEach(0..<totalSteps, id: \.self) { i in
                        Circle()
                            .fill(i <= step ? BulkheadPalette.gaugeEmerald : Color(.systemGray4))
                            .frame(width: 8, height: 8)
                            .animation(.snappy, value: step)
                    }
                }
                .padding(.top, 8)

                TabView(selection: $step) {
                    stepBody(index: 0)
                    stepBody(index: 1)
                    stepBody(index: 2)
                    stepBody(index: 3)
                    stepBody(index: 4)
                    stepBody(index: 5)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .animation(.easeInOut, value: step)

                GlassEffectContainer(spacing: BulkheadMetrics.glassGroupSpacing) {
                    HStack {
                        if step > 0 {
                            Button("Back") { step -= 1 }
                                .buttonStyle(.glass)
                        }
                        Spacer()
                        if step < totalSteps - 1 {
                            Button("Next") {
                                if step == 2 {
                                    recalculateSuggested()
                                }
                                step += 1
                            }
                            .buttonStyle(.glassProminent)
                            .tint(BulkheadPalette.gaugeEmerald)
                        } else {
                            Button("Save Goals") { saveAndDismiss() }
                                .buttonStyle(.glassProminent)
                                .tint(BulkheadPalette.gaugeEmerald)
                        }
                    }
                }
                .padding()
            }
            .navigationTitle(stepTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .task {
            await prefillFromExistingAndHealth()
        }
    }

    @ViewBuilder
    private func stepBody(index: Int) -> some View {
        ScrollView {
            switch index {
            case 0: bodyStatsStep
            case 1: activityStep
            case 2: goalStep
            case 3: suggestedPointsStep
            case 4: weeklyDistributionStep
            case 5: confirmationStep
            default: EmptyView()
            }
        }
        .tag(index)
    }

    private var bodyStatsStep: some View {
        Form {
            Section("Body Stats") {
                if useImperial {
                    BulkheadVernierDial(
                        title: "Height",
                        systemImage: "ruler",
                        value: $imperialHeightIn,
                        scale: VernierDialScale(range: 54...84, step: 1, majorStride: 6, halfStride: 3),
                        tint: BulkheadPalette.gaugeEmerald,
                        style: .compact,
                        customDisplayText: { UnitConversion.heightDisplay(UnitConversion.inchesToCm($0), imperial: true) }
                    )
                    .padding(.vertical, 4)
                    .onChange(of: imperialHeightIn) {
                        heightCm = UnitConversion.inchesToCm(imperialHeightIn)
                    }
                } else {
                    BulkheadVernierDial(
                        title: "Height",
                        systemImage: "ruler",
                        value: $heightCm,
                        scale: VernierDialScale(range: 140...220, step: 1, majorStride: 10, halfStride: 5),
                        unit: "cm",
                        tint: BulkheadPalette.gaugeEmerald,
                        style: .compact
                    )
                    .padding(.vertical, 4)
                }

                if useImperial {
                    BulkheadVernierDial(
                        title: "Weight",
                        systemImage: "scalemass",
                        value: $imperialWeightLbs,
                        scale: VernierDialScale(range: 88...440, step: 1, majorStride: 10, halfStride: 5),
                        unit: "lbs",
                        tint: BulkheadPalette.marineBrass,
                        style: .compact
                    )
                    .padding(.vertical, 4)
                    .onChange(of: imperialWeightLbs) {
                        weightKg = UnitConversion.lbsToKg(imperialWeightLbs)
                    }
                } else {
                    BulkheadVernierDial(
                        title: "Weight",
                        systemImage: "scalemass",
                        value: $weightKg,
                        scale: VernierDialScale(range: 40...200, step: 0.5, majorStride: 10, halfStride: 5),
                        unit: "kg",
                        tint: BulkheadPalette.marineBrass,
                        style: .compact
                    )
                    .padding(.vertical, 4)
                }

                BulkheadVernierDial(
                    title: "Age",
                    systemImage: "calendar",
                    value: Binding(
                        get: { Double(age) },
                        set: { age = Int($0.rounded()) }
                    ),
                    scale: VernierDialScale(range: 16...100, step: 1, majorStride: 10, halfStride: 5),
                    unit: "yr",
                    tint: BulkheadPalette.hullSteel,
                    style: .compact
                )
                .padding(.vertical, 4)

                Picker("Sex", selection: $sex) {
                    ForEach(BiologicalSex.allCases, id: \.self) {
                        Text($0.displayName).tag($0)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private var activityStep: some View {
        VStack(spacing: 16) {
            ForEach(ActivityLevel.allCases, id: \.self) { level in
                Button {
                    activityLevel = level
                } label: {
                    activityRowLabel(level)
                }
                .buttonStyle(.plain)
            }
        }
        .padding()
    }

    @ViewBuilder
    private func activityRowLabel(_ level: ActivityLevel) -> some View {
        let selected = activityLevel == level
        let tdee = Int(GoalCalculator.tdee(weightKg: weightKg, activityLevel: level))
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(level.displayName)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(level.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(tdee) kcal")
                .font(.subheadline.bold())
                .foregroundStyle(.secondary)
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(BulkheadPalette.gaugeEmerald)
            }
        }
        .padding()
        .background(selected ? BulkheadPalette.gaugeEmerald.opacity(0.12) : Color(.secondarySystemBackground))
        .clipShape(.rect(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(selected ? BulkheadPalette.gaugeEmerald : Color.clear, lineWidth: 1.5)
        )
    }

    private var goalStep: some View {
        VStack(spacing: 16) {
            ForEach(NutritionGoal.allCases, id: \.self) { goal in
                Button {
                    nutritionGoal = goal
                } label: {
                    goalRowLabel(goal)
                }
                .buttonStyle(.plain)
            }
        }
        .padding()
    }

    @ViewBuilder
    private func goalRowLabel(_ goal: NutritionGoal) -> some View {
        let selected = nutritionGoal == goal
        let deltaText: String = {
            if goal.calorieDelta == 0 { return "±0 kcal" }
            return goal.calorieDelta > 0 ? "+\(Int(goal.calorieDelta)) kcal" : "\(Int(goal.calorieDelta)) kcal"
        }()
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(goal.displayName)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(goal.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(deltaText)
                .font(.subheadline.bold())
                .foregroundStyle(.secondary)
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(BulkheadPalette.gaugeEmerald)
            }
        }
        .padding()
        .background(selected ? BulkheadPalette.gaugeEmerald.opacity(0.12) : Color(.secondarySystemBackground))
        .clipShape(.rect(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(selected ? BulkheadPalette.gaugeEmerald : Color.clear, lineWidth: 1.5)
        )
    }

    private var suggestedPointsStep: some View {
        Form {
            Section("Calculation") {
                statsRow("BMR", value: "\(Int(computedBMR)) kcal")
                statsRow("TDEE", value: "\(Int(computedTDEE)) kcal")
                statsRow("Target", value: "\(Int(computedTarget)) kcal")
            }

            Section {
                macroRow("Protein", value: $proteinPoints, color: PointCategory.protein.color, locked: true)
                macroRow("Carbs", value: $carbPoints, color: PointCategory.carb.color, locked: false)
                macroRow("Fat", value: $fatPoints, color: PointCategory.fat.color, locked: false)
            } header: {
                Text("Daily Targets")
            } footer: {
                Text("Total: ~\(Int(liveCalories)) kcal (target: \(Int(computedTarget)) kcal)")
                    .foregroundStyle(abs(liveCalories - computedTarget) < 100 ? BulkheadPalette.gaugeEmerald : .secondary)
            }
        }
        .scrollContentBackground(.hidden)
    }

    private var weeklyDistributionStep: some View {
        Form {
            Section {
                Toggle("Different targets by day type", isOn: $useWeeklyDistribution)
            }

            if useWeeklyDistribution {
                Section("Day Assignments") {
                    ForEach(1...7, id: \.self) { day in
                        HStack {
                            Text(weekdayName(day))
                            Spacer()
                            Picker("", selection: Binding(
                                get: { dayTypeAssignments[day] ?? .training },
                                set: { dayTypeAssignments[day] = $0 }
                            )) {
                                ForEach(DayType.allCases) { type in
                                    Text(type.emoji + " " + type.displayName).tag(type)
                                }
                            }
                            .labelsHidden()
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private var confirmationStep: some View {
        Form {
            Section("Your Goals") {
                statsRow("Protein", value: "\(proteinPoints.pointString) pts/day")
                statsRow("Carbs", value: "\(carbPoints.pointString) pts/day")
                statsRow("Fat", value: "\(fatPoints.pointString) pts/day")
                statsRow("Daily Calories", value: "~\(Int(liveCalories)) kcal")
            }

            if useWeeklyDistribution {
                Section {
                    Text("Weekly distribution enabled — targets will vary by day type.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private var stepTitle: String {
        ["Body Stats", "Activity Level", "Your Goal", "Suggested Points",
         "Weekly Schedule", "Summary"][min(step, 5)]
    }

    private func statsRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
    }

    private func macroRow(_ name: String, value: Binding<Double>, color: Color, locked: Bool) -> some View {
        HStack {
            Text(name).foregroundStyle(color)
            Spacer()
            if locked {
                Text(value.wrappedValue.pointString + " pts")
                    .foregroundStyle(.secondary)
            } else {
                Stepper(value: value, in: 0.5...15, step: 0.5) {
                    Text(value.wrappedValue.pointString + " pts").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func weekdayName(_ mondayBased: Int) -> String {
        let names = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
        return names[mondayBased - 1]
    }

    private func recalculateSuggested() {
        let suggested = GoalCalculator.suggestedPoints(weightKg: weightKg, targetCalories: computedTarget)
        proteinPoints = suggested.protein
        carbPoints = suggested.carb
        fatPoints = suggested.fat
    }

    private func prefillFromExistingAndHealth() async {
        if let goals = goalsArray.first {
            heightCm = goals.heightCm ?? 175
            weightKg = goals.weightKg ?? healthKit.weightSamples.last?.weightKg ?? 80
            age = goals.age ?? 30
            sex = goals.sex ?? .male
            activityLevel = goals.activityLevel ?? .active
            nutritionGoal = goals.goal ?? .maintain
            proteinPoints = goals.proteinTarget
            carbPoints = goals.carbTarget
            fatPoints = goals.fatTarget
            useWeeklyDistribution = goals.useWeeklyDistribution
            if !goals.dayTypeAssignments.isEmpty {
                dayTypeAssignments = goals.dayTypeAssignments
            }
        } else {
            if let latestWeight = healthKit.weightSamples.last?.weightKg {
                weightKg = (latestWeight * 2).rounded() / 2
            }
            if let latestHeight = await healthKit.latestHeightCm() {
                heightCm = latestHeight.rounded()
            }
            recalculateSuggested()
        }
        imperialHeightIn = UnitConversion.cmToInches(heightCm).rounded()
        imperialWeightLbs = UnitConversion.kgToLbs(weightKg).rounded()
    }

    private func saveAndDismiss() {
        let goals = goalsArray.first ?? {
            let g = UserGoals()
            context.insert(g)
            return g
        }()

        goals.heightCm = heightCm
        goals.weightKg = weightKg
        goals.age = age
        goals.sex = sex
        goals.activityLevel = activityLevel
        goals.goal = nutritionGoal
        goals.proteinTarget = proteinPoints
        goals.carbTarget = carbPoints
        goals.fatTarget = fatPoints
        goals.useWeeklyDistribution = useWeeklyDistribution
        if useWeeklyDistribution {
            goals.dayTypeAssignments = dayTypeAssignments
            var targets: [DayType: DayTargets] = [:]
            targets[.training] = DayTargets(protein: proteinPoints, carb: carbPoints + 0.5, fat: fatPoints)
            targets[.rest] = DayTargets(protein: proteinPoints, carb: max(0.5, carbPoints - 0.5), fat: max(0.5, fatPoints - 0.5))
            targets[.social] = DayTargets(protein: proteinPoints, carb: carbPoints + 0.5, fat: fatPoints + 0.5)
            goals.dayTypeTargets = targets
        }
        goals.targetsRevision = UUID()
        goals.updatedAt = Date()
        dismiss()
    }

    private static func defaultDayAssignments() -> [Int: DayType] {
        [1: .training, 2: .training, 3: .training, 4: .training, 5: .training, 6: .rest, 7: .rest]
    }
}
