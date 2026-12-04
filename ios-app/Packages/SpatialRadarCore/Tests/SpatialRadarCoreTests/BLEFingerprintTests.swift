import Foundation
import Testing
@testable import SpatialRadarCore

@Suite("BLE Find My Manufacturer Parser, Proximity Enrollment, Multi-Tracker Catalog & MAC Rotation")
struct BLEFingerprintTests {

    private let appleOfflineFindingPayload = Data([0x4C, 0x00, 0x12, 0x19, 0x10, 0xAA, 0xBB, 0xCC])
    private let secondTrackerPayload = Data([0x4C, 0x00, 0x12, 0x19, 0x10, 0xDE, 0xAD, 0xFF])

    @Test("Decodes Apple Company ID 0x004C little-endian, Find My type 0x12, and rotating key hex")
    func decodesAppleFindMyManufacturerData() {
        let decoded = BLEManufacturerParser.decode(appleOfflineFindingPayload)
        #expect(decoded?.companyID == 0x004C)
        #expect(decoded?.payloadType == 0x12)
        #expect(decoded?.payloadLength == 0x19)
        #expect(decoded?.rotatingPayloadHex == "10AABBCC")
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
            _ = evaluator.ingest(
                BLEAdvertisementPacket(
                    peripheralID: distantHeadphonesID,
                    manufacturerData: Data([0x4C, 0x00, 0x07, 0x19]),
                    rssi: -62.0,
                    timestamp: t
                )
            )
            lastStatus = evaluator.ingest(
                BLEAdvertisementPacket(
                    peripheralID: ugreenID,
                    manufacturerData: appleOfflineFindingPayload,
                    serviceUUIDs: ["FD44"],
                    rssi: -34.0,
                    timestamp: t + 0.05
                ),
                trackerLabel: "Clés Maison UGREEN",
                iconName: "key.fill"
            )
        }

        guard case let .enrolled(fingerprint) = lastStatus else {
            Issue.record("Expected .enrolled after 5 close samples, got \(lastStatus)")
            return
        }

        #expect(fingerprint.label == "Clés Maison UGREEN")
        #expect(fingerprint.iconName == "key.fill")
        #expect(fingerprint.companyID == 0x004C)
        #expect(fingerprint.payloadType == 0x12)
        #expect(fingerprint.lastPayloadFingerprintHex == "10AABBCC")
        #expect(fingerprint.activeSessionPeripheralID == ugreenID)
    }

    @Test("ProximityEnrollmentEvaluator flags already-paired tracker and enrolls a second distinct tracker")
    func preventsDuplicatePairingAndEnrollsMultipleTrackers() {
        let keysID = UUID()
        let bagID = UUID()

        var catalog = TrackerCatalog()
        let keysTracker = TrackerFingerprint(
            label: "Mes Clés",
            iconName: "key.fill",
            lastPayloadFingerprintHex: "10AABBCC",
            activeSessionPeripheralID: keysID
        )
        catalog.addOrUpdate(keysTracker)

        var evaluator = ProximityEnrollmentEvaluator(
            excludedPeripheralIDs: catalog.excludedPeripheralIDs()
        )

        // User accidentally holds the already-paired Keys tracker against the phone
        let duplicateStatus = evaluator.ingest(
            BLEAdvertisementPacket(
                peripheralID: keysID,
                manufacturerData: appleOfflineFindingPayload,
                rssi: -33.0,
                timestamp: 1.0
            ),
            trackerLabel: "Sac à dos"
        )
        #expect(duplicateStatus == .alreadyPaired(peripheralID: keysID))

        // User moves Keys away (> 50 cm, -65 dBm) and brings the new Bag tracker close (-35 dBm)
        evaluator.reset()
        var bagStatus: ProximityEnrollmentStatus = .waitingForCloseProximity(strongestRSSI: nil)
        for i in 0..<5 {
            let t = 5.0 + Double(i) * 0.3
            _ = evaluator.ingest(
                BLEAdvertisementPacket(peripheralID: keysID, manufacturerData: appleOfflineFindingPayload, rssi: -65.0, timestamp: t)
            )
            bagStatus = evaluator.ingest(
                BLEAdvertisementPacket(peripheralID: bagID, manufacturerData: secondTrackerPayload, rssi: -35.0, timestamp: t + 0.05),
                trackerLabel: "Sac à dos",
                iconName: "backpack.fill"
            )
        }

        guard case let .enrolled(bagTracker) = bagStatus else {
            Issue.record("Expected second tracker to enroll, got \(bagStatus)")
            return
        }
        catalog.addOrUpdate(bagTracker)

        #expect(catalog.trackers.count == 2)
        #expect(catalog.selectedTracker?.id == bagTracker.id)

        // User switches selection back to "Mes Clés" before tapping Localiser
        catalog.select(trackerID: keysTracker.id)
        #expect(catalog.selectedTracker?.label == "Mes Clés")
        #expect(catalog.excludedPeripheralIDs(except: keysTracker.id) == [bagID])
    }

    @Test("ProximityEnrollmentEvaluator flags ambiguity when two emitters are simultaneously > -45 dBm")
    func rejectsAmbiguousDualCloseEmitters() {
        var evaluator = ProximityEnrollmentEvaluator()
        let idA = UUID()
        let idB = UUID()

        _ = evaluator.ingest(BLEAdvertisementPacket(peripheralID: idA, manufacturerData: appleOfflineFindingPayload, rssi: -36.0, timestamp: 1.0))
        let status = evaluator.ingest(BLEAdvertisementPacket(peripheralID: idB, manufacturerData: secondTrackerPayload, rssi: -39.0, timestamp: 1.1))

        #expect(status == .ambiguousMultipleStrongEmitters)
    }

    @Test("SessionTrackerMatcher survives BLE MAC rotation while ignoring other paired trackers")
    func maintainsSessionAcrossMACAddressRotationAndExcludesOtherPairedTrackers() {
        let initialUUID = UUID()
        let rotatedUUID = UUID()
        let otherPairedBagUUID = UUID()

        let fingerprint = TrackerFingerprint(
            label: "Mes Clés",
            companyID: 0x004C,
            payloadType: 0x12,
            payloadLength: 0x19,
            lastPayloadFingerprintHex: "10AABBCC",
            serviceUUIDs: ["FD44"],
            calibratedTxPowerAt1m: -59.0,
            activeSessionPeripheralID: initialUUID,
            lastSeenTimestamp: 10.0
        )

        var matcher = SessionTrackerMatcher(
            fingerprint: fingerprint,
            excludedPeripheralIDs: [otherPairedBagUUID]
        )

        // Works even if user taps "Localiser" 300 seconds after pairing!
        let sampleAfterLongPause = matcher.accept(
            BLEAdvertisementPacket(
                peripheralID: initialUUID,
                manufacturerData: appleOfflineFindingPayload,
                serviceUUIDs: ["FD44"],
                rssi: -66.0,
                timestamp: 310.0
            )
        )
        #expect(sampleAfterLongPause?.rssi == -66.0)

        // Never locks onto the user's OTHER paired tracker even after > 5s silence
        let ignoredOtherPaired = matcher.accept(
            BLEAdvertisementPacket(
                peripheralID: otherPairedBagUUID,
                manufacturerData: secondTrackerPayload,
                serviceUUIDs: ["FD44"],
                rssi: -65.0,
                timestamp: 316.0
            )
        )
        #expect(ignoredOtherPaired == nil)

        // Tracker rotates its BLE random address at t = 317.0s (7.0s > 4.0s silence, coherent RSSI -64 dBm)
        let rotatedSample = matcher.accept(
            BLEAdvertisementPacket(
                peripheralID: rotatedUUID,
                manufacturerData: Data([0x4C, 0x00, 0x12, 0x19, 0x10, 0x99, 0x88, 0x77]),
                serviceUUIDs: ["FD44"],
                rssi: -64.0,
                timestamp: 317.0
            )
        )
        #expect(rotatedSample?.rssi == -64.0)
        #expect(matcher.fingerprint.activeSessionPeripheralID == rotatedUUID)
    }
}
