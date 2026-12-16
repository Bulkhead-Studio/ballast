// ScaleIntegrationTests — Standalone routes, notification identity and HealthKit ownership.
// INVARIANT: Only exact Trends routes may change navigation. Source identity controls deletion.
// WHY: App handoffs and external metadata never confer write authority.

import UserNotifications
import BulkheadSignals
import Foundation
import Testing
@testable import Tare

struct ScaleIntegrationTests {
    @Test func onlyExactRoutesChangeNavigation() throws {
        var navigation = TareNavigation()
        for (path, metric) in [("bodyfat", BodyMetric.bodyFat), ("leanmass", .leanMass), ("bmi", .bmi),
                               ("weight", .weight), ("waist", .waist)] {
            navigation.selectedTab = .history
            navigation.open(try #require(URL(string: "tare://trends/\(path)")))
            #expect(navigation.selectedTab == .trends && navigation.trendsMetric == metric)
        }
        navigation.selectedTab = .scale
        for address in ["tare://trends/weight?kg=80", "tare://trends#weight", "tare://trends/80", "tare://log",
                        "tare://trends/weight/80", "tare://user@trends", "tare://trends:42", "other://trends",
                        "tare://trends/%77eight", "tare://trends//weight"] {
            navigation.open(try #require(URL(string: address)))
            #expect(navigation.selectedTab == .scale && navigation.trendsMetric == .waist)
        }
        navigation.open(try #require(URL(string: "tare://trends")))
        #expect(navigation.selectedTab == .trends && navigation.trendsMetric == .weight)
    }

    @Test func scaleNotificationCategoriesAreDisjoint() {
        let categories = ScaleNotifications.categories
        #expect(categories.count == 2)
        #expect(categories.map(\.identifier).allSatisfy { $0.hasPrefix("tare.") })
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
            #expect(row.isOwnedByTare == (source == "own"))
            #expect(row.ownedSampleUUIDs == (source == "own" ? [weight.uuid, lean.uuid, tape.uuid] : []))
        }
    }
}
