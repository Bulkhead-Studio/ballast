// RunRecorder — The watch owns the session, live dynamics, splits, coaching, route, and single Health save.
// INVARIANT: Persist the execution before collecting and the finish intent before calling HealthKit.
// WHY: A relaunch may recover an active recording. It must never repeat an uncertain save or poll on timers.
import AVFoundation
import HealthKit
import WatchKit
import CoreLocation
import BulkheadHealth
import Observation

@MainActor @Observable
final class RunRecorder: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate, AVSpeechSynthesizerDelegate {
    private let store = HKHealthStore()
    private let url = URL.applicationSupportDirectory.appending(path: "Run.json")
    private var session: HKWorkoutSession?
    private var routeTask: Task<Void, Never>?
    private var splitBannerTask: Task<Void, Never>?
    private var sending = false
    private var routeStart = Date.distantPast
    private var wasAutoPaused = false
    private var needsSplitRecoverySync = false
    private var splitTracker = RunSplitTracker()
    private var targetCoach = TargetZoneCoach()
    private var cadenceEstimator = RollingCadenceEstimator()
    private var elevationTracker = ElevationGainTracker()
    private var zoneTracker = HeartRateZoneTracker()
    private var powerSparkline = RollingMetricSparkline(maxPoints: 20, minIntervalSeconds: 5.0)
    private var elevationSparkline = RollingMetricSparkline(maxPoints: 20, minIntervalSeconds: 10.0)
    private let speechSynthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        speechSynthesizer.delegate = self
    }

    private(set) var maxHeartRateBPM: Double = 190.0
    private(set) var restingHeartRateBPM: Double?
    private(set) var record: WatchRunRecord?
    private(set) var metrics = RunMetrics()
    private(set) var splitBanner: RunSplit?
    private(set) var busy = false
    private(set) var routeIssue = false
    var message: String?
    var active: Bool { record != nil || busy }

    var autoPauseEnabled: Bool {
        UserDefaults.standard.object(forKey: "run.autoPause") as? Bool ?? true
    }

    var voiceCuesEnabled: Bool {
        UserDefaults.standard.bool(forKey: "run.voiceCues")
    }

    func configureHeartRateZones(maxHeartRateBPM: Double, restingHeartRateBPM: Double?) {
        self.maxHeartRateBPM = max(130.0, min(225.0, maxHeartRateBPM))
        self.restingHeartRateBPM = restingHeartRateBPM
    }

    func start(
        plan: WatchRunPlan?,
        includeRoute: Bool,
        activityType: HKWorkoutActivityType = .running,
        locationType: HKWorkoutSessionLocationType = .outdoor
    ) async {
        guard !active else { return }
        busy = true
        defer { busy = false }
        let activityName = Self.activityKey(for: activityType)
        let allowRoute = includeRoute && locationType == .outdoor && activityType != .swimming
        do {
            var write: Set<HKSampleType> = [HKObjectType.workoutType()]
            var read: Set<HKSampleType> = [
                HKObjectType.workoutType(),
                HKQuantityType(.heartRate),
                HKQuantityType(.activeEnergyBurned)
            ]
            switch activityType {
            case .cycling:
                read.insert(HKQuantityType(.distanceCycling))
                read.insert(HKQuantityType(.cyclingSpeed))
                read.insert(HKQuantityType(.cyclingPower))
                read.insert(HKQuantityType(.cyclingCadence))
            case .swimming:
                read.insert(HKQuantityType(.distanceSwimming))
                read.insert(HKQuantityType(.swimmingStrokeCount))
            case .walking:
                read.insert(HKQuantityType(.distanceWalkingRunning))
                read.insert(HKQuantityType(.walkingSpeed))
                read.insert(HKQuantityType(.stepCount))
            default:
                read.insert(HKQuantityType(.distanceWalkingRunning))
                read.insert(HKQuantityType(.runningSpeed))
                read.insert(HKQuantityType(.stepCount))
                read.insert(HKQuantityType(.runningPower))
                read.insert(HKQuantityType(.runningStrideLength))
                read.insert(HKQuantityType(.runningVerticalOscillation))
                read.insert(HKQuantityType(.runningGroundContactTime))
            }
            if allowRoute {
                write.insert(HKSeriesType.workoutRoute())
                read.insert(HKSeriesType.workoutRoute())
            }
            try await store.requestAuthorization(toShare: write, read: Set(read.map { $0 as HKObjectType }))
            guard store.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized else {
                throw CocoaError(.fileWriteNoPermission)
            }
            let config = HKWorkoutConfiguration()
            config.activityType = activityType
            config.locationType = locationType
            if activityType == .swimming && locationType == .indoor {
                config.swimmingLocationType = .pool
            } else if activityType == .swimming {
                config.swimmingLocationType = .openWater
            }
            let workout = try HKWorkoutSession(healthStore: store, configuration: config)
            let run = WatchRunRecord(
                plan: plan,
                includeRoute: allowRoute,
                activityType: activityName,
                indoor: config.locationType == .indoor
            )
            try save(run)
            resetSessionEngines(activity: activityName)
            session = workout
            workout.delegate = self
            let builder = workout.associatedWorkoutBuilder()
            attachDataSource(to: builder, configuration: config, activity: activityName)
            builder.delegate = self
            metrics = RunMetrics(activityType: activityName)
            routeIssue = false
            if activityType == .swimming {
                WKInterfaceDevice.current().enableWaterLock()
            }
            workout.startActivity(with: run.startedAt)
            try await builder.beginCollection(at: run.startedAt)
            try await builder.addMetadata(run.metadata)
            WKInterfaceDevice.current().play(.start)
            if session === workout { follow(workout, run: run) }
        } catch {
            discard()
            message = "Couldn’t start workout. Check Health access on your Watch."
        }
    }

    private func attachDataSource(to builder: HKLiveWorkoutBuilder, configuration: HKWorkoutConfiguration, activity: String) {
        let dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: configuration)
        switch activity {
        case "running":
            dataSource.enableCollection(for: HKQuantityType(.stepCount), predicate: nil)
            dataSource.enableCollection(for: HKQuantityType(.runningPower), predicate: nil)
            dataSource.enableCollection(for: HKQuantityType(.runningStrideLength), predicate: nil)
            dataSource.enableCollection(for: HKQuantityType(.runningVerticalOscillation), predicate: nil)
            dataSource.enableCollection(for: HKQuantityType(.runningGroundContactTime), predicate: nil)
        case "walking":
            dataSource.enableCollection(for: HKQuantityType(.stepCount), predicate: nil)
        case "cycling":
            dataSource.enableCollection(for: HKQuantityType(.cyclingPower), predicate: nil)
            dataSource.enableCollection(for: HKQuantityType(.cyclingCadence), predicate: nil)
        default:
            break
        }
        builder.dataSource = dataSource
    }

    private func resetSessionEngines(activity: String) {
        splitTracker = RunSplitTracker(autoLapMeters: activity == "swimming" ? 100.0 : 1000.0)
        targetCoach = TargetZoneCoach()
        cadenceEstimator = RollingCadenceEstimator()
        elevationTracker = ElevationGainTracker()
        zoneTracker = HeartRateZoneTracker()
        powerSparkline = RollingMetricSparkline(maxPoints: 20, minIntervalSeconds: 5.0)
        elevationSparkline = RollingMetricSparkline(maxPoints: 20, minIntervalSeconds: 10.0)
        wasAutoPaused = false
        needsSplitRecoverySync = false
        splitBanner = nil
        splitBannerTask?.cancel()
        splitBannerTask = nil
    }

    private static func activityKey(for type: HKWorkoutActivityType) -> String {
        switch type {
        case .cycling: "cycling"
        case .walking: "walking"
        case .swimming: "swimming"
        default: "running"
        }
    }

    func recover() async {
        guard !active, FileManager.default.fileExists(atPath: url.path) else { return }
        busy = true
        defer { busy = false }
        do {
            let run = try JSONDecoder().decode(WatchRunRecord.self, from: Data(contentsOf: url))
            let supportedCardio: Set<HKWorkoutActivityType> = [.running, .cycling, .walking, .swimming]
            guard let workout = try await store.recoverActiveWorkoutSession(),
                  supportedCardio.contains(workout.workoutConfiguration.activityType),
                  Self.activityKey(for: workout.workoutConfiguration.activityType) == run.resolvedActivity,
                  run.matches(metadata: workout.associatedWorkoutBuilder().metadata) else {
                uncertain()
                return
            }
            session = workout
            if run.saving {
                discard()
                uncertain()
                return
            }
            record = run
            resetSessionEngines(activity: run.resolvedActivity)
            needsSplitRecoverySync = true
            metrics = RunMetrics(activityType: run.resolvedActivity)
            workout.delegate = self
            let builder = workout.associatedWorkoutBuilder()
            attachDataSource(to: builder, configuration: workout.workoutConfiguration, activity: run.resolvedActivity)
            builder.delegate = self
            follow(workout, run: run)
        } catch {
            message = "Couldn’t restore the workout. Unlock the Watch and retry."
        }
    }

    func togglePause() {
        guard !busy, let session else { return }
        wasAutoPaused = false
        metrics.autoPaused = false
        if session.state == .running {
            session.pause()
            WKInterfaceDevice.current().play(.stop)
        } else if session.state == .paused {
            session.resume()
            WKInterfaceDevice.current().play(.start)
        }
    }

    func markSegment() {
        guard !busy, let session, !metrics.paused else { return }
        let now = Date()
        let event = HKWorkoutEvent(type: .segment, dateInterval: DateInterval(start: now, duration: 0), metadata: nil)
        let builder = session.associatedWorkoutBuilder()
        Task { try? await builder.addWorkoutEvents([event]) }
        if let split = splitTracker.markManualSegment(
            elapsedSeconds: metrics.seconds,
            totalMetres: metrics.metres,
            bpm: metrics.bpm
        ) {
            presentSplit(split, announcePrefix: "Segment \(split.index)")
            WKInterfaceDevice.current().play(.click)
        }
        sendMetrics()
    }

    func enableWaterLock() {
        WKInterfaceDevice.current().enableWaterLock()
    }

    func finish() async {
        guard !busy, let workout = session, var run = record, run.beginFinish() else { return }
        busy = true
        defer { busy = false }
        do { try save(run) }
        catch { message = "Couldn’t save progress. Check Watch storage and try again."; return }
        let end = Date()
        let builder = workout.associatedWorkoutBuilder()
        session = nil
        workout.end()
        routeTask?.cancel()
        await routeTask?.value
        routeTask = nil
        do {
            try await builder.endCollection(at: end)
            guard try await builder.finishWorkout() != nil else { throw CocoaError(.fileWriteUnknown) }
            if let id = run.plan?.id { remember(id) }
            clear()
            WKInterfaceDevice.current().play(.success)
            message = routeIssue ? "Workout saved in Health. Your route may be incomplete." : "Workout saved in Apple Health."
        } catch { uncertain() }
    }

    func discard() {
        let previous = session
        session = nil
        previous?.end()
        previous?.associatedWorkoutBuilder().discardWorkout()
        clear()
    }

    private func uncertain() {
        clear()
        message = "Recording interrupted. Check Apple Health. Ballast won’t try to save this workout again."
    }

    private func clear() {
        routeTask?.cancel()
        routeTask = nil
        splitBannerTask?.cancel()
        splitBannerTask = nil
        splitBanner = nil
        wasAutoPaused = false
        needsSplitRecoverySync = false
        speechSynthesizer.stopSpeaking(at: .immediate)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        try? FileManager.default.removeItem(at: url)
        record = nil
        session = nil
    }

    // Hide a completed slot while the phone still has a stale, pre-sync calendar.
    private var finishedPlans = UserDefaults.standard.stringArray(forKey: "run.finishedPlans") ?? []
    func alreadyRecorded(_ id: UUID) -> Bool { finishedPlans.contains(id.uuidString) }
    private func remember(_ id: UUID) {
        finishedPlans = Array((finishedPlans + [id.uuidString]).suffix(64))
        UserDefaults.standard.set(finishedPlans, forKey: "run.finishedPlans")
    }

    private func save(_ run: WatchRunRecord) throws {
        try JSONEncoder().encode(run).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        record = run
    }

    private func follow(_ workout: HKWorkoutSession, run: WatchRunRecord) {
        update(workout.associatedWorkoutBuilder())
        Task {
            try? await workout.startMirroringToCompanionDevice()
            if self.session === workout { self.sendMetrics() }
        }
        guard run.includeRoute else { return }
        guard store.authorizationStatus(for: HKSeriesType.workoutRoute()) == .sharingAuthorized,
              let route = workout.associatedWorkoutBuilder().seriesBuilder(for: .workoutRoute()) as? HKWorkoutRouteBuilder
        else { routeIssue = true; return }
        // HealthKit's associated series builder commits the route when finishWorkout succeeds.
        routeStart = run.startedAt
        routeTask = Task { [weak self] in
            let manager = CLLocationManager()
            manager.requestWhenInUseAuthorization()
            do {
                for try await update in CLLocationUpdate.liveUpdates(.fitness) {
                    guard let self, !Task.isCancelled, self.session === workout else { return }
                    if update.authorizationDenied || update.authorizationDeniedGlobally {
                        self.routeIssue = true
                        return
                    }
                    guard workout.state == .running, let point = update.location, point.timestamp >= self.routeStart,
                          (0...50).contains(point.horizontalAccuracy) else { continue }
                    self.elevationTracker.record(
                        altitudeMeters: point.altitude,
                        verticalAccuracyMeters: point.verticalAccuracy
                    )
                    if point.verticalAccuracy > 0 && point.verticalAccuracy <= 25.0 {
                        self.elevationSparkline.record(
                            elapsedSeconds: self.metrics.seconds,
                            value: (point.altitude * 10).rounded() / 10
                        )
                        if self.elevationSparkline.values.count >= 2 {
                            self.metrics.elevationHistory = self.elevationSparkline.values
                        }
                    }
                    if self.elevationTracker.totalGainMeters >= 1 {
                        self.metrics.elevationGainMeters = self.elevationTracker.totalGainMeters
                    }
                    try await route.insertRouteData([point])
                }
            } catch { if !Task.isCancelled { self?.routeIssue = true } }
        }
    }

    func advance(manual: Bool) {
        guard !metrics.paused, var run = record,
              run.advance(seconds: metrics.seconds, metres: metrics.metres, activeKcal: metrics.activeKcal ?? 0, manual: manual)
        else { return }
        do {
            try save(run)
            targetCoach.reset(stepIndex: run.index)
            if let next = run.current {
                WKInterfaceDevice.current().play(.directionUp)
                speakIfEnabled("Next: \(next.displayName ?? "Step \(run.index + 1)").")
            } else {
                WKInterfaceDevice.current().play(.notification)
                speakIfEnabled("Workout goal reached.")
            }
            if manual {
                updateStepCoaching()
                sendMetrics()
            }
        } catch { message = "Couldn’t save the interval. Check Watch storage." }
    }

    private func update(_ builder: HKLiveWorkoutBuilder) {
        guard let session, session.associatedWorkoutBuilder() === builder else { return }
        let paused = session.state == .paused
        if metrics.paused && !paused { routeStart = .now }
        let activity = record?.resolvedActivity ?? Self.activityKey(for: session.workoutConfiguration.activityType)
        metrics.activityType = activity
        metrics.paused = paused
        metrics.autoPaused = paused ? wasAutoPaused : false

        let distanceType: HKQuantityTypeIdentifier = switch activity {
        case "cycling": .distanceCycling
        case "swimming": .distanceSwimming
        default: .distanceWalkingRunning
        }
        metrics.metres = builder.statistics(for: HKQuantityType(distanceType))?.sumQuantity()?.doubleValue(for: .meter()) ?? 0
        metrics.seconds = builder.elapsedTime
        metrics.bpm = builder.statistics(for: HKQuantityType(.heartRate))?.mostRecentQuantity()?.doubleValue(
            for: .count().unitDivided(by: .minute()))
        metrics.activeKcal = builder.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(
            for: .kilocalorie())

        switch activity {
        case "cycling":
            metrics.speed = builder.statistics(for: HKQuantityType(.cyclingSpeed))?.mostRecentQuantity()?.doubleValue(
                for: .meter().unitDivided(by: .second()))
            metrics.powerWatts = builder.statistics(for: HKQuantityType(.cyclingPower))?.mostRecentQuantity()?.doubleValue(for: .watt())
            metrics.cadenceSPM = builder.statistics(for: HKQuantityType(.cyclingCadence))?.mostRecentQuantity()?.doubleValue(
                for: .count().unitDivided(by: .minute()))
        case "walking":
            metrics.speed = builder.statistics(for: HKQuantityType(.walkingSpeed))?.mostRecentQuantity()?.doubleValue(
                for: .meter().unitDivided(by: .second()))
            if let steps = builder.statistics(for: HKQuantityType(.stepCount))?.sumQuantity()?.doubleValue(for: .count()) {
                metrics.cadenceSPM = cadenceEstimator.record(elapsedSeconds: metrics.seconds, cumulativeSteps: steps)
            }
        case "swimming":
            metrics.speed = nil
        default:
            metrics.speed = builder.statistics(for: HKQuantityType(.runningSpeed))?.mostRecentQuantity()?.doubleValue(
                for: .meter().unitDivided(by: .second()))
            if let steps = builder.statistics(for: HKQuantityType(.stepCount))?.sumQuantity()?.doubleValue(for: .count()) {
                metrics.cadenceSPM = cadenceEstimator.record(elapsedSeconds: metrics.seconds, cumulativeSteps: steps)
            }
            metrics.powerWatts = builder.statistics(for: HKQuantityType(.runningPower))?.mostRecentQuantity()?.doubleValue(for: .watt())
            metrics.strideLengthMeters = builder.statistics(for: HKQuantityType(.runningStrideLength))?.mostRecentQuantity()?.doubleValue(for: .meter())
            metrics.verticalOscillationCm = builder.statistics(for: HKQuantityType(.runningVerticalOscillation))?.mostRecentQuantity()?.doubleValue(for: .meterUnit(with: .centi))
            metrics.groundContactTimeMs = builder.statistics(for: HKQuantityType(.runningGroundContactTime))?.mostRecentQuantity()?.doubleValue(for: .secondUnit(with: .milli))
        }

        // Heart rate zone (Karvonen HRR when resting HR is synced, %MaxHR fallback)
        if let bpm = metrics.bpm,
           let reading = HeartRateZones.evaluate(
               bpm: bpm,
               maxHeartRateBPM: maxHeartRateBPM,
               restingHeartRateBPM: restingHeartRateBPM
           ) {
            metrics.hrZone = reading.zone
            metrics.hrZoneProgress = reading.progressInZone
        } else {
            metrics.hrZone = nil
            metrics.hrZoneProgress = nil
        }

        // Auto-lap splits & average/lap pace
        if needsSplitRecoverySync {
            splitTracker.synchronizeRecovered(elapsedSeconds: metrics.seconds, totalMetres: metrics.metres)
            zoneTracker.synchronizeRecovered(elapsedSeconds: metrics.seconds)
            needsSplitRecoverySync = false
        }
        zoneTracker.record(elapsedSeconds: metrics.seconds, bpm: metrics.bpm, zone: metrics.hrZone, paused: paused)
        let hkAverageBPM = builder.statistics(for: HKQuantityType(.heartRate))?.averageQuantity()?.doubleValue(
            for: .count().unitDivided(by: .minute())
        )
        metrics.avgBPM = hkAverageBPM ?? zoneTracker.averageBPM
        metrics.currentZoneSeconds = metrics.hrZone.map { zoneTracker.seconds(inZone: $0) }
        if !paused, let watts = metrics.powerWatts, watts > 0 {
            powerSparkline.record(elapsedSeconds: metrics.seconds, value: watts.rounded())
            if powerSparkline.values.count >= 2 {
                metrics.powerHistory = powerSparkline.values
            }
        }
        metrics.avgSpeed = splitTracker.averageSpeedMetersPerSecond(elapsedSeconds: metrics.seconds, totalMetres: metrics.metres)
        metrics.currentLapPaceSecondsPerKm = splitTracker.currentLapPaceSecondsPerKm(elapsedSeconds: metrics.seconds, totalMetres: metrics.metres)
        if !paused, let newLap = splitTracker.update(elapsedSeconds: metrics.seconds, totalMetres: metrics.metres, bpm: metrics.bpm) {
            let event = HKWorkoutEvent(type: .lap, dateInterval: DateInterval(start: Date(), duration: 0), metadata: nil)
            Task { try? await builder.addWorkoutEvents([event]) }
            let unitName = activity == "swimming" ? "Lap \(newLap.displayNumber)" : "Kilometer \(newLap.displayNumber)"
            presentSplit(newLap, announcePrefix: unitName)
            WKInterfaceDevice.current().play(.success)
        }
        metrics.completedLaps = splitTracker.splits.count
        if let last = splitTracker.lastSplit {
            metrics.lastSplitIndex = last.displayNumber
            metrics.lastSplitIsManual = last.isManual
            metrics.lastSplitPaceSecondsPerKm = last.paceSecondsPerKm
            metrics.lastSplitSpeedMetersPerSecond = last.speedMetersPerSecond
            metrics.lastSplitDurationSeconds = last.durationSeconds
        }

        advance(manual: false)
        updateStepCoaching()
        sendMetrics()
    }

    private func updateStepCoaching() {
        guard let record, let step = record.current else {
            metrics.stepTitle = nil
            metrics.stepRemaining = nil
            metrics.targetRange = nil
            metrics.guidance = nil
            metrics.gaugePosition = nil
            return
        }
        metrics.stepTitle = step.displayName ?? "Step \(record.index + 1) of \(max(1, record.totalSteps))"
        metrics.stepRemaining = Self.remainingText(for: step, record: record, metrics: metrics)

        if let eval = targetCoach.evaluate(
            step: step,
            stepIndex: record.index,
            elapsedSeconds: metrics.seconds,
            stepElapsedSeconds: max(0, metrics.seconds - record.startSeconds),
            speedMetersPerSecond: metrics.speed,
            bpm: metrics.bpm,
            powerWatts: metrics.powerWatts,
            cadenceSPM: metrics.cadenceSPM,
            maxHeartRateBPM: maxHeartRateBPM,
            restingHeartRateBPM: restingHeartRateBPM
        ) {
            metrics.targetRange = eval.rangeLabel
            metrics.guidance = eval.guidance.rawValue
            metrics.gaugePosition = eval.gaugePosition
            if !metrics.paused && eval.shouldCue {
                switch eval.guidance {
                case .speedUp: WKInterfaceDevice.current().play(.directionUp)
                case .slowDown: WKInterfaceDevice.current().play(.directionDown)
                case .inZone: break
                }
                speakIfEnabled(eval.cueText)
            }
        } else {
            metrics.targetRange = nil
            metrics.guidance = nil
            metrics.gaugePosition = nil
        }
    }

    private static func remainingText(for step: PlannedWorkoutStep, record: WatchRunRecord, metrics: RunMetrics) -> String? {
        guard let goal = step.goalValue, goal > 0 else { return nil }
        switch step.goalKind {
        case .distanceMeters:
            let left = max(0, goal - (metrics.metres - record.startMetres))
            return left >= 1000 ? String(format: "%.2f km", left / 1000) : "\(Int(left.rounded())) m"
        case .timeSeconds:
            let left = max(0, goal - (metrics.seconds - record.startSeconds))
            return RunMetrics.clock(left)
        case .energyKcal:
            let left = max(0, goal - ((metrics.activeKcal ?? 0) - record.startKcal))
            return "\(Int(left.rounded())) kcal"
        case .open:
            return nil
        }
    }

    private func presentSplit(_ split: RunSplit, announcePrefix: String) {
        splitBanner = split
        splitBannerTask?.cancel()
        splitBannerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            if self?.splitBanner?.index == split.index {
                self?.splitBanner = nil
            }
        }
        if metrics.resolvedActivity == "cycling", let mps = split.speedMetersPerSecond {
            speakIfEnabled(String(format: "%@. %.1f kilometers per hour.", announcePrefix, mps * 3.6))
        } else if let paceSec = split.paceSecondsPerKm, metrics.resolvedActivity != "swimming" {
            let spoken = TargetZoneCoach.spokenPace(paceSec)
            speakIfEnabled("\(announcePrefix). Pace \(spoken).")
        } else {
            speakIfEnabled("\(announcePrefix) complete.")
        }
    }

    private func speakIfEnabled(_ text: String) {
        guard voiceCuesEnabled, !text.isEmpty else { return }
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? audio.setActive(true)
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.04
        speechSynthesizer.speak(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if !self.speechSynthesizer.isSpeaking {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if !self.speechSynthesizer.isSpeaking {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    private func sendMetrics() {
        guard let session, !sending, let data = try? JSONEncoder().encode(metrics) else { return }
        sending = true
        Task {
            defer { self.sending = false }
            try? await session.sendToRemoteWorkoutSession(data: data)
        }
    }

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        Task { @MainActor in self.update(workoutBuilder) }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {
        Task { @MainActor in self.update(workoutBuilder) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didGenerate event: HKWorkoutEvent) {
        Task { @MainActor in
            guard self.session === workoutSession, self.autoPauseEnabled else { return }
            let activity = self.record?.resolvedActivity ?? "running"
            guard activity == "running" || activity == "cycling" else { return }
            switch event.type {
            case .motionPaused:
                if workoutSession.state == .running {
                    self.wasAutoPaused = true
                    self.metrics.autoPaused = true
                    workoutSession.pause()
                    WKInterfaceDevice.current().play(.stop)
                }
            case .motionResumed:
                if workoutSession.state == .paused && self.wasAutoPaused {
                    self.wasAutoPaused = false
                    self.metrics.autoPaused = false
                    workoutSession.resume()
                    WKInterfaceDevice.current().play(.start)
                }
            default:
                break
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            guard self.session === workoutSession else { return }
            if toState == .ended { self.uncertain() }
            else { self.update(workoutSession.associatedWorkoutBuilder()) }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        Task { @MainActor in
            if self.session === workoutSession { self.uncertain() }
        }
    }
}
