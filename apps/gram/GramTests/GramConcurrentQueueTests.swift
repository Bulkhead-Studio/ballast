// GramConcurrentQueueTests — Race independent app and widget defaults clients.
// INVARIANT: Acknowledgements remove only saved IDs. Broken queues stay byte-for-byte intact.
// WHY: Reconciliation can overlap a Shortcut, a reminder and widget taps.
import Foundation
import Testing
@testable import Gram

struct GramConcurrentQueueTests {
    @Test func concurrentAppendsAndAcknowledgements() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        GramConfig.setStoreReady(true, in: defaults)
        let today = Date().isoDateString
        let savedMeal = PendingExternalMeal(dateString: today, label: "Saved")
        _ = try #require(GramSharedStore.recordExternalMeal(savedMeal, defaults: defaults))
        _ = try #require(GramSharedStore.recordWidgetTap(categoryRaw: "protein", defaults: defaults))
        let savedTap = try #require(try GramSharedStore.loadPendingDeltas(from: defaults).first)
        DispatchQueue.concurrentPerform(iterations: 9) { index in
            let client = UserDefaults(suiteName: suite)!
            if index == 0 {
                #expect(throws: Never.self) {
                    try GramSharedStore.acknowledgeTaps([savedTap.id], in: client)
                    try GramSharedStore.acknowledgeMeals([savedMeal.id], in: client)
                }
                return
            }
            #expect(GramSharedStore.recordWidgetTap(categoryRaw: "protein", defaults: client) != nil)
            let meal = PendingExternalMeal(dateString: today, carbPoints: 1, label: String(index))
            #expect(GramSharedStore.recordExternalMeal(meal, defaults: client) != nil)
        }
        let taps = try GramSharedStore.loadPendingDeltas(from: defaults)
        let meals = try GramSharedStore.loadPendingExternalMeals(from: defaults)
        #expect(Set(taps.map(\.id)).count == 8)
        #expect(!taps.contains(savedTap))
        #expect(Set(meals.map(\.label)) == Set((1...8).map(String.init)))
        #expect(GramSharedStore.loadSnapshot(from: defaults).proteinCurrent == 9)
        #expect(GramSharedStore.loadSnapshot(from: defaults).carbCurrent == 8)
    }

    @Test func corruptQueuesPreventWritesAndSurviveAcknowledgement() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        GramConfig.setStoreReady(true, in: defaults)
        let bytes = Data([0x5a])
        let tapKey = "gram.widget.pendingDeltas.v1"
        let mealKey = "gram.widget.pendingMeals.v1"
        defaults.set(bytes, forKey: tapKey)
        defaults.set(bytes, forKey: mealKey)
        let previous = GramSharedStore.loadSnapshot(from: defaults)
        let meal = PendingExternalMeal(dateString: Date().isoDateString, carbPoints: 1, label: "New meal")
        #expect(GramSharedStore.recordWidgetTap(categoryRaw: "protein", defaults: defaults) == nil)
        #expect(GramSharedStore.recordExternalMeal(meal, defaults: defaults) == nil)
        #expect(throws: (any Error).self) { try GramSharedStore.acknowledgeTaps([UUID()], in: defaults) }
        #expect(throws: (any Error).self) { try GramSharedStore.acknowledgeMeals([UUID()], in: defaults) }
        #expect(defaults.data(forKey: tapKey) == bytes)
        #expect(defaults.data(forKey: mealKey) == bytes)
        #expect(GramSharedStore.loadSnapshot(from: defaults) == previous)
    }
}
