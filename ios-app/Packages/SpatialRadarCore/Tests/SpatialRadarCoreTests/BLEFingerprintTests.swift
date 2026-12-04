import Foundation
import Testing
@testable import SpatialRadarCore

@Suite("BLE Find My Manufacturer Parser, Strict Proximity Enrollment, Multi-Tracker Isolation & MAC Rotation")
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

    @Test("Reduced sensitivity drops distant signals (< -50 dBm) and exposes live identifier on close candidate")
    func ignoresDistantSignalsAndExposesCloseCandidateIdentifier() {
        var evaluator = ProximityEnrollmentEvaluator()
        let mediumRangeDeviceID = UUID()
        let closeTrackerID = UUID()

        // -56 dBm is weaker than strictDetectionCutoffRSSI (-50 dBm) -> completely ignored
        let distantStatus = evaluator.ingest(
            BLEAdvertisementPacket(
                peripheralID: mediumRangeDeviceID,
                manufacturerData: appleOfflineFindingPayload,
                rssi: -56.0,
                timestamp: 1.0
            )
        )
        #expect(distantStatus == .waitingForCloseProximity(closestCandidate: nil))

        // -35 dBm (> -42 dBm) -> immediately identified with shortID & UUID on sample 1/5
        let closeStatus = evaluator.ingest(
            BLEAdvertisementPacket(
                peripheralID: closeTrackerID,
                manufacturerData: appleOfflineFindingPayload,
                serviceUUIDs: ["FD44"],
                rssi: -35.0,
                timestamp: 1.2
            ),
            trackerLabel: "Clés Maison UGREEN",
            iconName: "key.fill"
        )

        guard case let .collecting(candidate) = closeStatus else {
            Issue.record("Expected .collecting with candidate info, got \(closeStatus)")
            return
        }
        #expect(candidate.peripheralID == closeTrackerID)
        #expect(candidate.shortID == BLEManufacturerParser.formatShortHardwareID(closeTrackerID))
        #expect(candidate.companyIDHex == "0x004C")
        #expect(candidate.sampleCount == 1)
    }

    @Test("Completely ignores signals from already-paired trackers even when sitting right next to the phone")
    func completelyIgnoresAlreadyPairedTrackerSignalsDuringSecondEnrollment() {
        let pairedKeysID = UUID()
        let newBagID = UUID()

        var catalog = TrackerCatalog()
        let keysTracker = TrackerFingerprint(
            label: "Mes Clés",
            iconName: "key.fill",
            lastPayloadFingerprintHex: "10AABBCC",
            activeSessionPeripheralID: pairedKeysID
        )
        catalog.addOrUpdate(keysTracker)

        var evaluator = ProximityEnrollmentEvaluator(
            excludedPeripheralIDs: catalog.excludedPeripheralIDs(),
            excludedPayloadHexes: catalog.excludedPayloadHexes()
        )

        // Paired Keys tracker is right next to the phone at -32 dBm at the exact same time as new Bag tracker (-36 dBm)!
        // Keys signals MUST be completely ignored (neither leader nor runner-up ambiguity!)
        var lastStatus: ProximityEnrollmentStatus = .waitingForCloseProximity(closestCandidate: nil)
        for i in 0..<5 {
            let t = Double(i) * 0.3
            let ignoredStatus = evaluator.ingest(
                BLEAdvertisementPacket(
                    peripheralID: pairedKeysID,
                    manufacturerData: appleOfflineFindingPayload,
                    rssi: -32.0,
                    timestamp: t
                ),
                trackerLabel: "Sac à dos"
            )
            if i == 0 {
                #expect(ignoredStatus == .waitingForCloseProximity(closestCandidate: nil))
            }

            lastStatus = evaluator.ingest(
                BLEAdvertisementPacket(
                    peripheralID: newBagID,
                    manufacturerData: secondTrackerPayload,
                    serviceUUIDs: ["FD44"],
                    rssi: -36.0,
                    timestamp: t + 0.05
                ),
                trackerLabel: "Sac à dos",
                iconName: "backpack.fill"
            )
        }

        guard case let .enrolled(bagTracker) = lastStatus else {
            Issue.record("Expected second tracker to enroll cleanly while ignoring paired tracker #1, got \(lastStatus)")
            return
        }

        #expect(bagTracker.activeSessionPeripheralID == newBagID)
        #expect(bagTracker.shortHardwareID == BLEManufacturerParser.formatShortHardwareID(newBagID))
        #expect(bagTracker.enrolledRSSIAtPairing == -36.0)
    }

    @Test("Flags ambiguity with both identifiers when two UNPAIRED trackers are simultaneously > -42 dBm")
    func rejectsAmbiguousDualUnpairedCloseEmitters() {
        var evaluator = ProximityEnrollmentEvaluator()
        let idA = UUID()
        let idB = UUID()

        _ = evaluator.ingest(BLEAdvertisementPacket(peripheralID: idA, manufacturerData: appleOfflineFindingPayload, rssi: -34.0, timestamp: 1.0))
        let status = evaluator.ingest(BLEAdvertisementPacket(peripheralID: idB, manufacturerData: secondTrackerPayload, rssi: -37.0, timestamp: 1.1))

        guard case let .ambiguousMultipleStrongEmitters(candidates) = status else {
            Issue.record("Expected .ambiguousMultipleStrongEmitters, got \(status)")
            return
        }
        #expect(candidates.count == 2)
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
            excludedPeripheralIDs: [otherPairedBagUUID],
            excludedPayloadHexes: ["10DEADFF"]
        )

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
