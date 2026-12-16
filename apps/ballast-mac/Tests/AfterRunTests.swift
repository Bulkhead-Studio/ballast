// AfterRunTests — Exercise automatic debriefs with synthetic completions only.
// INVARIANT: Tests neither call installed agents nor change shared defaults.
// WHY: A repeated snapshot, paused session or stale grant must not send a second debrief.

import BulkheadHealth
import Foundation
import Observation
import Synchronization
import Testing
@testable import BallastMac

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AfterRunTests {
    private let pair = UUID()
    private let grant = AgentGrant(agentID: "runner", capabilities: [.workoutsRead])
    private let now = Date()
    private let suite = "ballast.tests.\(UUID().uuidString)"
    private static let summary = "elapsed seconds 1500.0, meters 5000.0, seconds per km 300.0"

    private func finish(_ offset: TimeInterval, sport: WorkoutFinish.Sport = .run) -> WorkoutFinish {
        WorkoutFinish(id: UUID(), finishedAt: now.addingTimeInterval(offset), sport: sport, title: "Private text")
    }

    private func end(_ job: AfterRun) async {
        if job.running {
            await withCheckedContinuation { done in
                _ = withObservationTracking { job.running } onChange: { done.resume() }
            }
        }
    }

    @Test func missingConfigurationSuspendsUntilConfirmedRevocation() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let job = AfterRun(defaults: defaults)
        job.select(grant, client: .codex, pairing: pair, now: now.addingTimeInterval(-120))
        job.suspend()
        job.receive([finish(-30)], now: now)
        #expect(!job.running)
        let relaunched = AfterRun(defaults: defaults)
        relaunched.suspend()
        #expect(relaunched.agentID == grant.agentID)
        relaunched.update(grants: [grant], pairing: pair, paused: false)
        #expect(relaunched.agentID == grant.agentID)
        relaunched.update(grants: [], pairing: pair, paused: false)
        #expect(AfterRun(defaults: defaults).agentID == nil)
    }

    @Test func onlyDedicatedRunReadersCanOptIn() {
        #expect(AfterRun.eligible(grant))
        #expect(AfterRun.eligible(.init(agentID: "r", capabilities: [.workoutsRead, .settingsRead])))
        for cap in [AgentCapability.trainingWrite, .nutritionRead, .medicationsRead, .sync, .settingsWrite] {
            #expect(!AfterRun.eligible(.init(agentID: "r", capabilities: [.workoutsRead, cap])))
        }
        #expect(!AfterRun.eligible(.init(agentID: "r", capabilities: [.workoutsRead], expiresAt: now)))
        #expect(!AfterRun.eligible(.init(agentID: "r", capabilities: [.settingsRead])))
    }

    @Test func overlappingSyncAndRelaunchSendEachFreshRunOnlyOnce() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let calls = Mutex([[UUID]]())
        let pair = pair, grant = grant, summary = Self.summary
        func make() -> AfterRun {
            let job = AfterRun(defaults: defaults, lookup: { _ in .installed("runner") }, debrief: { client, text in
                #expect(client == .agy && text == summary)
                return "Private debrief"
            })
            job.payload = { pairing, selected, ids in
                #expect(pairing == pair && selected == grant)
                calls.withLock { $0.append(ids) }
                return summary
            }
            return job
        }
        let job = make()
        let first = finish(-700), second = finish(-1200), latest = finish(-30)
        let history = [first, first, second, finish(100), finish(-90_000), finish(-4, sport: .strength)]
        job.receive(history)
        #expect(job.agentID == nil && !job.running)
        job.select(grant, client: .agy, pairing: pair, now: now.addingTimeInterval(-180_000))
        job.receive(history)
        job.receive(history)
        #expect(job.running)
        await end(job)
        #expect(job.result == "Private debrief")
        #expect(calls.withLock { $0 } == [[first.id, second.id]])
        let next = make()
        #expect(next.agentID == "runner" && next.client == .agy)
        next.receive([latest])
        #expect(!next.running)
        next.update(grants: [grant], pairing: pair, paused: false)
        next.receive(history + [latest])
        await end(next)
        #expect(calls.withLock { $0 } == [[first.id, second.id], [latest.id]])
        let saved = try #require(defaults.persistentDomain(forName: suite))
        for case let data as Data in saved.values {
            let text = String(decoding: data, as: UTF8.self)
            #expect(!text.contains(first.id.uuidString) && !text.contains(latest.id.uuidString))
            #expect(!text.contains("Private") && !text.contains(summary))
        }
    }

    @Test func pauseCancelsAndResumingNeverSchedulesEarlierRuns() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (events, control) = AsyncStream.makeStream(of: String.self)
        var signal = events.makeAsyncIterator()
        let job = AfterRun(defaults: defaults, lookup: { _ in .installed("runner") }, debrief: { _, _ in
            control.yield("started")
            try? await Task.sleep(for: .seconds(30))
            if Task.isCancelled { control.yield("cancelled") }
            return "stale"
        })
        job.payload = { _, _, _ in "elapsed seconds 1200.0" }
        job.select(grant, client: .codex, pairing: pair, now: now.addingTimeInterval(-100))
        job.receive([finish(-110), finish(-100)])
        #expect(!job.running)
        job.receive([finish(-50)])
        #expect(await signal.next() == "started")
        job.receive([finish(-20)])
        job.update(grants: [grant], pairing: pair, paused: true)
        #expect(await signal.next() == "cancelled")
        job.update(grants: [grant], pairing: pair, paused: false)
        job.receive([finish(-1)])
        #expect(!job.running && job.result == nil)
        let changed = AgentGrant(agentID: grant.agentID, capabilities: grant.capabilities)
        job.update(grants: [changed], pairing: pair, paused: false)
        #expect(job.agentID == nil)
        job.select(grant, client: .codex, pairing: pair)
        job.update(grants: [grant], pairing: UUID(), paused: false)
        #expect(job.agentID == nil)
    }

    @Test func mismatchedClientsCannotRequestRunData() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let job = AfterRun(defaults: defaults, lookup: { _ in .installed("other") }, debrief: { _, _ in
            Issue.record("Dispatched with the wrong client")
            return "unexpected"
        })
        job.payload = { _, _, _ in
            Issue.record("Fetched data for a different client")
            return "unexpected"
        }
        job.select(grant, client: .codex, pairing: pair, now: now.addingTimeInterval(-60))
        job.receive([finish(-4)])
        await end(job)
        #expect(job.agentID == nil && job.result != nil)
    }

    @Test func failuresStayPrivateAndAreNeverReplayed() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let count = Mutex(0)
        let job = AfterRun(defaults: defaults, lookup: { _ in .installed("runner") }, debrief: { _, _ in
            count.withLock { $0 += 1 }
            throw RunDebrief.Failure.timeout
        })
        job.payload = { _, _, _ in "elapsed seconds 1200.0" }
        job.select(grant, client: .codex, pairing: pair, now: now.addingTimeInterval(-60))
        let event = finish(-1)
        job.receive([event])
        await end(job)
        job.receive([event])
        #expect(!job.running && job.result != nil)
        #expect(count.withLock { $0 } == 1)
    }

    @Test func missingOrRejectedPayloadNeverLaunchesClient() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let job = AfterRun(defaults: defaults, lookup: { _ in .installed("runner") }, debrief: { _, _ in
            Issue.record("Launched without a fresh authorized summary")
            return "unexpected"
        })
        job.select(grant, client: .codex, pairing: pair, now: now.addingTimeInterval(-60))
        job.receive([finish(-4)])
        await end(job)
        job.payload = { _, _, _ in throw RunDebrief.Failure.unavailable }
        job.receive([finish(-3)])
        await end(job)
        job.payload = { _, _, _ in "" }
        job.receive([finish(-2)])
        await end(job)
        #expect(!job.running && job.result != nil)
    }

    @Test func revocationDuringPayloadLookupPreventsDispatch() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (events, control) = AsyncStream.makeStream(of: Bool.self)
        var signal = events.makeAsyncIterator()
        let job = AfterRun(defaults: defaults, lookup: { _ in .installed("runner") }, debrief: { _, _ in
            Issue.record("Dispatched a stale payload")
            return "unexpected"
        })
        job.payload = { _, _, _ in
            control.yield(true)
            try? await Task.sleep(for: .seconds(30))
            return "elapsed seconds 1200.0"
        }
        job.select(grant, client: .codex, pairing: pair, now: now.addingTimeInterval(-60))
        job.receive([finish(-1)])
        #expect(await signal.next() == true)
        let replacement = AgentGrant(agentID: grant.agentID, capabilities: grant.capabilities)
        job.update(grants: [replacement], pairing: pair, paused: false)
        await job.shutdown()
        #expect(job.agentID == nil && !job.running && job.result == nil)
    }

    @Test func shutdownDrainsCancelledWorkAndDiscardsPendingRuns() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (events, control) = AsyncStream.makeStream(of: Bool.self)
        var signal = events.makeAsyncIterator()
        let exited = Mutex(false)
        let job = AfterRun(defaults: defaults, lookup: { _ in .installed("runner") }, debrief: { _, _ in
            control.yield(true)
            try? await Task.sleep(for: .seconds(30))
            #expect(Task.isCancelled)
            await Task.detached { try? await Task.sleep(for: .milliseconds(50)) }.value
            exited.withLock { $0 = true }
            return "stale"
        })
        job.payload = { _, _, _ in "elapsed seconds 1200.0" }
        job.select(grant, client: .codex, pairing: pair, now: now.addingTimeInterval(-60))
        job.receive([finish(-4)])
        #expect(await signal.next() == true)
        job.receive([finish(-3)])
        await job.shutdown()
        #expect(exited.withLock { $0 })
        job.receive([finish(-1)])
        #expect(!job.running && job.result == nil && job.agentID == grant.agentID)
    }

    @Test func onlyFinalSuccessfulAntigravityResponseReachesTheMenu() throws {
        let steps = #"{"event":"step_update","step_update":{"tool_info":{"output":"private"}}}"#
        let result = #"{"event":"result","result":{"status":"SUCCESS","response":"Steady finish."}}"#
        #expect(try RunDebrief.antigravityResponse(steps + "\n" + result + "\n") == "Steady finish.")
        #expect(throws: RunDebrief.Failure.output) { try RunDebrief.antigravityResponse(steps) }
        #expect(throws: RunDebrief.Failure.output) {
            try RunDebrief.antigravityResponse(result.replacingOccurrences(of: "SUCCESS", with: "ERROR"))
        }
    }

    @Test func processUsesStdinAndBoundsOutputAndDuration() async throws {
        let run = finish(-2)
        let prompt = RunDebrief.prompt(Self.summary)
        #expect(prompt.contains(Self.summary))
        #expect(!prompt.contains(run.id.uuidString) && !prompt.contains("get_workouts"))
        #expect(!prompt.contains("Private text") && !prompt.contains("MCP"))
        #expect(RunDebrief.arguments(.codex).contains("--ignore-user-config"))
        #expect(RunDebrief.arguments(.agy).contains(#"{"toolPermission":"strict"}"#))
        for client in ClientSetup.Client.allCases {
            #expect(!RunDebrief.arguments(client).joined().contains(Self.summary))
        }
        let echo = try await RunDebrief.execute(URL(fileURLWithPath: "/bin/cat"), arguments: [], input: prompt,
                                                timeout: .seconds(3))
        #expect(echo == prompt)
        await #expect(throws: RunDebrief.Failure.timeout) {
            try await RunDebrief.execute(URL(fileURLWithPath: "/bin/sleep"), arguments: ["5"],
                                         input: "", timeout: .milliseconds(150))
        }
        await #expect(throws: RunDebrief.Failure.output) {
            try await RunDebrief.execute(URL(fileURLWithPath: "/usr/bin/yes"), arguments: [],
                                         input: "", timeout: .seconds(3))
        }
    }

    @Test func failureWaitsForUncooperativeChildToExit() async throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        // Emit over-limit output only after ignoring SIGTERM. This forces the kill deadline.
        let fixture = #"""
        $SIG{TERM} = "IGNORE";
        open(my $file, ">", $ARGV[0]) or die;
        print $file $$;
        close($file);
        syswrite STDOUT, "overflow";
        sleep 10;
        """#
        await #expect(throws: RunDebrief.Failure.output) {
            try await RunDebrief.execute(URL(fileURLWithPath: "/usr/bin/perl"),
                                         arguments: ["-e", fixture, file.path], input: "",
                                         outputLimit: 1, timeout: .seconds(3))
        }
        let child = try #require(pid_t(String(contentsOf: file, encoding: .utf8)))
        let gone = kill(child, 0) == -1 && errno == ESRCH
        #expect(gone)
    }
}
