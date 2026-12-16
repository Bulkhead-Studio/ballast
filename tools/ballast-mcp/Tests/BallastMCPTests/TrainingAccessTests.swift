// TrainingAccessTests — Exercise sport switches against the real MCP and phone mailbox.
// INVARIANT: Neither the prior grant nor an earlier preview survives disabling its sport.
// WHY: A mixed calendar must still support independent training in the remaining sport.

import BulkheadHealth
import Foundation
import Testing
@testable import BallastMCPCore

struct TrainingAccessTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var store: CoordinatedContainerFileStore { .init(rootURL: directory) }
    private var router: BallastCommandRouter { .init(store: store) }
    private let lift = TrainingSlot(day: "2028-01-15", title: "Upper", activity: "strength_training",
                                    exercises: [.init(name: "Row")])
    private let run = TrainingSlot(day: "2028-01-15", time: "08:00", title: "Tempo")

    private func read(_ name: String, _ fields: ToolFields = [:]) async throws -> ToolFields {
        let request = MCPRequest(jsonrpc: "2.0", id: .int(1), method: "tools/call",
                                 params: .object(["name": .string(name), "arguments": .object(fields)]))
        let response = try #require(await BallastMCPServer(store: store).handle(request))
        let result = try #require(response.result?.objectValue)
        #expect(result["isError"] == .bool(false))
        return try #require(result["structuredContent"]?.objectValue)
    }

    @Test func filterBeforePagingAndRejectBothSidesOfReplacements() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let phone = try await grantAccess(store)
        let enabled = run
        var hidden = lift
        let program = TrainingProgram(name: "Hidden", startDay: hidden.day, weeks: 1)
        hidden.programID = program.id
        try await phone.save([.program(program), .put(hidden), .put(enabled)], baseRevision: 0)
        let features = BallastFeatures.bridge
        _ = try router.updateConfig(.init(strengthScope: true, features: features))
        let grant = try #require(router.agentGrant(agentID: "local"))
        // A delayed workout identifying an earlier version of this slot must not cross sports.
        let start = Date.now.addingTimeInterval(-600)
        for id in [hidden.id, enabled.id] {
            try store.saveWorkout(.init(externalUUID: UUID(), activityType: hidden.activity, start: start,
                                        end: Date(), durationSeconds: 600, trainingPlanID: id))
        }
        _ = try await phone.processInbox()
        #expect(try router.trainingCalendar().revision == 1)
        let context = try await read("read_training")
        let outcomes = (context["recent"]?.arrayValue ?? []) + (context["upcoming"]?.arrayValue ?? [])
        #expect(outcomes.compactMap { $0.objectValue?["id"] } == [.string(enabled.id.uuidString)])
        #expect(context["programs"] == .array([]))
        #expect(context["activities"]?.arrayValue?.contains(.string(enabled.activity)) == true)
        #expect(context["activities"]?.arrayValue?.contains(.string(hidden.activity)) == false)
        let page = try await read("read_training", ["view": .string("program"), "detail": .bool(true), "limit": .int(1)])
        #expect(page["total"] == .int(1))
        #expect(page["next_offset"] == nil)
        #expect(page["programs"] == .array([]))
        #expect(page["sessions"]?.arrayValue?.first?.objectValue?["slot"]?.objectValue?["title"] == .string(enabled.title))
        let lookup = try await read("read_training", ["view": .string("program"), "session_id": .string(hidden.id.uuidString)])
        #expect(lookup["sessions"] == .array([]))
        var replaceHidden = enabled, replaceEnabled = hidden
        replaceHidden.id = hidden.id
        replaceEnabled.id = enabled.id
        replaceEnabled.programID = nil
        let attempts: [TrainingAction] = [.put(replaceHidden), .put(replaceEnabled), .cancel(hidden.id),
                                         .move(hidden.id, day: "2028-01-16", time: nil), .program(program)]
        for action in attempts {
            let batch = TrainingBatch(id: UUID(), baseRevision: 1, actions: [action])
            #expect(throws: TrainingError.self) {
                try router.trainingPreview(batch, agentID: "local", grantID: grant.id)
            }
        }
        await #expect(throws: TrainingError.self) { try await phone.revert(baseRevision: 1) }
        try await phone.save([.skip(enabled.id)], baseRevision: 1)
        let calendar = try router.trainingCalendar()
        #expect(calendar.entries.first { $0.id == hidden.id }?.status == .planned)
        #expect(calendar.entries.first { $0.id == enabled.id }?.status == .skipped)
    }

    @Test func toggleBetweenPreviewSubmitAndPhoneCommitBlocksTheEntireBatch() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let phone = try await grantAccess(store)
        let grant = try #require(router.agentGrant(agentID: "local"))
        let batch = TrainingBatch(id: UUID(), baseRevision: 0, actions: [.put(run)])
        let preview = try router.trainingPreview(batch, agentID: "local", grantID: grant.id)
        func submit() async throws {
            _ = try await router.submitTraining(batch, digest: preview.digest, agentID: "local", grantID: grant.id)
        }
        _ = try router.updateConfig(.init(features: .init(running: false)))
        await #expect(throws: TrainingError.self) { try await submit() }
        _ = try router.updateConfig(.init(features: .init()))
        #expect(try router.trainingRequests().isEmpty)
        try await submit()
        _ = try router.updateConfig(.init(features: .init(strength: false, running: false)))
        #expect(try router.pendingTraining(agentID: "local").isEmpty)
        _ = try await phone.processInbox()
        _ = try router.updateConfig(.init(features: .bridge))
        #expect(try router.trainingReceipt(id: batch.id, agentID: "local")?.status == "rejected")
        #expect(try router.trainingCalendar().entries.isEmpty)
        await #expect(throws: TrainingError.self) {
            try await phone.performLift(.init(sessionID: UUID(), revision: 0, action: .startEmpty(timeZone: "UTC", health: false)))
        }
        await #expect(throws: TrainingError.self) {
            try await phone.save([.put(run)], baseRevision: 0, library: StrengthLibrary())
        }
        try await phone.save([.put(run)], baseRevision: 0)
    }

    @Test func mixedProgramKeepsVisibleSessionsAndProtectsEveryRepeat() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let phone = try await grantAccess(store)
        let program = TrainingProgram(name: "Mixed", startDay: run.day, weeks: 3)
        var original = run
        original.programID = program.id
        let repeated = TrainingAction.put(original, repeatWeeks: 2)
        let create = TrainingBatch(id: UUID(), baseRevision: 0, actions: [.program(program), repeated])
        let grant = try #require(router.agentGrant(agentID: "local"))
        let ids = try router.trainingPreview(create, agentID: "local", grantID: grant.id).affectedIDs
        var second = lift
        second.id = try #require(ids.last)
        second.programID = program.id
        try await phone.save([.program(program), .put(original), .put(second)], baseRevision: 0)
        _ = try router.updateConfig(.init(features: .init(strength: false)))
        let context = try router.trainingContext(agentID: "local")
        #expect(context.programs == [program])
        let series = TrainingBatch(id: UUID(), baseRevision: 1, actions: [repeated])
        #expect(throws: TrainingError.self) { try router.trainingPreview(series, agentID: "local", grantID: grant.id) }
        await #expect(throws: TrainingError.self) { try await phone.save([.program(program)], baseRevision: 1) }
        try await phone.save([.skip(original.id)], baseRevision: 1)
        try await phone.revert(baseRevision: 2)
        #expect(try router.trainingCalendar().entries.map(\.slot) == [original, second])
    }

    @Test func legacyStrengthSettingCannotEnableLiftingOrReplacePinnedLifts() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let phone = try await grantAccess(store)
        _ = try router.updateConfig(.init(strengthScope: true, features: .init(strength: true)))
        try await phone.save([.put(lift)], baseRevision: 0, pinNew: true)
        var replacement = run
        replacement.id = lift.id
        let grant = try #require(router.agentGrant(agentID: "local"))
        for actions in [[TrainingAction.put(replacement)], [.skip(lift.id)], [.put(run), .put(lift)]] {
            let batch = TrainingBatch(id: UUID(), baseRevision: 1, actions: actions)
            #expect(throws: TrainingError.self) { try router.trainingPreview(batch, agentID: "local", grantID: grant.id) }
        }
        #expect(try router.trainingReviewMailbox().requests.isEmpty)
        #expect(try router.trainingCalendar().entries.first?.slot == lift)
    }
}
