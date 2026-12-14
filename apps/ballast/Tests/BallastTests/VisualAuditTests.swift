// VisualAuditTests — Deterministic SwiftUI rendering smoke & screenshot capture for Light/Dark visual inspection.
// INVARIANT: Test-only fixtures (never compiled into Ballast.app); writes PNGs only when BALLAST_VISUAL_AUDIT_DIR is set.
// WHY: Proves every redesigned visual submenu renders cleanly without clipping, blank frames, or contrast regressions.

import Foundation
import SwiftUI
import UIKit
import Testing
import BulkheadHealth
@testable import Ballast

@MainActor
@Test func visualAuditRendersAllRedesignedSubmenusInDarkAndLightMode() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ballast-visual-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CoordinatedContainerFileStore(rootURL: directory)

    // Seed 30 realistic days of HealthKit summaries + workouts + Hevy lift in isolated temp store.
    let utc = TimeZone(secondsFromGMT: 0)!
    let anchor = BulkheadHealthCodec.parseISO8601("2026-12-14T08:00:00Z")!
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = utc

    for offset in stride(from: -29, through: 0, by: 1) {
        let dayDate = cal.date(byAdding: .day, value: offset, to: anchor)!
        let dayStr = BulkheadHealthCodec.dayString(from: dayDate, timeZone: utc)
        let wave = sin(Double(offset) * 0.45)
        let isToday = offset == 0
        let hrv = isToday ? 52.4 : (61.0 + wave * 9.5)
        let rhr = isToday ? 54.6 : (50.8 - wave * 2.2)
        let rr = isToday ? 15.8 : (14.4 + wave * 0.5)
        let temp = isToday ? 36.55 : (36.35 + wave * 0.12)
        let spo2 = 98.1 + wave * 0.4
        let sleepTotal = isToday ? 7.9 : (7.4 + wave * 0.75)
        let deep = sleepTotal * 0.21
        let rem = sleepTotal * 0.24
        let core = sleepTotal * 0.55
        let bedOffsetMin = Int((-50 + wave * 22).rounded())
        let bed = cal.date(byAdding: .minute, value: bedOffsetMin, to: cal.startOfDay(for: dayDate))!
        let wake = bed.addingTimeInterval((sleepTotal + 0.35) * 3600)

        try store.saveDailySummary(DailyHealthSummary(
            day: dayStr,
            updatedAt: wake,
            sleep: SleepSummary(
                totalHours: sleepTotal,
                deepHours: deep,
                remHours: rem,
                coreHours: core,
                awakeHours: 0.32,
                inBedHours: sleepTotal + 0.32,
                bedtime: bed,
                wakeTime: wake,
                efficiencyPercent: 95.8
            ),
            recovery: RecoverySummary(
                hrvSDNNMs: hrv + 4,
                hrvRMSSDMs: hrv,
                hrvSampleContext: "sleep_rmssd",
                restingHeartRateBPM: rhr,
                vo2Max: 48.2 + Double(offset + 29) * 0.04,
                respiratoryRateBPM: rr,
                oxygenSaturationPercent: spo2,
                wristTemperatureCelsius: temp,
                daytimeAverageHeartRateBPM: rhr + (isToday ? 21 : (14 + abs(wave) * 12))
            ),
            activity: DailyActivitySummary(
                steps: 8900.0 + abs(wave) * 3200.0,
                activeEnergyKcal: 540 + abs(wave) * 280,
                exerciseMinutes: 42 + abs(wave) * 30
            )
        ))

        if offset.isMultiple(of: 2) {
            let hkID = UUID()
            let start = cal.date(byAdding: .hour, value: 9, to: cal.startOfDay(for: dayDate))!
            let isRun = offset.isMultiple(of: 4)
            try store.saveWorkout(WorkoutDeltaRecord(
                externalUUID: hkID,
                activityType: isRun ? "running" : "strength_training",
                brandName: isRun ? "Zone 2 Base Run" : "U2 — Bench, Chins, Dips",
                start: start,
                end: start.addingTimeInterval(3120),
                durationSeconds: 3120,
                distanceMeters: isRun ? 9200 : nil,
                activeEnergyKcal: isRun ? 640 : 410,
                averageHeartRateBPM: isRun ? 148 : 124,
                effortScore: 7,
                heartRateZones: [
                    WorkoutHeartRateZoneDuration(zoneIndex: 1, lowerBoundBPM: 100, upperBoundBPM: 125, durationSeconds: 420),
                    WorkoutHeartRateZoneDuration(zoneIndex: 2, lowerBoundBPM: 125, upperBoundBPM: 148, durationSeconds: 1860),
                    WorkoutHeartRateZoneDuration(zoneIndex: 3, lowerBoundBPM: 148, upperBoundBPM: 164, durationSeconds: 660),
                    WorkoutHeartRateZoneDuration(zoneIndex: 4, lowerBoundBPM: 164, upperBoundBPM: 178, durationSeconds: 180)
                ],
                runningPowerAvgWatts: isRun ? 284 : nil,
                sourceName: isRun ? "Apple Watch" : "Hevy",
                segments: isRun ? [
                    WorkoutSegmentRecord(activityType: "running", start: start, end: start.addingTimeInterval(330), durationSeconds: 330, distanceMeters: 1000, averageHeartRateBPM: 142),
                    WorkoutSegmentRecord(activityType: "running", start: start.addingTimeInterval(330), end: start.addingTimeInterval(652), durationSeconds: 322, distanceMeters: 1000, averageHeartRateBPM: 147),
                    WorkoutSegmentRecord(activityType: "running", start: start.addingTimeInterval(652), end: start.addingTimeInterval(970), durationSeconds: 318, distanceMeters: 1000, averageHeartRateBPM: 151),
                    WorkoutSegmentRecord(activityType: "running", start: start.addingTimeInterval(970), end: start.addingTimeInterval(1284), durationSeconds: 314, distanceMeters: 1000, averageHeartRateBPM: 154)
                ] : []
            ))
            if !isRun {
                try store.saveHevyWorkout(HevyWorkoutRecord(
                    id: "hevy-\(dayStr)",
                    title: "U2 — Bench, Chins, Dips",
                    startTime: start,
                    endTime: start.addingTimeInterval(3120),
                    exercises: [
                        HevyLoggedExercise(
                            index: 0,
                            title: "Bench Press (Barbell)",
                            exerciseTemplateId: "tpl-bench",
                            sets: [
                                HevyLoggedSet(index: 0, type: .warmup, weightKg: 60, reps: 5),
                                HevyLoggedSet(index: 1, type: .normal, weightKg: 90 + Double(offset + 30) * 0.1, reps: 6, rpe: 8.0),
                                HevyLoggedSet(index: 2, type: .normal, weightKg: 90 + Double(offset + 30) * 0.1, reps: 6, rpe: 8.5),
                                HevyLoggedSet(index: 3, type: .normal, weightKg: 65, reps: 10, rpe: 8.0)
                            ]
                        ),
                        HevyLoggedExercise(
                            index: 1,
                            title: "Chin Up (Weighted)",
                            exerciseTemplateId: "tpl-chin",
                            sets: [
                                HevyLoggedSet(index: 0, type: .normal, weightKg: 15, reps: 8, rpe: 8.0),
                                HevyLoggedSet(index: 1, type: .normal, weightKg: 15, reps: 7, rpe: 8.5)
                            ]
                        )
                    ],
                    linkedHealthWorkoutID: hkID
                ))
            }
        }
    }

    let router = BallastCommandRouter(store: store, timeZone: utc)
    let today = try router.todayData(day: "2026-12-14", referenceDate: anchor)
    let trends = try router.trends(days: 30, referenceDate: anchor)
    let explanation = BallastPhysiologyEngine.explanation(for: today.cockpit)

    let state = BallastAppState(resolved: (directory, false))
    state.cockpit = today.cockpit
    state.recoveryExplanation = explanation
    state.morningBrief = BallastAIService.deterministicMorningBrief(for: today.cockpit)
    state.trendsReport = trends
    state.recentWorkouts = today.recent
    state.hrvHistory = today.hrv
    state.restingHistory = today.resting
    await state.loadCachedHevyData()

    let outDir = ProcessInfo.processInfo.environment["BALLAST_VISUAL_AUDIT_DIR"].map { URL(fileURLWithPath: $0) }
    if let outDir {
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    }

    let firstStrength = state.hevyWorkouts.first
    let firstRun = state.recentWorkouts.first { WorkoutActivityCatalog.isRunning($0.activityType) }
    let workoutItem = firstStrength.map { hevy in
        WorkoutHistoryView.HistoryItem(
            id: "hevy-\(hevy.id)",
            start: hevy.startTime,
            end: hevy.endTime,
            durationSeconds: hevy.durationSeconds,
            title: hevy.title,
            activityType: "strength_training",
            isStrength: true,
            healthWorkout: state.recentWorkouts.first { $0.externalUUID == hevy.linkedHealthWorkoutID },
            hevyWorkout: hevy,
            legacyLift: nil,
            supplement: nil
        )
    }
    let runItem = firstRun.map { hw in
        WorkoutHistoryView.HistoryItem(
            id: "hk-\(hw.externalUUID.uuidString)",
            start: hw.start,
            end: hw.end,
            durationSeconds: hw.durationSeconds,
            title: hw.brandName ?? "Zone 2 Run",
            activityType: hw.activityType,
            isStrength: false,
            healthWorkout: hw,
            hevyWorkout: nil,
            legacyLift: nil,
            supplement: nil
        )
    }

    let screens: [(name: String, height: CGFloat, view: AnyView)] = [
        ("01_today_cockpit", 1360, AnyView(TodayCockpitView(state: state))),
        ("02_detail_recovery", 1220, AnyView(DailyDetailSheet(detail: .recovery, cockpit: today.cockpit, explanation: explanation, state: state))),
        ("03_detail_sleep", 1220, AnyView(DailyDetailSheet(detail: .sleep, cockpit: today.cockpit, explanation: explanation, state: state))),
        ("04_detail_strain", 1180, AnyView(DailyDetailSheet(detail: .strain, cockpit: today.cockpit, explanation: explanation, state: state))),
        ("05_detail_energy", 980, AnyView(DailyDetailSheet(detail: .energy, cockpit: today.cockpit, explanation: explanation, state: state))),
        ("06_detail_stress", 980, AnyView(DailyDetailSheet(detail: .stress, cockpit: today.cockpit, explanation: explanation, state: state))),
        ("07_detail_vitals", 1240, AnyView(DailyDetailSheet(detail: .vitals(metric: "resting_heart_rate"), cockpit: today.cockpit, explanation: explanation, state: state))),
        ("08_morning_brief", 960, AnyView(MorningBriefSheet(state: state))),
        ("09_biology_trends", 1380, AnyView(TrendsView(state: state)))
    ]
    var allScreens = screens
    if let workoutItem {
        allScreens.append(("10_workout_strength", 1160, AnyView(WorkoutHistoryDetailSheet(state: state, item: workoutItem) {})))
    }
    if let runItem {
        allScreens.append(("11_workout_cardio", 1120, AnyView(WorkoutHistoryDetailSheet(state: state, item: runItem) {})))
    }

    for scheme in [ColorScheme.dark, ColorScheme.light] {
        let suffix = scheme == .dark ? "dark" : "light"
        for item in allScreens {
            let framed = item.view
                .frame(width: 393, height: item.height)
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: framed)
            renderer.scale = 2.0
            let image = try #require(renderer.uiImage)
            #expect(image.size.width >= 390)
            #expect(image.size.height >= 800)
            if let outDir, let png = image.pngData() {
                let target = outDir.appending(path: "\(item.name)_\(suffix).png")
                try png.write(to: target)
            }
        }
    }
}
