// WorkoutFinishTests — Synthetic delivery through the production completion pipeline.
// INVARIANT: Watch replay, Health import and relaunch share one durable event.
// WHY: A callback may wake an expensive external workflow. The receiver can deduplicate retries.
import Foundation
import BulkheadCore
import Testing
@testable import BulkheadHealth

private actor FinishReceiver: WebhookTransport {
    var deliveries: [Data] = []
    func send(_ request: URLRequest, body: Data, preferBackground: Bool) async throws -> Int {
        #expect(request.value(forHTTPHeaderField: "X-Ballast-Event") == "workout.finished")
        #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == request.value(forHTTPHeaderField: "X-Ballast-Delivery-ID"))
        deliveries.append(body)
        return deliveries.count == 1 ? 503 : 204
    }
}

@Test func finishReplayAndRetry() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let now = Date()
    let endpoint = try #require(URL(string: "https://hooks.example.test/finished"))
    let config = WebhookConfiguration(endpointURL: endpoint, isEnabled: true, authMode: .none, finishesSince: now.addingTimeInterval(-1))
    let transport = FinishReceiver()
    func make() -> WebhookDispatcher {
        WebhookDispatcher(configuration: config, transport: transport, queueFileURL: dir.appendingPathComponent("queue"))
    }
    let first = make()
    await first.setReviewSince(now.addingTimeInterval(-1))
    let event = WorkoutFinish(id: UUID(), finishedAt: now, sport: .strength, sessionID: UUID())
    await first.receive(.init(id: UUID(), finishedAt: now.addingTimeInterval(-300), sport: .run), now: now)
    await first.receive(event, now: now)
    await first.receive(.init(id: event.id, finishedAt: now, sport: .strength), now: now)
    #expect(await first.pendingDeliveries().count == 1)
    let persisted = try String(contentsOf: dir.appendingPathComponent("queue"), encoding: .utf8)
    #expect(!persisted.contains("hooks.example.test"))
    let restarted = make()
    await restarted.setReviewSince(now.addingTimeInterval(-1))
    #expect(await restarted.nextReview()?.id == event.id)
    await restarted.completeReview(event.id)
    await restarted.receive(event, now: now)
    #expect(await restarted.flushQueue(now: now.addingTimeInterval(60)) == 1)
    let last = make()
    await last.setReviewSince(now.addingTimeInterval(-1))
    await last.receive(event, now: now)
    #expect(await last.nextReview() == nil)
    let payloads = await transport.deliveries
    #expect(payloads.count == 2)
    let decoded = try payloads.map { try BulkheadHealthCodec.makeDecoder().decode(WebhookEventPayload.self, from: $0) }
    #expect(decoded.first == decoded.last)
    #expect(decoded.first?.deliveryID == event.id)
    #expect(decoded.first?.finish?.sessionID == event.sessionID)
    #expect(decoded.first?.workout == nil && decoded.first?.dailySummary == nil)
}

@Test func disablingCancelsBothQueues() async throws {
    let now = Date()
    let transport = FinishReceiver()
    let hook = WebhookDispatcher(configuration: .init(endpointURL: URL(string: "https://example.test"), isEnabled: true,
        authMode: .none, finishesSince: now.addingTimeInterval(-1)), transport: transport)
    await hook.setReviewSince(now.addingTimeInterval(-1))
    await hook.receive(.init(id: UUID(), finishedAt: now, sport: .run), now: now)
    #expect(await hook.nextReview() != nil)
    await hook.setReviewSince(nil)
    await hook.updateConfiguration(.init())
    #expect(await hook.nextReview() == nil)
    #expect(await hook.flushQueue(now: now.addingTimeInterval(3600)) == 0)
    #expect(await transport.deliveries.count == 1)
}

private actor OfflineReceiver: WebhookTransport {
    var calls = 0
    func send(_ request: URLRequest, body: Data, preferBackground: Bool) async throws -> Int {
        calls += 1
        return 503
    }
}

@Test func withdrawWebhookConsentBeforeRetryKeepsLocalReviewIndependent() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    let now = Date()
    let receiver = OfflineReceiver()
    _ = try router.updateConfig(.init(privateWebhooksScope: true, features: .init()))
    let hook = WebhookDispatcher(configuration: .init(endpointURL: URL(string: "https://example.test"), isEnabled: true,
        authMode: .none, finishesSince: now.addingTimeInterval(-1)), transport: receiver, permissions: store)
    await hook.receive(.init(id: UUID(), finishedAt: now, sport: .run), now: now)
    #expect(await hook.pendingDeliveries().count == 1)
    _ = try router.updateConfig(.init(privateWebhooksScope: false))
    await hook.setReviewSince(now.addingTimeInterval(-1))
    let lift = WorkoutFinish(id: UUID(), finishedAt: now, sport: .strength)
    await hook.receive(lift, now: now)
    #expect(await hook.flushQueue(now: now.addingTimeInterval(60)) == 0)
    #expect(await hook.pendingDeliveries().isEmpty)
    #expect(await hook.nextReview() == lift)
    #expect(await receiver.calls == 1)
}

@Test func privateHealthRetriesDoNotOutliveTheirFeatures() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let receiver = OfflineReceiver()
    let now = Date()
    func make() -> WebhookDispatcher {
        WebhookDispatcher(configuration: .init(endpointURL: URL(string: "https://example.test"), isEnabled: true,
            authMode: .none), transport: receiver, queueFileURL: dir.appendingPathComponent("queue"))
    }
    let hook = make()
    await hook.selectFeatures(.init())
    let day = DailyHealthSummary(day: "2026-01-01", recovery: .init(hrvSDNNMs: 58))
    let payload = WebhookEventPayload(event: .dailyUpdated, dailySummary: day)
    _ = await hook.dispatch(payload, now: now)
    #expect(await hook.pendingDeliveries().count == 1)
    let restarted = make()
    await restarted.selectFeatures(.init(recovery: false))
    _ = await restarted.dispatch(payload, now: now)
    #expect(await restarted.pendingDeliveries().isEmpty)
    #expect(await restarted.flushQueue(now: now.addingTimeInterval(120)) == 0)
    #expect(await receiver.calls == 1)
}

@Test func reviewWaitsForFinishedSetsEvenWhenHealthArrivesFirst() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CoordinatedContainerFileStore(rootURL: dir)
    let router = BallastCommandRouter(store: store)
    let receiver = OfflineReceiver()
    let now = Date()
    _ = try router.updateConfig(.init(privateWebhooksScope: true, features: .init()))
    let hook = WebhookDispatcher(configuration: .init(endpointURL: URL(string: "https://example.test"), isEnabled: true,
        authMode: .none, finishesSince: now.addingTimeInterval(-1)), transport: receiver, permissions: store)
    await hook.setReviewSince(now.addingTimeInterval(-1))
    let exercise = try #require(StrengthLibrary().variant("pushup")?.prescription())
    let slot = TrainingSlot(day: "2027-03-09", title: "Lift", activity: "strength_training", exercises: [exercise])
    let execution = UUID()
    var calendar = TrainingCalendar()
    calendar.entries = [.init(slot: slot)]
    try calendar.performLift(.init(id: execution, sessionID: slot.id, revision: 0, action: .startWithHealth), now: now)
    try router.persist(calendar)
    await hook.receive(.init(id: execution, finishedAt: now, sport: .strength))
    #expect(await receiver.calls == 1)
    #expect(await hook.nextReview() == nil)
    while let step = calendar.entries[0].lift?.next {
        try calendar.performLift(.init(sessionID: slot.id, revision: calendar.revision,
                                       action: .recordSet(step.id, .init(segments: [.init(count: 5)]))), now: now)
    }
    try calendar.performLift(.init(sessionID: slot.id, revision: calendar.revision, action: .finish(effort: nil)), now: now)
    try router.persist(calendar)
    let completed = try #require(WorkoutFinish(calendar.entries[0]))
    await hook.receive(completed)
    #expect(await hook.nextReview()?.sessionID == slot.id)
    await hook.completeReview(completed.id)
    #expect(await hook.nextReview() == nil)
    #expect(await receiver.calls == 1)
}

private actor SuspendedReceiver: WebhookTransport {
    var calls = 0
    var pending: CheckedContinuation<Int, Never>?
    func send(_ request: URLRequest, body: Data, preferBackground: Bool) async throws -> Int {
        calls += 1
        if calls > 1 { return 204 }
        return await withCheckedContinuation { pending = $0 }
    }
    func fail() { pending?.resume(returning: 503) }
}

@Test func anInFlightFailureCannotRequeueADisabledSport() async throws {
    let now = Date()
    let receiver = SuspendedReceiver()
    let hook = WebhookDispatcher(configuration: .init(endpointURL: URL(string: "https://example.test"), isEnabled: true,
        authMode: .none, finishesSince: now.addingTimeInterval(-1)), transport: receiver)
    await hook.selectFeatures(.init())
    let sending = Task { await hook.receive(.init(id: UUID(), finishedAt: now, sport: .run)) }
    while await receiver.calls == 0 { await Task.yield() }
    await hook.selectFeatures(.init(running: false))
    await receiver.fail()
    #expect(await sending.value)
    #expect(await hook.pendingDeliveries().isEmpty)
    #expect(await hook.flushQueue(now: now.addingTimeInterval(60)) == 0)
    #expect(await receiver.calls == 1)
}
