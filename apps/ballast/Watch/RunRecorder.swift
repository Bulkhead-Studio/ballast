// RunRecorder — The watch owns the session, route and single Health save.
// INVARIANT: Persist the execution before collecting and the finish intent before calling HealthKit.
// WHY: A relaunch may recover an active recording. It must never repeat an uncertain save.
import HealthKit
import WatchKit
import CoreLocation
import BulkheadHealth
import Observation

@MainActor @Observable
final class RunRecorder: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    private let store = HKHealthStore()
    private let url = URL.applicationSupportDirectory.appending(path: "Run.json")
    private var session: HKWorkoutSession?
    private var routeTask: Task<Void, Never>?
    private var sending = false
    private var routeStart = Date.distantPast
    private(set) var record: WatchRunRecord?
    private(set) var metrics = RunMetrics()
    private(set) var busy = false
    private(set) var routeIssue = false
    var message: String?
    var active: Bool { record != nil || busy }

    func start(
        plan: WatchRunPlan?,
        includeRoute: Bool,
        activityType: HKWorkoutActivityType = .running,
        locationType: HKWorkoutSessionLocationType = .outdoor
    ) async {
        guard !active else { return }
        if let plan, !plan.isCurrent(), activityType == .running {
            // Allow phone-launched plans explicitly even if scheduled later today/future,
            // while standalone Watch run list still filters to current day.
        }
        busy = true
        defer { busy = false }
        let activityName = Self.activityKey(for: activityType)
        let allowRoute = includeRoute && locationType == .outdoor && activityType != .swimming
        do {
            var write: Set<HKSampleType> = [HKObjectType.workoutType()]
            var read: Set<HKObjectType> = [HKObjectType.workoutType(), HKQuantityType(.heartRate),
                                          HKQuantityType(.activeEnergyBurned)]
            switch activityType {
            case .cycling:
                read.insert(HKQuantityType(.distanceCycling))
                read.insert(HKQuantityType(.cyclingSpeed))
            case .swimming:
                read.insert(HKQuantityType(.distanceSwimming))
            case .walking:
                read.insert(HKQuantityType(.distanceWalkingRunning))
                read.insert(HKQuantityType(.walkingSpeed))
            default:
                read.insert(HKQuantityType(.distanceWalkingRunning))
                read.insert(HKQuantityType(.runningSpeed))
            }
            if allowRoute {
                write.insert(HKSeriesType.workoutRoute())
                read.insert(HKSeriesType.workoutRoute())
            }
            try await store.requestAuthorization(toShare: write, read: read)
            guard store.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized else {
                throw CocoaError(.fileWriteNoPermission)
            }
            let config = HKWorkoutConfiguration()
            config.activityType = activityType
            config.locationType = activityType == .swimming ? .indoor : locationType
            let workout = try HKWorkoutSession(healthStore: store, configuration: config)
            let run = WatchRunRecord(
                plan: plan,
                includeRoute: allowRoute,
                activityType: activityName,
                indoor: config.locationType == .indoor
            )
            try save(run)
            session = workout
            workout.delegate = self
            let builder = workout.associatedWorkoutBuilder()
            builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
            builder.delegate = self
            metrics = RunMetrics(activityType: activityName)
            routeIssue = false
            workout.startActivity(with: run.startedAt)
            try await builder.beginCollection(at: run.startedAt)
            try await builder.addMetadata(run.metadata)
            if session === workout { follow(workout, run: run) }
        } catch {
            discard()
            message = "Couldn’t start workout. Check Health access on your Watch."
        }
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
            metrics = RunMetrics(activityType: run.resolvedActivity)
            workout.delegate = self
            workout.associatedWorkoutBuilder().delegate = self
            follow(workout, run: run)
        } catch {
            message = "Couldn’t restore the workout. Unlock the Watch and retry."
        }
    }

    func togglePause() {
        guard !busy, let session else { return }
        if session.state == .running { session.pause() }
        else if session.state == .paused { session.resume() }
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
            message = routeIssue ? "Run saved in Health. Your route may be incomplete." : "Run saved in Apple Health."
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
        message = "Recording interrupted. Check Apple Health. Ballast won’t try to save this run again."
    }

    private func clear() {
        routeTask?.cancel()
        routeTask = nil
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
                    try await route.insertRouteData([point])
                }
            } catch { if !Task.isCancelled { self?.routeIssue = true } }
        }
    }

    func advance(manual: Bool) {
        guard !metrics.paused, var run = record, run.advance(seconds: metrics.seconds, metres: metrics.metres, manual: manual) else { return }
        do {
            try save(run)
            WKInterfaceDevice.current().play(.directionUp)
        } catch { message = "Couldn’t save the interval. Check Watch storage." }
    }

    private func update(_ builder: HKLiveWorkoutBuilder) {
        guard let session, session.associatedWorkoutBuilder() === builder else { return }
        let paused = session.state == .paused
        if metrics.paused && !paused { routeStart = .now }
        let activity = record?.resolvedActivity ?? Self.activityKey(for: session.workoutConfiguration.activityType)
        metrics.activityType = activity
        metrics.paused = paused
        let distanceType: HKQuantityTypeIdentifier = switch activity {
        case "cycling": .distanceCycling
        case "swimming": .distanceSwimming
        default: .distanceWalkingRunning
        }
        metrics.metres = builder.statistics(for: HKQuantityType(distanceType))?.sumQuantity()?.doubleValue(for: .meter()) ?? 0
        metrics.seconds = builder.elapsedTime
        metrics.bpm = builder.statistics(for: HKQuantityType(.heartRate))?.mostRecentQuantity()?.doubleValue(
            for: .count().unitDivided(by: .minute()))
        switch activity {
        case "cycling":
            metrics.speed = builder.statistics(for: HKQuantityType(.cyclingSpeed))?.mostRecentQuantity()?.doubleValue(
                for: .meter().unitDivided(by: .second()))
        case "walking":
            metrics.speed = builder.statistics(for: HKQuantityType(.walkingSpeed))?.mostRecentQuantity()?.doubleValue(
                for: .meter().unitDivided(by: .second()))
        case "swimming":
            metrics.speed = nil
        default:
            metrics.speed = builder.statistics(for: HKQuantityType(.runningSpeed))?.mostRecentQuantity()?.doubleValue(
                for: .meter().unitDivided(by: .second()))
        }
        advance(manual: false)
        sendMetrics()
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
