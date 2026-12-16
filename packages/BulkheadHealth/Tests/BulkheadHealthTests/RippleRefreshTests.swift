// RippleRefreshTests — Exercise the paired Mac refresh ticket through coordinated files.
// INVARIANT: Retries coalesce and a delayed notification cannot cancel a different request.
// WHY: Both devices may be disconnected while a previous request is acknowledged.
import Foundation
import Testing
@testable import BulkheadHealth

@Test func refreshIsBoundedAndBoundToThePair() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let id = UUID(), other = UUID(), date = Date()
    let request = try RippleRefresh.request(root: root, pairing: id, now: date)
    #expect(try RippleRefresh.request(root: root, pairing: id, now: date) == request)
    #expect(try RippleRefresh.pending(root: root, pairing: other) == nil)
    #expect(try RippleRefresh.pending(root: root, pairing: id, now: date.addingTimeInterval(86401)) == nil)
    try RippleRefresh.complete(root: root, pairing: other, request: request)
    #expect(try RippleRefresh.pending(root: root, pairing: id) == request)
    let second = try RippleRefresh.request(root: root, pairing: other)
    try RippleRefresh.complete(root: root, pairing: id, request: request)
    #expect(try RippleRefresh.pending(root: root, pairing: other) == second)
    try RippleRefresh.complete(root: root, pairing: other, request: second)
    #expect(try RippleRefresh.pending(root: root, pairing: other) == nil)
    #expect(try RippleRefresh.request(root: root, pairing: other) != second)
}
