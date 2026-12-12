// ScaleIntegrationTests — Settings opt-in, notification identity and HealthKit source ownership.
// INVARIANT: Disabling Smart scale ends hardware ownership without deleting paired settings.
// WHY: The app may continue to run other features and receive unrelated notifications.

import UserNotifications
import BulkheadSignals
import Foundation
import Testing
@testable import Ballast

struct ScaleIntegrationTests {
    @Test @MainActor func optInSurvivesRelaunchAndDisablingInvalidatesOldCallbacks() throws {
        let name = "ScaleTests." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let runtime = ScaleRuntime(defaults: preferences)
        runtime.restoreSelection()
        #expect(runtime.engine == nil)
        runtime.enable(true)
        let first = try #require(runtime.engine)
        runtime.enable(true)
        #expect(runtime.engine === first)
        let next = ScaleRuntime(defaults: preferences)
        next.restoreSelection()
        #expect(next.engine != nil)
        next.enable(false)
        runtime.enable(false)
        #expect(runtime.engine == nil)
        #expect(!first.isActive)
        first.startPairing()
        #expect(first.phase != .pairing)
        runtime.restoreSelection()
        #expect(runtime.engine == nil)
        runtime.enable(true)
        #expect(runtime.engine !== first)
        #expect(!first.isActive)
        runtime.enable(false)
    }

    @Test func scaleNotificationCategoriesAreDisjoint() {
        let categories = ScaleNotifications.categories
        #expect(categories.count == 2)
        #expect(categories.map(\.identifier).allSatisfy { $0.hasPrefix("ballast.scale.") })
        let ids = categories.flatMap(\.actions).map(\.identifier)
        #expect(Set(ids) == [ScaleNotifications.approveActionID, ScaleNotifications.dismissActionID,
                              ScaleNotifications.undoSyncActionID])
    }

    @Test func exactWaistKeepsDeletionIdentityAcrossTimestampTies() throws {
        func sample(_ suffix: Int, _ value: Double, source: String = "own") -> NormalizedBodySample {
            NormalizedBodySample(uuid: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(suffix)")!,
                                 startDate: Date(timeIntervalSince1970: 0), value: value,
                                 sourceName: source, sourceBundleID: source, externalUUID: source == "own" ? "link" : nil)
        }
        let weight = sample(1, 80), fat = sample(2, 20)
        let external = sample(3, 95, source: "external"), tape = sample(4, 83)
        for waists in [[external, tape], [tape, external]] {
            let joined = BodyArchiveJoin.join(weights: [weight], fats: [fat], waists: waists)
            let record = try #require(joined.records.first)
            let row = HealthWeighIn(record, ownBundleID: "own", backgroundIDs: [])
            #expect(row.waistCm == 83)
            #expect(row.ownedSampleUUIDs == [weight.uuid, fat.uuid, tape.uuid])
        }
    }

    @Test func joinDoesNotGrantOwnershipAcrossSources() throws {
        func sample(_ source: String, _ value: Double) -> NormalizedBodySample {
            NormalizedBodySample(uuid: UUID(), startDate: Date(timeIntervalSince1970: 0), value: value,
                                 sourceName: "same name", sourceBundleID: source, externalUUID: "link")
        }
        let fat = sample("external", 20), lean = sample("own", 64), tape = sample("own", 80)
        for source in ["own", "external"] {
            let weight = sample(source, 80)
            let joined = BodyArchiveJoin.join(weights: [weight], fats: [fat], leans: [lean], waists: [tape])
            let record = try #require(joined.records.first)
            let row = HealthWeighIn(record, ownBundleID: "own", backgroundIDs: ["link"])
            #expect(row.measurement == record.measurement)
            #expect(row.capturedInBackground)
            #expect(row.isOwnedByBallast == (source == "own"))
            #expect(row.ownedSampleUUIDs == (source == "own" ? [weight.uuid, lean.uuid, tape.uuid] : []))
        }
    }
}
