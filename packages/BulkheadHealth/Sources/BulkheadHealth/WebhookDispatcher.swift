// WebhookDispatcher — Generic background-capable webhook delivery with Keychain auth & offline queue.
// INVARIANT: Secrets live strictly in KeychainStore (never UserDefaults or iCloud); deliveries carry
// idempotent deliveryID + optional HMAC-SHA256 signature and survive offline/background retries.
// WHY: Bridges Ballast health deltas to T3 /api/hooks/..., n8n, Home Assistant, or any user endpoint.

import Foundation
import CryptoKit
import BulkheadCore

public enum WebhookAuthMode: String, Codable, CaseIterable, Sendable {
    case none
    case bearer
    case hmacSHA256
    case bearerAndHMAC

    public var displayName: String {
        switch self {
        case .none: return "None"
        case .bearer: return "Bearer Token"
        case .hmacSHA256: return "HMAC-SHA256"
        case .bearerAndHMAC: return "Bearer + HMAC-SHA256"
        }
    }
}

public struct WebhookConfiguration: Codable, Equatable, Sendable {
    public static let secretKeychainAccount = "ballast.webhook.secret"

    public var endpointURL: URL?
    public var isEnabled: Bool
    public var authMode: WebhookAuthMode
    public var customHeaderName: String?
    /// When set, only emit minimal completion events after this opt-in. Never backfill.
    public var finishesSince: Date?

    public init(
        endpointURL: URL? = nil,
        isEnabled: Bool = false,
        authMode: WebhookAuthMode = .bearerAndHMAC,
        customHeaderName: String? = nil,
        finishesSince: Date? = nil
    ) {
        self.endpointURL = endpointURL
        self.isEnabled = isEnabled
        self.authMode = authMode
        self.customHeaderName = customHeaderName
        self.finishesSince = finishesSince
    }
}

public struct WebhookEventPayload: Codable, Equatable, Sendable {
    public enum EventKind: String, Codable, Sendable {
        case workoutFinished = "workout.finished"
        case workoutSynced = "workout.synced"
        case dailyUpdated = "daily.updated"
        case ping = "ballast.ping"
    }

    public let schemaVersion: Int
    public let deliveryID: UUID
    public let event: EventKind
    public let vessel: String
    public let timestamp: Date
    public let finish: WorkoutFinish?
    public let workout: WorkoutDeltaRecord?
    public let dailySummary: DailyHealthSummary?

    public init(
        schemaVersion: Int = BulkheadContainerLayout.schemaVersion,
        deliveryID: UUID = UUID(),
        event: EventKind,
        vessel: String = BulkheadVessel.ballast.rawValue,
        timestamp: Date = Date(),
        finish: WorkoutFinish? = nil,
        workout: WorkoutDeltaRecord? = nil,
        dailySummary: DailyHealthSummary? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.deliveryID = deliveryID
        self.event = event
        self.vessel = vessel
        self.timestamp = timestamp
        self.finish = finish
        self.workout = workout
        self.dailySummary = dailySummary
    }
}

public struct PendingWebhookDelivery: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID { payload.deliveryID }
    public let payload: WebhookEventPayload
    // Webhook URLs can themselves carry a private trigger key. Never persist one in the queue.
    let receiver: Data
    static func fingerprint(_ url: URL) -> Data { Data(SHA256.hash(data: Data(url.absoluteString.utf8))) }
    public var attempts: Int
    public var nextRetryAt: Date
    public var lastError: String?

    public init(
        payload: WebhookEventPayload,
        endpointURL: URL,
        attempts: Int = 0,
        nextRetryAt: Date = Date(),
        lastError: String? = nil
    ) {
        self.payload = payload
        self.receiver = Self.fingerprint(endpointURL)
        self.attempts = attempts
        self.nextRetryAt = nextRetryAt
        self.lastError = lastError
    }

    private enum CodingKeys: String, CodingKey { case payload, receiver, attempts, nextRetryAt, lastError }
    private enum Legacy: String, CodingKey { case endpointURL }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        payload = try c.decode(WebhookEventPayload.self, forKey: .payload)
        attempts = try c.decode(Int.self, forKey: .attempts)
        nextRetryAt = try c.decode(Date.self, forKey: .nextRetryAt)
        lastError = nil
        if let hash = try c.decodeIfPresent(Data.self, forKey: .receiver) {
            receiver = hash
        } else {
            let legacy = try decoder.container(keyedBy: Legacy.self)
            receiver = Self.fingerprint(try legacy.decode(URL.self, forKey: .endpointURL))
        }
    }
}

public struct WebhookDeliveryReceipt: Equatable, Sendable {
    public let deliveryID: UUID
    public let statusCode: Int
    public let latencyMs: Int
    public let accepted: Bool

    public init(deliveryID: UUID, statusCode: Int, latencyMs: Int, accepted: Bool) {
        self.deliveryID = deliveryID
        self.statusCode = statusCode
        self.latencyMs = latencyMs
        self.accepted = accepted
    }
}

public enum WebhookError: Error, Equatable, LocalizedError, Sendable {
    case notConfigured
    case insecureScheme(String)
    case missingSecret
    case nonSuccessHTTPStatus(Int)
    case transportFailure(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "Webhook endpoint URL is not configured"
        case .insecureScheme(let scheme): return "Webhook scheme '\(scheme)' is not allowed (use https or localhost http)"
        case .missingSecret: return "Webhook authentication requires a secret stored in Keychain"
        case .nonSuccessHTTPStatus(let code): return "Webhook returned HTTP \(code)"
        case .transportFailure(let message): return "Webhook transport failed: \(message)"
        }
    }
}

public protocol WebhookTransport: Sendable {
    func send(_ request: URLRequest, body: Data, preferBackground: Bool) async throws -> Int
}

/// The durable queue owns retries, including after suspension. A scheduled upload isn't an HTTP receipt.
public final class URLSessionWebhookTransport: NSObject, WebhookTransport, URLSessionTaskDelegate, Sendable {
    private let foregroundSession: URLSession

    public init(foregroundConfiguration: URLSessionConfiguration = .ephemeral) {
        foregroundConfiguration.timeoutIntervalForRequest = 15
        foregroundConfiguration.waitsForConnectivity = false
        self.foregroundSession = URLSession(configuration: foregroundConfiguration)
        super.init()
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                           completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    public func send(_ request: URLRequest, body: Data, preferBackground: Bool) async throws -> Int {
        let (_, response) = try await foregroundSession.upload(for: request, from: body, delegate: self)
        guard let http = response as? HTTPURLResponse else { throw WebhookError.transportFailure("No HTTP response") }
        return http.statusCode
    }
}

public actor WebhookDispatcher {
    private let permissions: (any HealthContainerStore)?
    private let keychain: any KeychainStore
    private let transport: any WebhookTransport
    private let queueFileURL: URL?
    private let maxAttempts: Int
    private let maxQueueSize: Int
    private var configuration: WebhookConfiguration
    private var state = WorkoutDeliveryState()
    private var draining = false
    private var reviewSince: Date?
    private var features: BallastFeatures?
    private var lastReceipt: Date?
    public func lastSent() -> Date? { lastReceipt }

    public func selectFeatures(_ selection: BallastFeatures) {
        if let features, features != selection { revision += 1 }
        features = selection
        state.reviews.removeAll { !selection.allows($0) }
        state.pending.removeAll { !selection.permits($0.payload) }
        persistQueue()
    }

    // Shortcuts can withdraw consent while Ballast is open. Check just before each attempt,
    // including retry, and again after any suspension before retaining a failed payload.
    private func allowed(_ payload: WebhookEventPayload) -> Bool {
        guard features?.permits(payload) != false else { return false }
        guard let permissions else { return true }
        guard let saved = try? permissions.loadConfig(), saved.scopes.privateWebhooks else { return false }
        return saved.features?.permits(payload) != false
    }

    private var revision = 0
    private var pendingQueue: [PendingWebhookDelivery] {
        get { state.pending }
        set { state.pending = newValue }
    }

    public init(
        configuration: WebhookConfiguration = WebhookConfiguration(),
        keychain: any KeychainStore = SecurityKeychainStore(),
        transport: any WebhookTransport = URLSessionWebhookTransport(),
        queueFileURL: URL? = nil,
        maxAttempts: Int = 8,
        maxQueueSize: Int = 200,
        permissions: (any HealthContainerStore)? = nil
    ) {
        self.permissions = permissions
        self.configuration = configuration
        self.keychain = keychain
        self.transport = transport
        self.queueFileURL = queueFileURL
        self.maxAttempts = max(1, maxAttempts)
        self.maxQueueSize = max(1, maxQueueSize)
        if let queueFileURL, let data = try? Data(contentsOf: queueFileURL) {
            let decoder = BulkheadHealthCodec.makeDecoder()
            if let loaded = (try? JSONDecoder().decode(WorkoutDeliveryState.self, from: data))
                ?? (try? decoder.decode(WorkoutDeliveryState.self, from: data)) {
                state = loaded
            } else if let pending = try? decoder.decode([PendingWebhookDelivery].self, from: data) {
                state.pending = pending
            }
            state.pending.removeAll {
                !configuration.isEnabled || $0.receiver != configuration.endpointURL.map(PendingWebhookDelivery.fingerprint) ||
                    ($0.payload.event == .workoutFinished) != (configuration.finishesSince != nil)
            }
        }
    }

    public func setReviewSince(_ date: Date?) {
        reviewSince = date
        state.reviews.removeAll { $0.finishedAt <= (date ?? Date.distantFuture) }
        persistQueue()
    }

    public func nextReview() -> WorkoutFinish? {
        guard reviewSince != nil, !state.reviews.isEmpty else { return nil }
        guard let permissions else { return state.reviews.first }
        guard let calendar = try? BallastCommandRouter(store: permissions).trainingCalendar() else { return nil }
        // Health often arrives before the last Watch batch. Only the finished log can
        // release that lift for review. Other sessions may proceed while it catches up.
        for candidate in state.reviews {
            guard let entry = calendar.entries.first(where: { $0.lift?.id == candidate.id }) else { return candidate }
            if let completed = WorkoutFinish(entry) { return completed }
        }
        return nil
    }

    public func completeReview(_ id: UUID) {
        state.reviews.removeAll { $0.id == id }
        persistQueue()
    }

    /// False means the caller must replay the event before advancing its Health anchor.
    @discardableResult public func receive(_ event: WorkoutFinish, now: Date = Date()) async -> Bool {
        guard features?.allows(event) != false else { return true }
        let send = configuration.isEnabled && configuration.endpointURL != nil &&
            event.finishedAt > (configuration.finishesSince ?? .distantFuture)
        let review = event.finishedAt > (reviewSince ?? .distantFuture)
        let before = state
        guard (send || review), event.finishedAt <= now.addingTimeInterval(120), state.remember(event) else { return true }
        if review {
            state.reviews.append(event)
            if state.reviews.count > maxQueueSize { state.reviews.removeFirst() }
        }
        if send, let url = configuration.endpointURL {
            let payload = WebhookEventPayload(deliveryID: event.id, event: .workoutFinished,
                                              timestamp: event.finishedAt, finish: event)
            if allowed(payload) {
                pendingQueue.append(.init(payload: payload, endpointURL: url, attempts: 0, nextRetryAt: now, lastError: nil))
                if pendingQueue.count > maxQueueSize { pendingQueue.removeFirst() }
            }
        }
        // The seen marker and both queues commit together, before the first network attempt.
        guard persistQueue() else {
            state = before
            return false
        }
        if send { _ = await flushQueue(now: now) }
        return true
    }

    public func currentConfiguration() -> WebhookConfiguration {
        configuration
    }

    public func updateConfiguration(_ newConfiguration: WebhookConfiguration) {
        guard configuration != newConfiguration else { return }
        revision += 1
        pendingQueue.removeAll()
        configuration = newConfiguration
        persistQueue()
    }

    public func setSecret(_ secret: String) throws {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try keychain.delete(account: WebhookConfiguration.secretKeychainAccount)
        } else {
            try keychain.setString(trimmed, forAccount: WebhookConfiguration.secretKeychainAccount)
        }
    }

    public func clearSecret() throws {
        try keychain.delete(account: WebhookConfiguration.secretKeychainAccount)
    }

    public func hasSecret() -> Bool {
        keychain.hasValue(forAccount: WebhookConfiguration.secretKeychainAccount)
    }

    public func pendingDeliveries() -> [PendingWebhookDelivery] {
        pendingQueue
    }

    /// Sends a live foreground ping to validate endpoint URL, TLS/host safety, and Keychain credentials.
    public func sendPing(now: Date = Date()) async throws -> WebhookDeliveryReceipt {
        let payload = WebhookEventPayload(event: .ping, timestamp: now)
        guard let url = configuration.endpointURL else {
            throw WebhookError.notConfigured
        }
        return try await deliverNow(payload: payload, endpointURL: url, preferBackground: false)
    }

    /// Dispatches a health event when webhooks are enabled, buffering into the durable retry queue on failure.
    @discardableResult
    public func dispatch(
        _ payload: WebhookEventPayload,
        preferBackground: Bool = false,
        now: Date = Date()
    ) async -> WebhookDeliveryReceipt? {
        guard configuration.isEnabled, configuration.finishesSince == nil, let url = configuration.endpointURL, allowed(payload) else {
            return nil
        }
        let startRevision = revision
        do {
            let receipt = try await deliverNow(payload: payload, endpointURL: url, preferBackground: preferBackground)
            return receipt
        } catch {
            guard startRevision == revision, allowed(payload) else { return nil }
            enqueueRetry(payload: payload, endpointURL: url, error: error, now: now)
            return nil
        }
    }

    /// Attempts to drain due offline/failed deliveries using exponential backoff.
    @discardableResult
    public func flushQueue(now: Date = Date(), preferBackground: Bool = false) async -> Int {
        guard !draining, configuration.isEnabled, let url = configuration.endpointURL, !pendingQueue.isEmpty else { return 0 }
        draining = true
        defer { draining = false }
        var count = 0
        let startRevision = revision
        while startRevision == revision, !Task.isCancelled,
              var item = pendingQueue.first(where: { $0.nextRetryAt <= now && $0.receiver == PendingWebhookDelivery.fingerprint(url) }) {
            guard allowed(item.payload) else {
                pendingQueue.removeAll { $0.id == item.id }
                persistQueue()
                continue
            }
            do {
                _ = try await deliverNow(payload: item.payload, endpointURL: url, preferBackground: preferBackground)
                guard startRevision == revision else { break }
                pendingQueue.removeAll { $0.id == item.id }
                if item.payload.event == .workoutFinished { lastReceipt = Date() }
                count += 1
            } catch {
                guard startRevision == revision else { break }
                pendingQueue.removeAll { $0.id == item.id }
                item.attempts += 1
                if item.attempts < maxAttempts, allowed(item.payload) {
                    item.lastError = "Delivery failed"
                    item.nextRetryAt = now.addingTimeInterval(min(3600, pow(2.0, Double(item.attempts)) * 15))
                    pendingQueue.append(item)
                }
            }
            persistQueue()
        }
        return count
    }

    // MARK: - Request Construction & Signing

    public static func validateEndpointURL(_ url: URL) throws {
        let scheme = (url.scheme ?? "").lowercased()
        let host = (url.host ?? "").lowercased()
        guard !host.isEmpty, url.user == nil, url.password == nil, url.fragment == nil else { throw WebhookError.notConfigured }
        if scheme == "https" {
            return
        }
        if scheme == "http" && (host == "localhost" || host == "127.0.0.1" || host == "::1") {
            return
        }
        throw WebhookError.insecureScheme(scheme.isEmpty ? "<empty>" : scheme)
    }

    public static func hmacSHA256Hex(body: Data, timestamp: String, secret: String) -> String {
        var signed = Data(timestamp.utf8)
        signed.append(Data(".".utf8))
        signed.append(body)
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: signed, using: key)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    private func deliverNow(
        payload: WebhookEventPayload,
        endpointURL: URL,
        preferBackground: Bool
    ) async throws -> WebhookDeliveryReceipt {
        guard allowed(payload) else { throw WebhookError.notConfigured }
        try Self.validateEndpointURL(endpointURL)

        let body = try BulkheadHealthCodec.makeEncoder().encode(payload)
        let timestamp = String(Int(Date().timeIntervalSince1970))
        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("BulkheadBallast/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue(payload.deliveryID.uuidString.lowercased(), forHTTPHeaderField: "X-Ballast-Delivery-ID")
        request.setValue(payload.deliveryID.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key")
        request.setValue(payload.event.rawValue, forHTTPHeaderField: "X-Ballast-Event")
        request.setValue(timestamp, forHTTPHeaderField: "X-Ballast-Timestamp")

        if configuration.authMode != .none {
            guard let secret = try keychain.string(forAccount: WebhookConfiguration.secretKeychainAccount),
                  !secret.isEmpty else {
                throw WebhookError.missingSecret
            }
            switch configuration.authMode {
            case .none:
                break
            case .bearer:
                let header = configuration.customHeaderName?.trimmingCharacters(in: .whitespacesAndNewlines)
                if let header, !header.isEmpty {
                    request.setValue(secret, forHTTPHeaderField: header)
                } else {
                    request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
                }
            case .hmacSHA256:
                let sig = Self.hmacSHA256Hex(body: body, timestamp: timestamp, secret: secret)
                request.setValue("sha256=\(sig)", forHTTPHeaderField: "X-Ballast-Signature")
            case .bearerAndHMAC:
                request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
                let sig = Self.hmacSHA256Hex(body: body, timestamp: timestamp, secret: secret)
                request.setValue("sha256=\(sig)", forHTTPHeaderField: "X-Ballast-Signature")
            }
        }

        let started = Date()
        let statusCode: Int
        do {
            statusCode = try await transport.send(request, body: body, preferBackground: preferBackground)
        } catch let err as WebhookError {
            throw err
        } catch {
            throw WebhookError.transportFailure(error.localizedDescription)
        }

        let latencyMs = max(0, Int(Date().timeIntervalSince(started) * 1000))
        guard (200...299).contains(statusCode) else {
            throw WebhookError.nonSuccessHTTPStatus(statusCode)
        }
        return WebhookDeliveryReceipt(
            deliveryID: payload.deliveryID,
            statusCode: statusCode,
            latencyMs: latencyMs,
            accepted: true
        )
    }

    private func enqueueRetry(payload: WebhookEventPayload, endpointURL: URL, error: Error, now: Date) {
        if pendingQueue.contains(where: { $0.id == payload.deliveryID }) {
            return
        }
        let item = PendingWebhookDelivery(
            payload: payload,
            endpointURL: endpointURL,
            attempts: 1,
            nextRetryAt: now.addingTimeInterval(30),
            lastError: "Delivery failed"
        )
        pendingQueue.append(item)
        if pendingQueue.count > maxQueueSize {
            pendingQueue.removeFirst(pendingQueue.count - maxQueueSize)
        }
        persistQueue()
    }

    @discardableResult private func persistQueue() -> Bool {
        guard let queueFileURL else { return true }
        do {
            try FileManager.default.createDirectory(
                at: queueFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(state)
            #if os(iOS) || os(watchOS)
            try data.write(to: queueFileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: queueFileURL, options: [.atomic])
            #endif
            return true
        } catch {
            return false
        }
    }
}

private extension BallastFeatures {
    func permits(_ payload: WebhookEventPayload) -> Bool {
        guard training else { return false }
        if let finish = payload.finish, !allows(finish) { return false }
        if let workout = payload.workout, !includes(workout) { return false }
        if let day = payload.dailySummary {
            if !recovery && (day.sleep != nil || day.recovery != nil || day.activity != nil || day.bodyComposition != nil) {
                return false
            }
            if nutrition == .off && day.nutrition != nil { return false }
        }
        return true
    }
}
