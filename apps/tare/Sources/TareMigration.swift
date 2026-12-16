// TareMigration — Import device-local scale preferences before constructing the Bluetooth engine.
// INVARIANT: Existing Tare settings win. Held readings retain their IDs and require explicit approval.
// WHY: The apps may launch in either order. A delayed acknowledgement must never replay discarded holds.

import BulkheadCore
import Foundation

enum TareMigration {
    private static let state = "tare.handoff.v1"
    private static let held = "tare.heldWeighIns.v1"
    private static let pairing = ["tare.scaleUUID.v1", "tare.scaleMAC.v1", "tare.driverID.v2"]
    static let reviewPairing = "tare.handoff.reviewPairing"

    enum Issue: Error { case fullQueue }

    /// A missing payload is normal for a new install. Retry on the next foreground transition.
    static func consume(
        defaults: UserDefaults = .standard,
        read: () throws -> [String: Any]? = TareHandoff.read,
        acknowledge: () throws -> Void = TareHandoff.acknowledge
    ) throws -> Bool {
        switch defaults.string(forKey: state) {
        case "complete": return false
        case "imported":
            try acknowledge()
            defaults.set("complete", forKey: state)
            return false
        default: break
        }
        guard var values = try read() else { return false }
        if let data = values.removeValue(forKey: held) {
            let current = try decodeHeld(defaults.object(forKey: held))
            var ids = Set(current.map(\.id))
            let added = try decodeHeld(data).filter { ids.insert($0.id).inserted }
            let guardKey = "tare.guardSettings.v1"
            let data = defaults.data(forKey: guardKey) ?? values[guardKey] as? Data
            let settings = data.flatMap { try? JSONDecoder().decode(WeighInGuardSettings.self, from: $0) } ?? .default
            let merged = WeighInGuard.pruningExpired(current + added, expiryHours: settings.holdExpiryHours)
                .active.sorted { $0.date > $1.date }
            // Never acknowledge a truncated queue. Existing holds can be reviewed before the next retry.
            guard merged.count <= WeighInGuard.maxHeldWeighInsCount else { throw Issue.fullQueue }
            defaults.set(try JSONEncoder().encode(merged), forKey: held)
        }
        // Treat the UUID, MAC and driver as one identity, even for partially populated older installs.
        if let uuid = values[pairing[0]] as? String, UUID(uuidString: uuid) != nil,
           !pairing.contains(where: { defaults.object(forKey: $0) != nil }) {
            defaults.set(true, forKey: reviewPairing)
        } else {
            for key in pairing { values.removeValue(forKey: key) }
        }
        // A stale Tare timestamp must not mask a newer Ballast reading or inherit an older impedance.
        let epochKey = "tare.lastSaveEpoch.v1", weightKey = "tare.lastSaveWeightKg.v1"
        let impedanceKey = "tare.lastSaveImpedanceOhm.v1"
        let epoch = values.removeValue(forKey: epochKey) as? Double
        let weight = values.removeValue(forKey: weightKey) as? Double
        let impedance = values.removeValue(forKey: impedanceKey) as? Int
        if let epoch, let weight, epoch > defaults.double(forKey: epochKey), weight > 0 {
            defaults.set(impedance, forKey: impedanceKey)
            defaults.set(weight, forKey: weightKey)
            defaults.set(epoch, forKey: epochKey)
        }
        for (key, value) in values where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
        defaults.set("imported", forKey: state)
        // A keychain lock after the merge only delays cleanup, never the new engine.
        if (try? acknowledge()) != nil { defaults.set("complete", forKey: state) }
        return true
    }

    private static func decodeHeld(_ value: Any?) throws -> [HeldWeighIn] {
        guard let value else { return [] }
        guard let data = value as? Data else { throw CocoaError(.fileReadCorruptFile) }
        return try JSONDecoder().decode([HeldWeighIn].self, from: data)
    }
}
