// AfterRun — Opt-in local debriefs for newly finished runs on a paired iPhone.
// INVARIANT: Bind to one grant revision and client. Consume before launch, never retry.
// WHY: Delayed Health sync can batch runs and can also resend the entire archive.

import BulkheadHealth
import CryptoKit
import Foundation
import Observation
import Synchronization

@MainActor @Observable
final class AfterRun {
    typealias Client = ClientSetup.Client
    typealias Lookup = @Sendable (Client) async -> ClientSetup.State
    typealias Payload = @Sendable (_ pairing: UUID, _ grant: AgentGrant, _ ids: [UUID]) async throws -> String
    typealias Debrief = @Sendable (Client, String) async throws -> String

    private struct Selection: Codable {
        let name: String
        let grant: UUID
        let client: String
        let pairing: UUID
        var after: Date
        var paused: Bool
        var seen: Set<Data> = []
    }

    private let defaults: UserDefaults
    private static let key = "ballast.afterRun.v1"
    private let lookup: Lookup
    private let debrief: Debrief
    private var selection: Selection?
    @ObservationIgnored private var active: AgentGrant?
    @ObservationIgnored private var pending: [UUID] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var stopped = false
    @ObservationIgnored var payload: Payload?

    var agentID: String? { selection?.name }
    var client: Client? { selection.flatMap { Client(rawValue: $0.client) } }
    private(set) var result: String?
    private(set) var running = false

    init(defaults: UserDefaults = .standard, lookup: @escaping Lookup = ClientSetup.status,
         debrief: @escaping Debrief = RunDebrief.call) {
        self.defaults = defaults
        self.lookup = lookup
        self.debrief = debrief
        if let data = defaults.data(forKey: Self.key) {
            selection = try? JSONDecoder().decode(Selection.self, from: data)
        }
    }

    deinit {
        task?.cancel()
        expiry?.cancel()
    }

    // A missing iCloud document cannot tell us whether the user revoked the selection.
    func suspend() {
        cancel()
        active = nil
    }

    func shutdown() async {
        stopped = true
        expiry?.cancel()
        cancel()
        await task?.value
        task = nil
    }

    static func eligible(_ grant: AgentGrant, now: Date = .now) -> Bool {
        TrainingCalendar.validAgentID(grant.agentID) && grant.agentID != AgentGrant.builtInID &&
            grant.allows(.workoutsRead, now: now) &&
            grant.capabilities.isSubset(of: [.workoutsRead, .settingsRead])
    }

    func select(_ grant: AgentGrant?, client: Client?, pairing: UUID, now: Date = .now) {
        guard let grant, let client, Self.eligible(grant, now: now) else { disable(); return }
        cancel()
        save(Selection(name: grant.agentID, grant: grant.id, client: client.rawValue,
                       pairing: pairing, after: now, paused: paused))
        activate(grant)
    }

    func update(grants: [AgentGrant], pairing: UUID?, paused: Bool, now: Date = .now) {
        self.paused = paused
        guard var choice = selection else { return }
        guard pairing == choice.pairing, client != nil,
              let grant = grants.first(where: { $0.id == choice.grant && $0.agentID == choice.name }),
              Self.eligible(grant, now: now) else { disable(); return }
        if paused != choice.paused {
            cancel()
            choice.paused = paused
            choice.after = max(choice.after, now)
            save(choice)
        }
        if active != grant {
            if active != nil { cancel() }
            activate(grant)
        }
    }

    private func activate(_ grant: AgentGrant) {
        active = grant
        expiry?.cancel()
        guard let end = grant.expiresAt else { return }
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
            if !Task.isCancelled { self?.disable() }
        }
    }

    private func cancel() {
        revision = UUID()
        task?.cancel()
        pending.removeAll()
        running = false
        result = nil
    }

    private func disable() {
        cancel()
        expiry?.cancel()
        active = nil
        selection = nil
        defaults.removeObject(forKey: Self.key)
    }

    private func save(_ choice: Selection) {
        guard let data = try? JSONEncoder().encode(choice) else { disable(); return }
        defaults.set(data, forKey: Self.key)
        selection = choice
    }

    func receive(_ runs: [WorkoutFinish], now: Date = .now) {
        guard !stopped, var choice = selection, !choice.paused, let grant = active else { return }
        guard Self.eligible(grant, now: now) else { disable(); return }
        let cutoff = max(choice.after, now.addingTimeInterval(-86_400))
        let fresh = runs.filter { $0.sport == .run && $0.finishedAt > cutoff && $0.finishedAt <= now }
            .sorted { $0.finishedAt > $1.finishedAt }
        var added = false
        for run in fresh {
            let digest = SHA256.hash(data: Data((choice.pairing.uuidString + run.id.uuidString).utf8))
            guard choice.seen.insert(Data(digest)).inserted else { continue }
            // Bound both agent work and retained metadata even after a burst of duplicate imports.
            if pending.count < 16 { pending.append(run.id) }
            added = true
        }
        guard added else { return }
        if choice.seen.count >= 256 {
            choice.after = now
            choice.seen.removeAll()
        }
        save(choice)
        start()
    }

    private func start() {
        guard !stopped, let pairing = selection?.pairing, let client, let active,
              !running, !pending.isEmpty else { return }
        let ids = pending, revision = revision, lookup = lookup, debrief = debrief, previous = task
        pending.removeAll()
        running = true
        result = nil
        task = Task { [weak self] in
            // A paused or replaced job may still be terminating its child process.
            await previous?.value
            guard !Task.isCancelled else { return }
            let state = await lookup(client)
            guard !Task.isCancelled, self?.revision == revision else { return }
            guard state == .installed(active.agentID), Self.eligible(active) else {
                self?.disable()
                self?.result = "Check agent access and reconnect to enable run summaries."
                return
            }
            let text: String
            do {
                guard let payload = self?.payload else { throw RunDebrief.Failure.unavailable }
                let summary = try await payload(pairing, active, ids)
                guard !Task.isCancelled, self?.revision == revision else { return }
                guard Self.eligible(active), !summary.isEmpty else { throw RunDebrief.Failure.unavailable }
                text = try await debrief(client, summary)
            } catch { text = "Couldn’t summarize the run. Check your agent’s connection." }
            guard !Task.isCancelled, let self, self.revision == revision else { return }
            guard Self.eligible(active) else { disable(); return }
            result = String(text.prefix(500))
            running = false
            task = nil
            start()
        }
    }
}

enum RunDebrief {
    enum Failure: Error { case unavailable, timeout, output }
    private enum Signal: Sendable { case exit(Int32), end, tooLarge, timeout }

    static func arguments(_ client: ClientSetup.Client) -> [String] {
        switch client {
        case .codex:
            ["exec", "--ignore-user-config", "--disable", "apps", "--disable", "shell_tool",
             "-c", #"web_search="disabled""#, "--sandbox", "read-only", "--ephemeral",
             "--skip-git-repo-check", "--color", "never", "-"]
        case .agy:
            ["--mode", "plan", "--settings", #"{"toolPermission":"strict"}"#, "--sandbox",
             "--disable-slash-commands", "--print-timeout", "90s",
             "--log-file", "/dev/null", "--input-format", "stream-json", "--output-format", "stream-json"]
        }
    }

    static func prompt(_ summary: String) -> String {
        """
        Write a factual run recap in plain text under 400 characters using only the numbers below.
        Each row is one run. Include distance, time and pace when available.
        Use no tools, files, commands, web or messages. Make no changes.
        No personal details, diagnoses, advice or identifiers.
        \(summary)
        """
    }

    static func call(_ client: ClientSetup.Client, summary: String) async throws -> String {
        guard let url = client.executable else { throw Failure.unavailable }
        let text = prompt(summary)
        if client == .codex { return try await execute(url, arguments: arguments(client), input: text) }
        // AGY accepts one user event on stdin. Only the final response belongs in the popover.
        let event = try JSONSerialization.data(withJSONObject: ["event": "user", "message": ["content": text]])
        let stream = try await execute(url, arguments: arguments(client), input: String(decoding: event, as: UTF8.self),
                                       outputLimit: 1_048_576)
        return try antigravityResponse(stream)
    }

    static func antigravityResponse(_ stream: String) throws -> String {
        guard let last = stream.split(separator: "\n").last,
              let event = try JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: Any],
              event["event"] as? String == "result", let result = event["result"] as? [String: Any],
              result["status"] as? String == "SUCCESS",
              let text = (result["response"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { throw Failure.output }
        return text
    }

    static func execute(_ url: URL, arguments: [String], input: String,
                        outputLimit: Int = 16_384, timeout: Duration = .seconds(100)) async throws -> String {
        try Task.checkCancellation()
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: work) }
        let process = Process(), source = Pipe(), sink = Pipe()
        let home = files.homeDirectoryForCurrentUser
        process.currentDirectoryURL = work
        process.executableURL = url
        process.arguments = arguments
        process.environment = ["HOME": home.path, "CODEX_HOME": home.appendingPathComponent(".codex").path,
                               "PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin", "LANG": "en_US.UTF-8"]
        process.standardError = FileHandle.nullDevice
        process.standardInput = source
        process.standardOutput = sink
        // The complete bounded prompt fits the pipe before spawn. No private data in argv or temporary files.
        guard input.utf8.count < 4096 else { throw Failure.output }
        try source.fileHandleForWriting.write(contentsOf: Data((input + "\n").utf8))
        try source.fileHandleForWriting.close()

        let (events, signals) = AsyncStream.makeStream(of: Signal.self)
        let output = Mutex(Data())
        sink.fileHandleForReading.readabilityHandler = { handle in
            let bytes = handle.availableData
            if bytes.isEmpty {
                handle.readabilityHandler = nil
                signals.yield(.end)
                return
            }
            let fits = output.withLock { buffer in
                guard buffer.count + bytes.count <= outputLimit else { return false }
                buffer.append(bytes)
                return true
            }
            if !fits {
                handle.readabilityHandler = nil
                signals.yield(.tooLarge)
            }
        }
        process.terminationHandler = { signals.yield(.exit($0.terminationStatus)) }
        let limit = Task {
            try await Task.sleep(for: timeout)
            signals.yield(.timeout)
        }
        defer {
            limit.cancel()
            signals.finish()
            sink.fileHandleForReading.readabilityHandler = nil
        }
        try Task.checkCancellation()
        try process.run()
        do {
            var ended = false, succeeded = false
            for await signal in events {
                try Task.checkCancellation()
                switch signal {
                case .exit(let code):
                    guard code == 0 else { throw Failure.unavailable }
                    succeeded = true
                case .end: ended = true
                case .timeout: throw Failure.timeout
                case .tooLarge: throw Failure.output
                }
                if ended && succeeded { break }
            }
            try Task.checkCancellation()
        } catch {
            if process.isRunning {
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
                // Cancelled async sequences stop delivering events, including the final exit.
                await withCheckedContinuation { done in
                    DispatchQueue.global().async {
                        process.waitUntilExit()
                        done.resume()
                    }
                }
            }
            throw error
        }
        let message = output.withLock { String(data: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let message, !message.isEmpty else { throw Failure.output }
        return message
    }
}
