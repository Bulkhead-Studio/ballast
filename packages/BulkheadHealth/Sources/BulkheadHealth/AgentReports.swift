// AgentReports — narrow the same typed results that drive Today, Trends and Journal.
// INVARIANT: Only authorized fields reach the encoder, including nested points and timeline entries.
// WHY: Giving a coach recovery access must not also reveal meals, weigh-ins or private notes.

import Foundation

extension AgentGrant {
    public func cockpit(_ original: BallastCockpitSnapshot) -> BallastCockpitSnapshot {
        let records = allows(.workoutsRead)
        let body = allows(.bodyRead)
        let nutrition = allows(.nutritionRead)
        let timeline = original.timeline.filter { entry in
            switch entry.kind {
            case .sleep: true
            case .workout: records
            case .weighIn: body
            case .nutrition: nutrition
            case .journal: allows(.journalRead)
            }
        }
        var report = BallastCockpitSnapshot(
            day: original.day, generatedAt: original.generatedAt, baselineDaysUsed: original.baselineDaysUsed,
            recovery: original.recovery, sleep: original.sleep, strain: original.strain, stress: original.stress,
            energyBank: original.energyBank, healthMonitor: original.healthMonitor,
            healthspan: records && body ? original.healthspan : nil,
            bodyComposition: body ? original.bodyComposition : nil, nutrition: nutrition ? original.nutrition : nil,
            timeline: timeline, personalRecords: records ? original.personalRecords : [],
            limitedAccessWarning: original.limitedAccessWarning, vitalsBaselines: original.vitalsBaselines,
            activity: original.activity
        )
        if body { report.bodyTrends = original.bodyTrends }
        return report
    }

    public func trends(_ original: BallastTrendsReport) -> BallastTrendsReport {
        let body = allows(.bodyRead)
        let records = allows(.workoutsRead)
        let nutrition = allows(.nutritionRead)
        let points = original.points.map { row in
            DailyTrendPoint(
                day: row.day,
                recoveryScore: row.recoveryScore,
                sleepScore: row.sleepScore,
                sleepHours: row.sleepHours,
                strainScore: row.strainScore,
                hrvMs: row.hrvMs,
                restingHeartRateBPM: row.restingHeartRateBPM,
                weightKg: body ? row.weightKg : nil,
                energyKcal: nutrition ? row.energyKcal : nil,
                hrvSeries: row.hrvSeries,
                whoopStrain: row.whoopStrain,
                stressScore: row.stressScore,
                energyLevel: row.energyLevel,
                respiratoryRateBPM: row.respiratoryRateBPM,
                oxygenSaturationPercent: row.oxygenSaturationPercent,
                wristTemperatureCelsius: row.wristTemperatureCelsius,
                vo2Max: row.vo2Max,
                deepHours: row.deepHours,
                remHours: row.remHours,
                coreHours: row.coreHours,
                awakeHours: row.awakeHours,
                bedtimeMinutesFromMidnight: row.bedtimeMinutesFromMidnight,
                wakeMinutesFromMidnight: row.wakeMinutesFromMidnight,
                steps: row.steps,
                exerciseMinutes: row.exerciseMinutes
            )
        }
        var report = BallastTrendsReport(
            daysRequested: original.daysRequested, points: points,
            healthspan: records && body ? original.healthspan : nil, personalRecords: records ? original.personalRecords : [],
            sleepRegularityIndex: original.sleepRegularityIndex, latestACWR: original.latestACWR, vitals: original.vitals
        )
        if body { report.bodyTrends = original.bodyTrends }
        return report
    }

    public func summary(_ row: DailyHealthSummary) -> DailyHealthSummary {
        let health = allows(.recoveryRead)
        return DailyHealthSummary(schemaVersion: row.schemaVersion, day: row.day, updatedAt: row.updatedAt,
            sleep: health ? row.sleep : nil, recovery: health ? row.recovery : nil, activity: health ? row.activity : nil,
            bodyComposition: allows(.bodyRead) ? row.bodyComposition : nil,
            nutrition: allows(.nutritionRead) ? row.nutrition : nil)
    }
}
