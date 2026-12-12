// ContainerHistoryTests — Exercise real coordinated reads against an isolated file tree.
// INVARIANT: Malformed history rows can be skipped. A failed read must never return a partial set.
// WHY: Phone and Mac may edit or replace individual files between successive history loads.

import BulkheadCore
import Foundation
import Testing
@testable import BulkheadHealth

@Test func historyUsesRecordedDatesAndReadsFreshReplacements() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = CoordinatedContainerFileStore(rootURL: root)
    let directory = root.appendingPathComponent(BulkheadContainerLayout.journalDirectory)
    let date = Date(timeIntervalSince1970: 1_780_000_000)
    let latest = JournalEntry(day: "2026-06-09", tags: [], note: "First", updatedAt: date)
    try store.saveJournalEntry(JournalEntry(day: "2026-06-01", tags: []))
    try store.writeJSON(latest, to: directory.appendingPathComponent("0000-alternate.json"))
    try Data("{".utf8).write(to: directory.appendingPathComponent("2026-06-10.json"))
    #expect(try store.loadJournalEntries(days: 1) == [latest])
    #expect(throws: DecodingError.self) { try store.loadJournalEntries(exactDay: "2026-06-10") }

    let replacement = JournalEntry(day: latest.day, tags: [], note: "Updated", updatedAt: date)
    try CoordinatedContainerFileStore(rootURL: root).writeJSON(
        replacement, to: directory.appendingPathComponent("0000-alternate.json")
    )
    #expect(try store.loadJournalEntries(days: 1) == [replacement])
    #expect(try store.loadJournalEntries(days: 0).count == 2)
}

@Test func historyPropagatesReadFailureAndReleasesCoordination() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = CoordinatedContainerFileStore(rootURL: root)
    let directory = root.appendingPathComponent(BulkheadContainerLayout.dailyMetricsDirectory)
    let unreadable = directory.appendingPathComponent("2026-01-02.json", isDirectory: true)
    try store.saveDailySummary(.init(day: "2026-01-01"))
    // A directory is an unreadable data file even when the test process has elevated privileges.
    try FileManager.default.createDirectory(at: unreadable, withIntermediateDirectories: false)
    #expect(throws: (any Error).self) { try store.loadDailySummaries() }
    try FileManager.default.removeItem(at: unreadable)
    try store.saveDailySummary(.init(day: "2026-01-02"))
    #expect(try store.loadDailySummaries().map(\.day) == ["2026-01-02", "2026-01-01"])
}
