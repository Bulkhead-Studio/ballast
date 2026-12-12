// Simulate a Mac and Gram opening the same coordinated container.
// INVARIANT: A retried revision, stale edit or revoked grant must never replace local targets.
// WHY: The iPhone can be offline when a tool is called or interrupted before it writes a receipt.

import Foundation
import Testing
@testable import BulkheadHealth

private struct TargetFixture {
    let store = CoordinatedContainerFileStore(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    let writer = AgentGrant(agentID: "writer", capabilities: [.nutritionRead, .nutritionWrite])
    let reader = AgentGrant(agentID: "reader", capabilities: [.nutritionRead])
    let initial = GramTargets(revision: UUID(), base: .init(protein: 6, carb: 4, fat: 3), weekly: true,
                              assignments: [1: .training, 2: .rest], profiles: [.rest: .init(protein: 5, carb: 2, fat: 2)])
    var inbox: GramTargetsInbox { GramTargetsInbox(store: store) }
    var caller: AgentDelegation { AgentDelegation(writer) }

    func publish() throws {
        try store.saveConfig(.init(scopes: .init(ballastMCP: true)))
        var calendar = TrainingCalendar()
        calendar.ownerID = UUID()
        calendar.agentGrants = [writer.agentID: writer, reader.agentID: reader]
        try BallastCommandRouter(store: store).persist(calendar)
        try inbox.reconcile(initial) { _ in }
    }

    func patch(_ input: String) throws -> GramTargetPatch {
        try JSONDecoder().decode(GramTargetPatch.self, from: Data(input.utf8))
    }
}

@Test func targetsRespectPartialEditsReadbackAndRetries() throws {
    let f = TargetFixture()
    defer { try? FileManager.default.removeItem(at: f.store.rootURL) }
    try f.publish()
    let edit = try f.patch(#"{"base":{"carb":4.5},"assignments":{"3":"social"},"profiles":{"rest":{"fat":2.5}}}"#)
    let id = UUID()
    let reader = AgentDelegation(f.reader)
    #expect(throws: GramTargetError.disabled) {
        try f.inbox.submit(edit, id: id, baseRevision: f.initial.revision, caller: reader)
    }
    #expect(try f.inbox.submit(edit, id: id, baseRevision: f.initial.revision, caller: f.caller) == .queued)
    #expect(throws: GramTargetError.unknown) { try f.inbox.targets(for: reader, changeID: id) }
    #expect(try f.inbox.targets(for: f.caller, changeID: id).0 == f.initial)
    var committed: GramTargets?
    try f.inbox.reconcile(f.initial) { committed = $0 }
    let next = try #require(committed)
    #expect(next.base == .init(protein: 6, carb: 4.5, fat: 3))
    #expect(next.profiles["rest"] == .init(protein: 5, carb: 2, fat: 2.5))
    #expect(next.weekly && next.assignments == [1: .training, 2: .rest, 3: .social])
    #expect(next.revision != f.initial.revision)
    #expect(try f.inbox.targets(for: reader).0 == next)
    #expect(try f.inbox.targets(for: f.caller, changeID: id).1 == .applied)
    #expect(try f.inbox.submit(edit, id: id, baseRevision: f.initial.revision, caller: f.caller) == .applied)
    try f.inbox.reconcile(next) { _ in Issue.record("Retried edit wrote twice") }
    #expect(throws: GramTargetError.conflict) {
        try f.inbox.submit(f.patch(#"{"weekly":false}"#), id: id, baseRevision: f.initial.revision, caller: f.caller)
    }
    #expect(throws: GramTargetError.stale) {
        try f.inbox.submit(edit, id: UUID(), baseRevision: f.initial.revision, caller: f.caller)
    }
}

@Test func targetRequestsRejectStaleManualEditsInvalidValuesAndReplacedGrants() throws {
    let f = TargetFixture()
    defer { try? FileManager.default.removeItem(at: f.store.rootURL) }
    try f.publish()
    for raw in ["{}", #"{"base":{"protein":0}}"#, #"{"base":{"fat":2.25}}"#,
                #"{"assignments":{"8":"training"}}"#, #"{"profiles":{"other":{"carb":3}}}"#] {
        #expect(throws: GramTargetError.invalid) {
            try f.inbox.submit(f.patch(raw), id: UUID(), baseRevision: f.initial.revision, caller: f.caller)
        }
    }
    let edit = try f.patch(#"{"weekly":false}"#)
    let id = UUID()
    _ = try f.inbox.submit(edit, id: id, baseRevision: f.initial.revision, caller: f.caller)
    let manual = GramTargets(revision: f.initial.revision, base: .init(protein: 7, carb: 4, fat: 3),
                             weekly: true, assignments: [:], profiles: [:])
    var saved = manual
    try f.inbox.reconcile(manual) { saved = $0 }
    #expect(saved.weekly && saved.base == manual.base && saved.revision != f.initial.revision)
    #expect(try f.inbox.targets(for: f.caller, changeID: id).1 == .rejected)
    _ = try f.inbox.submit(edit, id: UUID(), baseRevision: saved.revision, caller: f.caller)
    let router = BallastCommandRouter(store: f.store)
    var calendar = try router.trainingCalendar()
    calendar.agentGrants?[f.writer.agentID] = AgentGrant(agentID: f.writer.agentID, capabilities: f.writer.capabilities)
    try router.persist(calendar)
    try f.inbox.reconcile(saved) { _ in Issue.record("Reissued grant revived a pending edit") }
    #expect(throws: GramTargetError.disabled) { try f.inbox.targets(for: f.caller) }
    #expect(try f.inbox.targets(for: AgentDelegation(f.reader)).0 == saved)
}
