import Foundation
import Testing
@testable import SpatialRadarCore

@Suite("BLE Find My Manufacturer Parser, Proximity Enrollment & MAC Rotation")
struct BLEFingerprintTests {

    private let appleOfflineFindingPayload = Data([0x4C, 0x00, 0x12, 0x19, 0x10, 0xAA, 0xBB, 0xCC])

    @Test("Decodes Apple Company ID 0x004C little-endian and Find My Offline Finding type 0x12")
    func decodesAppleFindMyManufacturerData() {
        let decoded = BLEManufacturerParser.decode(appleOfflineFindingPayload)
        #expect(decoded?.companyID == 0x004C)
        #expect(decoded?.payloadType == 0x12)
        #expect(decoded?.payloadLength == 0x19)
        #expect(decoded?.isAppleFindMyCompatible == true)
    }

    @Test("ProximityEnrollmentEvaluator locks tracker at > -45 dBm with >= 10 dBm isolation")
    func enrollsTrackerWithImmediateProximityAndIsolation() {
        var evaluator = ProximityEnrollmentEvaluator()
        let ugreenID = UUID()
        let distantHeadphonesID = UUID()

        var lastStatus: ProximityEnrollmentStatus = .waitingForCloseProximity(strongestRSSI: nil)

        for index in 0..<5 {
            let t = Double(index) * 0.35
            // Background device at -62 dBm (> 10 dBm weaker)
            _ = evaluator.ingest(
                BLEAdvertisementPacket(
                    peripheralID: distantHeadphonesID,
                    manufacturerData: Data([0x4C, 0x00, 0x07, 0x19]),
                    rssi: -62.0,
                    timestamp: t
                )
            )
            // UGREEN FineTrack held right against the iPhone at -34 dBm
            lastStatus = evaluator.ingest(
                BLEAdvertisementPacket(
                    peripheralID: ugreenID,
                    manufacturerData: appleOfflineFindingPayload,
                    serviceUUIDs: ["FD44"],
                    rssi: -34.0,
                    timestamp: t + 0.05
                ),
                trackerLabel: "Clés Maison UGREEN"
            )
        }

        guard case let .enrolled(fingerprint) = lastStatus else {
            Issue.record("Expected .enrolled after 5 close samples, got \(lastStatus)")
            return
        }

        #expect(fingerprint.label == "Clés Maison UGREEN")
        #expect(fingerprint.companyID == 0x004C)
        #expect(fingerprint.payloadType == 0x12)
        #expect(fingerprint.activeSessionPeripheralID == ugreenID)
    }

    @Test("ProximityEnrollmentEvaluator flags ambiguity when two emitters are simultaneously > -45 dBm")
    func rejectsAmbiguousDualCloseEmitters() {
        var evaluator = ProximityEnrollmentEvaluator()
        let idA = UUID()
        let idB = UUID()

        _ = evaluator.ingest(BLEAdvertisementPacket(peripheralID: idA, manufacturerData: appleOfflineFindingPayload, rssi: -36.0, timestamp: 1.0))
        let status = evaluator.ingest(BLEAdvertisementPacket(peripheralID: idB, manufacturerData: appleOfflineFindingPayload, rssi: -39.0, timestamp: 1.1))

        #expect(status == .ambiguousMultipleStrongEmitters)
    }

    @Test("SessionTrackerMatcher seamlessly survives BLE MAC / peripheral UUID rotation after > 4s silence")
    func maintainsSessionAcrossMACAddressRotation() {
        let initialUUID = UUID()
        let rotatedUUID = UUID()
        let otherDeviceUUID = UUID()

        let fingerprint = TrackerFingerprint(
            label: "Sac à dos UGREEN",
            companyID: 0x004C,
            payloadType: 0x12,
            payloadLength: 0x19,
            serviceUUIDs: ["FD44"],
            calibratedTxPowerAt1m: -59.0,
            activeSessionPeripheralID: initialUUID,
            lastSeenTimestamp: 10.0
        )

        var matcher = SessionTrackerMatcher(fingerprint: fingerprint)

        // Active frame from initial UUID at t = 11.0s
        let sample1 = matcher.accept(
            BLEAdvertisementPacket(
                peripheralID: initialUUID,
                manufacturerData: appleOfflineFindingPayload,
                serviceUUIDs: ["FD44"],
                rssi: -66.0,
                timestamp: 11.0
            )
        )
        #expect(sample1 != nil)

        // Competing Find My packet at t = 12.0s (only 1.0s silence -> must be ignored!)
        let ignoredWhileActive = matcher.accept(
            BLEAdvertisementPacket(
                peripheralID: otherDeviceUUID,
                manufacturerData: appleOfflineFindingPayload,
                serviceUUIDs: ["FD44"],
                rssi: -67.0,
                timestamp: 12.0
            )
        )
        #expect(ignoredWhileActive == nil)
        #expect(matcher.fingerprint.activeSessionPeripheralID == initialUUID)

        // Tracker rotates its BLE random address at t = 16.0s (5.0s > 4.0s silence, coherent RSSI -64 dBm)
        let rotatedSample = matcher.accept(
            BLEAdvertisementPacket(
                peripheralID: rotatedUUID,
                manufacturerData: appleOfflineFindingPayload,
                serviceUUIDs: ["FD44"],
                rssi: -64.0,
                timestamp: 16.0
            )
        )
        #expect(rotatedSample?.rssi == -64.0)
        #expect(matcher.fingerprint.activeSessionPeripheralID == rotatedUUID)
    }
}
