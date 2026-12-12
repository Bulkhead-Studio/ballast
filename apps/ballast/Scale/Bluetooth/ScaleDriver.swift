// ScaleDriver.swift — Modular BLE smart-scale protocol adapter interface.
// INVARIANT: ScaleEngine never embeds vendor opcodes; every brand/dialect plugs in via ScaleDriver.
// WHY: Isolates vendor quirks (Type-1 FFE0 vs Type-2 FFF0, Xiaomi broadcast, SIG 0x181D) from CoreBluetooth restoration.

import Foundation

struct ScaleWriteCommand: Sendable {
    let characteristicUUID: String
    let data: Data
    let preferResponse: Bool
}

struct ScaleSample: Sendable {
    let weightKg: Double
    let isStable: Bool
    let impedanceOhm: Int?
}

struct ScaleSessionOutput: Sendable {
    var writes: [ScaleWriteCommand] = []
    var sample: ScaleSample? = nil
    var macAddress: String? = nil
}

protocol ScaleSession: AnyObject {
    var driverID: String { get }
    var macAddress: String? { get }
    func onCharacteristicDiscovered(serviceUUID: String, characteristicUUID: String, supportsNotify: Bool, supportsIndicate: Bool) -> Bool
    func onNotification(characteristicUUID: String, data: Data) -> ScaleSessionOutput
}

protocol ScaleDriver: Sendable {
    var id: String { get }
    var displayName: String { get }
    var discoveryServiceUUIDs: [String] { get }
    var gattServiceUUIDs: [String] { get }
    /// True for connectable GATT scales (0%-idle CoreBluetooth pending connect()).
    /// False for passive broadcast-only scales (e.g., Xiaomi Mi Scale 2).
    var supportsPendingConnect: Bool { get }
    func matches(name: String?, advertisedServices: [String], manufacturerData: Data?) -> Bool
    func makeSession() -> any ScaleSession
}

enum ScaleDriverRegistry {
    static let all: [any ScaleDriver] = [
        QNScaleDriver()
    ]

    static var allDiscoveryServiceUUIDs: [String] {
        Array(Set(all.flatMap(\.discoveryServiceUUIDs))).sorted()
    }

    static var allGATTServiceUUIDs: [String] {
        Array(Set(all.flatMap(\.gattServiceUUIDs))).sorted()
    }

    static func match(name: String?, advertisedServices: [String], manufacturerData: Data?) -> (any ScaleDriver)? {
        all.first { $0.matches(name: name, advertisedServices: advertisedServices, manufacturerData: manufacturerData) }
    }

    static func driver(id: String?) -> any ScaleDriver {
        all.first { $0.id == id } ?? QNScaleDriver()
    }
}
