// QNScaleDriverTests.swift — Protocol-level unit tests for ScaleDriverRegistry and QNScaleDriver/QNScaleSession.
// INVARIANT: Pure synthetic BLE byte frames only; never embed real hardware MAC literals or personal health data.
// WHY: Locks Type 1 (FFE0) vs Type 2 (FFF0) GATT routing, frame checksums, divisor switching, and idempotent handshakes.

import Foundation
import Testing
@testable import Ballast

@Suite("QNScaleDriver BLE Protocol")
struct QNScaleDriverTests {
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func driverMatchingCoversServicesAndNames() {
        let driver = QNScaleDriver()

        #expect(driver.matches(name: nil, advertisedServices: ["FFE0"], manufacturerData: nil))
        #expect(driver.matches(name: nil, advertisedServices: ["fff0"], manufacturerData: nil))
        #expect(driver.matches(name: "QN-Scale", advertisedServices: [], manufacturerData: nil))
        #expect(driver.matches(name: "RENPHO-Scale", advertisedServices: [], manufacturerData: nil))
        #expect(driver.matches(name: "SEB-Scale-01", advertisedServices: [], manufacturerData: nil))
        #expect(!driver.matches(name: "HeartRateMonitor", advertisedServices: ["180D"], manufacturerData: nil))
        #expect(!driver.matches(name: nil, advertisedServices: [], manufacturerData: nil))
    }

    @Test func registryResolvesDriversAndServiceUUIDs() {
        #expect(ScaleDriverRegistry.allDiscoveryServiceUUIDs == ["FFE0", "FFF0"])
        #expect(ScaleDriverRegistry.allGATTServiceUUIDs == ["FFE0", "FFF0"])

        let matched = ScaleDriverRegistry.match(name: "QN-Scale", advertisedServices: [], manufacturerData: nil)
        #expect(matched?.id == "qn-scale")

        let byID = ScaleDriverRegistry.driver(id: "qn-scale")
        #expect(byID.id == "qn-scale")
        #expect(byID.supportsPendingConnect)

        // Unknown ID falls back safely to QNScaleDriver.
        let fallback = ScaleDriverRegistry.driver(id: "unknown-vendor")
        #expect(fallback.id == "qn-scale")
    }

    @Test func type1DiscoveryAndHandshakeRouting() {
        let session = QNScaleSession(now: { self.fixedDate })

        // Subscribe only to FFE1 (notify) and FFE2 (indicate); never write chars.
        #expect(session.onCharacteristicDiscovered(serviceUUID: "FFE0", characteristicUUID: "FFE1", supportsNotify: true, supportsIndicate: false))
        #expect(!session.onCharacteristicDiscovered(serviceUUID: "FFE0", characteristicUUID: "FFE1", supportsNotify: false, supportsIndicate: true))
        #expect(session.onCharacteristicDiscovered(serviceUUID: "FFE0", characteristicUUID: "FFE2", supportsNotify: false, supportsIndicate: true))
        #expect(!session.onCharacteristicDiscovered(serviceUUID: "FFE0", characteristicUUID: "FFE3", supportsNotify: false, supportsIndicate: false))
        #expect(!session.onCharacteristicDiscovered(serviceUUID: "FFE0", characteristicUUID: "FFE4", supportsNotify: false, supportsIndicate: false))
        #expect(!session.onCharacteristicDiscovered(serviceUUID: "180A", characteristicUUID: "2A29", supportsNotify: true, supportsIndicate: true))

        // Opcode 0x12: version 0x17, reversed MAC bytes, scaleDivisor flag 0x01 (-> 100.0).
        let frame12 = Data([0x12, 0x0B, 0x17, 0x06, 0x05, 0x04, 0x03, 0x02, 0x01, 0x00, 0x01])
        let out12 = session.onNotification(characteristicUUID: "FFE1", data: frame12)

        let expectedAddress = ["01", "02", "03", "04", "05", "06"].joined(separator: ":")
        #expect(out12.macAddress == expectedAddress)
        #expect(session.macAddress == expectedAddress)
        #expect(out12.writes.count == 2)

        // Type 1 routes 0x13 units -> FFE3 and 0x02 time -> FFE4.
        #expect(out12.writes[0].characteristicUUID == "FFE3")
        #expect(out12.writes[0].preferResponse)
        #expect(out12.writes[0].data == QNScaleSession.makeUnitsKgFrame(version: 0x17))

        #expect(out12.writes[1].characteristicUUID == "FFE4")
        #expect(out12.writes[1].preferResponse)
        #expect(out12.writes[1].data == QNScaleSession.makeTimeFrame(date: fixedDate))

        // Handshake is idempotent on duplicate 0x12 notifications.
        let duplicate12 = session.onNotification(characteristicUUID: "FFE1", data: frame12)
        #expect(duplicate12.writes.isEmpty)

        // Opcode 0x14 routes 0x20 time sync -> FFE3 with version 0x17.
        let out14 = session.onNotification(characteristicUUID: "FFE1", data: Data([0x14, 0x05, 0x17, 0x00, 0x00]))
        #expect(out14.writes.count == 1)
        #expect(out14.writes[0].characteristicUUID == "FFE3")
        #expect(out14.writes[0].preferResponse)
        #expect(out14.writes[0].data == QNScaleSession.makeTimeSyncFrame(version: 0x17, date: fixedDate))

        // Time sync is idempotent on duplicate 0x14 notifications.
        let duplicate14 = session.onNotification(characteristicUUID: "FFE1", data: Data([0x14, 0x05, 0x17, 0x00, 0x00]))
        #expect(duplicate14.writes.isEmpty)
    }

    @Test func type2RoutesAllWritesToFFF2() {
        let session = QNScaleSession(now: { self.fixedDate })

        #expect(session.onCharacteristicDiscovered(serviceUUID: "fff0", characteristicUUID: "fff1", supportsNotify: true, supportsIndicate: false))
        #expect(!session.onCharacteristicDiscovered(serviceUUID: "fff0", characteristicUUID: "fff2", supportsNotify: false, supportsIndicate: false))

        let frame12 = Data([0x12, 0x0B, 0x15, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF, 0x00, 0x01])
        let out12 = session.onNotification(characteristicUUID: "FFF1", data: frame12)
        #expect(out12.writes.count == 2)
        #expect(out12.writes.allSatisfy { $0.characteristicUUID == "FFF2" && $0.preferResponse })

        let out14 = session.onNotification(characteristicUUID: "FFF1", data: Data([0x14, 0x05, 0x15]))
        #expect(out14.writes.count == 1)
        #expect(out14.writes[0].characteristicUUID == "FFF2")
        #expect(out14.writes[0].preferResponse)
    }

    @Test func opcode10ParsesWeightStabilityDivisorAndImpedance() {
        let sessionDiv100 = QNScaleSession(now: { self.fixedDate })
        _ = sessionDiv100.onNotification(
            characteristicUUID: "FFE1",
            data: Data([0x12, 0x0B, 0x15, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01])
        )

        // 7255 / 100 = 72.55 kg, unstable (0x00), impedance = 0 -> nil.
        let unstable = sessionDiv100.onNotification(
            characteristicUUID: "FFE1",
            data: Data([0x10, 0x0B, 0x15, 0x1C, 0x57, 0x00, 0x00, 0x00, 0x00, 0x00])
        )
        #expect(unstable.sample != nil)
        #expect(abs((unstable.sample?.weightKg ?? 0) - 72.55) < 0.001)
        #expect(unstable.sample?.isStable == false)
        #expect(unstable.sample?.impedanceOhm == nil)

        // 7255 / 100 = 72.55 kg, stable (0x01), impedance = 0x01F4 = 500 Ohm.
        let stable = sessionDiv100.onNotification(
            characteristicUUID: "FFE1",
            data: Data([0x10, 0x0B, 0x15, 0x1C, 0x57, 0x01, 0x01, 0xF4, 0x00, 0x00])
        )
        #expect(stable.sample?.isStable == true)
        #expect(stable.sample?.impedanceOhm == 500)

        // Scale divisor 10.0 when bytes[10] != 0x01: 725 / 10 = 72.5 kg.
        let sessionDiv10 = QNScaleSession(now: { self.fixedDate })
        _ = sessionDiv10.onNotification(
            characteristicUUID: "FFE1",
            data: Data([0x12, 0x0B, 0x15, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        )
        let div10Sample = sessionDiv10.onNotification(
            characteristicUUID: "FFE1",
            data: Data([0x10, 0x0B, 0x15, 0x02, 0xD5, 0x01, 0x02, 0x08, 0x00, 0x00])
        )
        #expect(abs((div10Sample.sample?.weightKg ?? 0) - 72.5) < 0.001)
        #expect(div10Sample.sample?.impedanceOhm == 520)

        // Short/empty frames are ignored safely without crashing.
        #expect(sessionDiv100.onNotification(characteristicUUID: "FFE1", data: Data()).sample == nil)
        #expect(sessionDiv100.onNotification(characteristicUUID: "FFE1", data: Data([0x10, 0x01, 0x02])).sample == nil)
    }

    @Test func frameBuildersComputeValidChecksumsAndLittleEndianEpoch2000() {
        let units = [UInt8](QNScaleSession.makeUnitsKgFrame(version: 0x15))
        #expect(units.count == 9)
        #expect(units[0] == 0x13)
        #expect(units[2] == 0x15)
        #expect(units[8] == QNScaleSession.checksum(Array(units.dropLast())))

        // fixedDate = 1_700_000_000; qnEpochOffset = 946_702_800 -> delta = 753_297_200 = 0x2CE66730.
        let expectedLE: [UInt8] = [0x30, 0x67, 0xE6, 0x2C]
        #expect(QNScaleSession.epoch2000LE(fixedDate) == expectedLE)

        let timeFrame = [UInt8](QNScaleSession.makeTimeFrame(date: fixedDate))
        #expect(timeFrame == [0x02] + expectedLE)

        let syncFrame = [UInt8](QNScaleSession.makeTimeSyncFrame(version: 0x15, date: fixedDate))
        #expect(syncFrame.count == 8)
        #expect(Array(syncFrame[0..<7]) == [0x20, 0x08, 0x15] + expectedLE)
        #expect(syncFrame[7] == QNScaleSession.checksum(Array(syncFrame.dropLast())))

        // Dates before 2000 clamp cleanly to zero instead of underflowing.
        let pre2000 = Date(timeIntervalSince1970: 0)
        #expect(QNScaleSession.epoch2000LE(pre2000) == [0, 0, 0, 0])
    }
}
