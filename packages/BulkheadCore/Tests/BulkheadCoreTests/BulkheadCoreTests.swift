import Foundation
import Testing
@testable import BulkheadCore

@Test func vesselDisplayNamesAndContainerLayoutAreCanonical() {
    #expect(BulkheadVessel.ballast.displayName == "Ballast")
    #expect(BulkheadVessel.messanen.displayName == "Messanen")
    #expect(BulkheadContainerLayout.schemaVersion == 1)
    #expect(BulkheadContainerLayout.ubiquityContainerIdentifier() == "iCloud.studio.bulkhead.dev.ballast")
    #expect(BulkheadContainerLayout.gramMealsInboxDirectory == "inbox/gram-meals")
    #expect(BulkheadContainerLayout.journalDirectory == "journal")
    #expect(BulkheadContainerLayout.configDirectory == "config")
}

@Test func inMemoryKeychainRoundTripAndDeletion() throws {
    let keychain = InMemoryKeychainStore()
    #expect(try keychain.string(forAccount: "hook") == nil)
    #expect(!keychain.hasValue(forAccount: "hook"))

    try keychain.setString("top-secret-token", forAccount: "hook")
    #expect(keychain.hasValue(forAccount: "hook"))
    #expect(try keychain.string(forAccount: "hook") == "top-secret-token")

    try keychain.delete(account: "hook")
    #expect(!keychain.hasValue(forAccount: "hook"))
    #expect(try keychain.string(forAccount: "hook") == nil)
}
