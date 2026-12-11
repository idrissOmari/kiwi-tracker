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

    @Test("Ignores MacBook / iPhone Apple Continuity frames (0x10 Nearby Info, 0x0C Handoff) during pairing and tracking")
    func ignoresMacBookAndPhoneContinuityFrames() {
        var evaluator = ProximityEnrollmentEvaluator()
        let macBookID = UUID()
        let macNearbyInfoPayload = Data([0x4C, 0x00, 0x10, 0x05, 0x0B, 0x1C, 0x01, 0x02, 0x03])
        let macHandoffPayload = Data([0x4C, 0x00, 0x0C, 0x0E, 0x01, 0x02, 0x03, 0x04])

        // Even right next to the phone at -33 dBm, MacBook Continuity packets MUST be completely ignored
        let status1 = evaluator.ingest(
            BLEAdvertisementPacket(peripheralID: macBookID, manufacturerData: macNearbyInfoPayload, rssi: -33.0, timestamp: 1.0)
        )
        let status2 = evaluator.ingest(
            BLEAdvertisementPacket(peripheralID: macBookID, manufacturerData: macHandoffPayload, rssi: -34.0, timestamp: 1.2)
        )

        #expect(status1 == .waitingForCloseProximity(closestCandidate: nil))
        #expect(status2 == .waitingForCloseProximity(closestCandidate: nil))
    }

    @Test("Prevents startup UUID hijacking before the bound tracker has emitted at least once in the session")
    func preventsStartupHijackingBeforeHearingBoundTracker() {
        let pairedTrackerID = UUID()
        let unrelatedNearbyDeviceID = UUID()

        let fingerprint = TrackerFingerprint(
            label: "Sac à dos",
            companyID: 0x004C,
            payloadType: 0x12,
            payloadLength: 0x19,
            lastPayloadFingerprintHex: "10AABBCC",
            serviceUUIDs: ["FD44"],
            hasExplicitManufacturerData: true,
            activeSessionPeripheralID: pairedTrackerID,
            lastSeenTimestamp: 100.0
        )

        var matcher = SessionTrackerMatcher(fingerprint: fingerprint)

        // 15 seconds after pairing (t = 115.0), user opens tracking; another device emits BEFORE pairedTrackerID
        let hijackedSample = matcher.accept(
            BLEAdvertisementPacket(
                peripheralID: unrelatedNearbyDeviceID,
                manufacturerData: secondTrackerPayload,
                serviceUUIDs: ["FD44"],
                rssi: -58.0,
                timestamp: 115.0
            )
        )

        #expect(hijackedSample == nil)
        #expect(matcher.fingerprint.activeSessionPeripheralID == pairedTrackerID)
    }

    @Test("Short 2-byte Find My Nearby payload (0x12 len 0x02) does not falsely exclude a second tracker")
    func shortNearbyPayloadDoesNotBlockSecondTracker() {
        let tracker1ID = UUID()
        let tracker2ID = UUID()
        let nearbyShortPayload = Data([0x4C, 0x00, 0x12, 0x02, 0x00, 0x00])

        var catalog = TrackerCatalog()
        catalog.addOrUpdate(
            TrackerFingerprint(
                label: "Tracker 1",
                companyID: 0x004C,
                payloadType: 0x12,
                payloadLength: 0x02,
                lastPayloadFingerprintHex: "0000",
                hasExplicitManufacturerData: true,
                activeSessionPeripheralID: tracker1ID
            )
        )

        var evaluator = ProximityEnrollmentEvaluator(
            excludedPeripheralIDs: catalog.excludedPeripheralIDs(),
            excludedPayloadHexes: catalog.excludedPayloadHexes()
        )

        let status = evaluator.ingest(
            BLEAdvertisementPacket(
                peripheralID: tracker2ID,
                manufacturerData: nearbyShortPayload,
                rssi: -36.0,
                timestamp: 2.0
            )
        )

        guard case let .collecting(candidate) = status else {
            Issue.record("Expected Tracker #2 with short Nearby payload to be accepted, got \(status)")
            return
        }
        #expect(candidate.peripheralID == tracker2ID)
    }

    @Test("TrackerSignalSessionMonitor logs strict post-pairing events, intervals, RSSI stats, and filters ambient noise")
    func signalMonitorStreamsStrictEventsAndTelemetry() {
        let targetID = UUID()
        let otherPairedID = UUID()
        let macBookID = UUID()
        let unknownNearbyTrackerID = UUID()

        let targetTracker = TrackerFingerprint(
            label: "Mes Clés UGREEN",
            companyID: 0x004C,
            payloadType: 0x12,
            payloadLength: 0x19,
            lastPayloadFingerprintHex: "10AABBCC",
            serviceUUIDs: ["FD44"],
            hasExplicitManufacturerData: true,
            activeSessionPeripheralID: targetID
        )

        var monitor = TrackerSignalSessionMonitor(
            fingerprint: targetTracker,
            excludedPeripheralIDs: [otherPairedID],
            excludedPayloadHexes: ["10DEADFF"],
            includeNearbyDiagnosticCandidates: false
        )

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // 1. MacBook Continuity packet -> filtered out
        let macEvent = monitor.ingest(
            BLEAdvertisementPacket(
                peripheralID: macBookID,
                manufacturerData: Data([0x4C, 0x00, 0x10, 0x05, 0x01, 0x02, 0x03]),
                rssi: -44.0,
                timestamp: 10.0
            ),
            receivedAt: t0
        )
        #expect(macEvent == nil)
        #expect(monitor.stats.filteredAppleContinuityPackets == 1)

        // 2. Other paired tracker packet -> ignored & counted
        let otherPairedEvent = monitor.ingest(
            BLEAdvertisementPacket(
                peripheralID: otherPairedID,
                manufacturerData: secondTrackerPayload,
                rssi: -49.0,
                timestamp: 10.2
            ),
            receivedAt: t0
        )
        #expect(otherPairedEvent == nil)
        #expect(monitor.stats.ignoredOtherPairedTrackerPackets == 1)

        // 3. First event from our paired tracker (#1)
        let event1 = monitor.ingest(
            BLEAdvertisementPacket(
                peripheralID: targetID,
                manufacturerData: appleOfflineFindingPayload,
                serviceUUIDs: ["FD44"],
                isConnectable: true,
                rssi: -52.0,
                timestamp: 11.0
            ),
            receivedAt: t0.addingTimeInterval(1.0)
        )
        #expect(event1?.sequenceNumber == 1)
        #expect(event1?.matchKind == .exactPeripheralUUID)
        #expect(event1?.deltaSincePreviousSeconds == nil)
        #expect(event1?.rawRSSI == -52.0)

        // 4. Second event 2.0s later when tracker moves closer (-43 dBm)
        let event2 = monitor.ingest(
            BLEAdvertisementPacket(
                peripheralID: targetID,
                manufacturerData: appleOfflineFindingPayload,
                serviceUUIDs: ["FD44"],
                isConnectable: true,
                rssi: -43.0,
                timestamp: 13.0
            ),
            receivedAt: t0.addingTimeInterval(3.0)
        )
        #expect(event2?.sequenceNumber == 2)
        #expect(event2?.deltaSincePreviousSeconds == 2.0)
        #expect(monitor.stats.matchedEventCount == 2)
        #expect(monitor.stats.minRSSI == -52.0)
        #expect(monitor.stats.maxRSSI == -43.0)
        #expect(monitor.stats.latestIntervalSeconds == 2.0)

        // 5. Unbound tracker ignored when diagnostic mode is OFF, surfaced when diagnostic mode is ON
        let hiddenDiag = monitor.ingest(
            BLEAdvertisementPacket(
                peripheralID: unknownNearbyTrackerID,
                manufacturerData: Data([0x4C, 0x00, 0x12, 0x02, 0x00, 0x01]),
                rssi: -60.0,
                timestamp: 13.5
            ),
            receivedAt: t0.addingTimeInterval(3.5)
        )
        #expect(hiddenDiag == nil)

        monitor.includeNearbyDiagnosticCandidates = true
        let visibleDiag = monitor.ingest(
            BLEAdvertisementPacket(
                peripheralID: unknownNearbyTrackerID,
                manufacturerData: Data([0x4C, 0x00, 0x12, 0x02, 0x00, 0x01]),
                rssi: -60.0,
                timestamp: 14.0
            ),
            receivedAt: t0.addingTimeInterval(4.0)
        )
        #expect(visibleDiag?.matchKind == .nearbyDiagnosticCandidate)
        #expect(monitor.stats.matchedEventCount == 2) // Strict count remains untouched
    }

    @Test("Blocks WHOOP 4.0/5.0 fitness bracelets, Heart Rate 180D straps, and unverified generic BLE devices from pairing")
    func blocksWhoopBraceletAndNonTrackerPeripherals() {
        var evaluator = ProximityEnrollmentEvaluator(
            minimumProximityRSSI: -48.0,
            strictDetectionCutoffRSSI: -70.0,
            requiredSampleCount: 3,
            windowDurationSeconds: 10.0,
            requireVerifiedTrackerSignature: true,
            manualConfirmationOnly: true
        )

        let whoop4ID = UUID()
        let whoop5ID = UUID()
        let randomSpeakerID = UUID()
        let ugreenTrackerID = UUID()

        // 1. WHOOP 4.0 packet right on the user's wrist (-35 dBm) with 6108xxxx UUID / 180D Heart Rate
        _ = evaluator.ingest(
            BLEAdvertisementPacket(
                peripheralID: whoop4ID,
                localName: "WHOOP 4B2910",
                serviceUUIDs: ["61080000-8D6D-82B8-614A-1C8CB0F8DCC6", "180D"],
                rssi: -35.0,
                timestamp: 1.0
            )
        )

        // 2. WHOOP 5.0 anonymous packet without localName, advertising FD4B0001-...
        _ = evaluator.ingest(
            BLEAdvertisementPacket(
                peripheralID: whoop5ID,
                serviceUUIDs: ["FD4B0001-CCE1-4033-93CE-002D5875F58A"],
                rssi: -34.0,
                timestamp: 1.2
            )
        )

        // 3. Generic unknown BLE gadget without Find My signature
        _ = evaluator.ingest(
            BLEAdvertisementPacket(
                peripheralID: randomSpeakerID,
                manufacturerData: Data([0xE0, 0x00, 0x01, 0x02]),
                rssi: -39.0,
                timestamp: 1.4
            )
        )

        let snapshotBeforeTracker = evaluator.currentSnapshot()
        #expect(snapshotBeforeTracker.candidates.isEmpty)
        #expect(snapshotBeforeTracker.blockedNonTrackerPacketCount == 2)
        #expect(snapshotBeforeTracker.ignoredUnverifiedPacketCount == 1)

        // 4. Even if user widens filter (requireVerifiedTrackerSignature = false), WHOOP MUST STILL BE BLOCKED
        evaluator.requireVerifiedTrackerSignature = false
        _ = evaluator.ingest(
            BLEAdvertisementPacket(
                peripheralID: whoop4ID,
                serviceUUIDs: ["180D"],
                rssi: -34.0,
                timestamp: 1.6
            )
        )
        #expect(evaluator.currentSnapshot().candidates.isEmpty)

        // 5. Real UGREEN FineTrack emitting every 2.0 seconds (t = 2.0, 4.0, 6.0)
        evaluator.requireVerifiedTrackerSignature = true
        for step in 0..<3 {
            let t = 2.0 + Double(step) * 2.0
            _ = evaluator.ingest(
                BLEAdvertisementPacket(
                    peripheralID: ugreenTrackerID,
                    manufacturerData: Data([0x4C, 0x00, 0x12, 0x02, 0x00, 0x04]),
                    serviceUUIDs: ["FD44"],
                    rssi: -46.0,
                    timestamp: t
                )
            )
        }

        let snapshotWithTracker = evaluator.currentSnapshot()
        #expect(snapshotWithTracker.candidates.count == 1)
        #expect(snapshotWithTracker.candidates.first?.peripheralID == ugreenTrackerID)
        #expect(snapshotWithTracker.candidates.first?.sampleCount == 3)

        let enrolled = evaluator.enrollCandidate(
            peripheralID: ugreenTrackerID,
            label: "UGREEN Clés",
            iconName: "key.fill",
            timestamp: 6.1
        )
        #expect(enrolled?.activeSessionPeripheralID == ugreenTrackerID)
        #expect(enrolled?.nonTrackerProfileWarningReason == nil)
    }

    @Test("BLEFrameInspector decodes global frame bytes, battery status bits, indexed hex dump, and service data")
    func inspectsCompleteRawBLEFrameContents() {
        // Status byte 0x50 = 0b0101_0000 -> bits 7..6 == 01 ("Batterie Moyenne")
        let packet = BLEAdvertisementPacket(
            peripheralID: UUID(),
            localName: "FineTrack",
            manufacturerData: Data([0x4C, 0x00, 0x12, 0x02, 0x50, 0xA4]),
            serviceUUIDs: ["FD44", "FCB2"],
            serviceDataHex: ["FCB2": "0100"],
            rawAdvertisementEntries: [
                "kCBAdvDataIsConnectable": "1",
                "kCBAdvDataManufacturerData": "<4C00 1202 50A4>"
            ],
            isConnectable: true,
            txPowerLevel: 0,
            rssi: -46.0,
            timestamp: 42.0
        )

        let inspected = BLEFrameInspector.inspect(packet)
        #expect(inspected.isVerifiedTracker == true)
        #expect(inspected.isKnownNonTracker == false)
        #expect(inspected.totalManufacturerBytes == 6)
        #expect(inspected.indexedHexDump?.contains("4C 00 12 02 50 A4") == true)
        #expect(inspected.decodedFields.contains(where: { $0.value.contains("Batterie Moyenne") }))
        #expect(inspected.decodedFields.contains(where: { $0.value == "FD44" }))
        #expect(inspected.rawDictionaryLines.count == 2)
    }

    @Test("Strictly targets UGREEN Finder Pro (kCBAdvDataLocalName + FE2C 00BFA7) and calibrates TxPower -10 dBm")
    func targetsRealUGREENFinderProPacketAndCalibratesTxPower() {
        var evaluator = ProximityEnrollmentEvaluator(
            minimumProximityRSSI: -62.0,
            strictDetectionCutoffRSSI: -80.0,
            requiredSampleCount: 2,
            windowDurationSeconds: 10.0,
            requireVerifiedTrackerSignature: true,
            targetLocalNameFilter: "UGREEN Finder Pro",
            manualConfirmationOnly: true
        )

        let otherFindMyID = UUID()
        let ugreenProID = UUID()

        // Non-UGREEN Find My packet is ignored when targetLocalNameFilter == "UGREEN Finder Pro"
        _ = evaluator.ingest(
            BLEAdvertisementPacket(
                peripheralID: otherFindMyID,
                manufacturerData: appleOfflineFindingPayload,
                rssi: -45.0,
                timestamp: 1.0
            )
        )
        #expect(evaluator.currentSnapshot().candidates.isEmpty)

        // Real captured UGREEN Finder Pro frame (-57 dBm, TxPower -10, FE2C: 00BF A7, Connectable)
        _ = evaluator.ingest(
            BLEAdvertisementPacket(
                peripheralID: ugreenProID,
                localName: "UGREEN Finder Pro",
                serviceDataHex: ["FE2C": "00BF A7"],
                isConnectable: true,
                txPowerLevel: -10,
                rssi: -57.0,
                timestamp: 1.5
            )
        )

        let candidates = evaluator.currentSnapshot().candidates
        #expect(candidates.count == 1)
        #expect(candidates.first?.peripheralID == ugreenProID)

        let fingerprint = evaluator.enrollCandidate(
            peripheralID: ugreenProID,
            label: "UGREEN Finder Pro",
            iconName: "key.fill",
            timestamp: 1.6
        )
        #expect(fingerprint?.advertisedLocalName == "UGREEN Finder Pro")
        #expect(fingerprint?.advertisedTxPowerLevel == -10)
        #expect(fingerprint?.calibratedTxPowerAt1m == -59.0)
        #expect(fingerprint?.nonTrackerProfileWarningReason == nil)

        // At -57 dBm with calibratedTxPowerAt1m = -59.0, distance is < 1.0 m (~0.84 m)
        let dist = LogDistanceRadioModel.estimatedDistanceMeters(
            smoothedRSSI: -57.0,
            txPowerAt1m: fingerprint?.calibratedTxPowerAt1m ?? -59.0
        )
        #expect(dist < 1.0 && dist > 0.7)
    }
}
