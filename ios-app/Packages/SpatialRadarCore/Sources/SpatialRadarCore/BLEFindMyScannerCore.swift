import Foundation

// MARK: - Raw BLE Advertisement Packet

public struct BLEAdvertisementPacket: Sendable, Equatable {
    public let peripheralID: UUID
    public let localName: String?
    public let manufacturerData: Data?
    public let serviceUUIDs: [String]
    public let rssi: Double
    public let timestamp: TimeInterval

    public init(
        peripheralID: UUID,
        localName: String? = nil,
        manufacturerData: Data? = nil,
        serviceUUIDs: [String] = [],
        rssi: Double,
        timestamp: TimeInterval
    ) {
        self.peripheralID = peripheralID
        self.localName = localName
        self.manufacturerData = manufacturerData
        self.serviceUUIDs = serviceUUIDs.map { $0.uppercased() }
        self.rssi = rssi
        self.timestamp = timestamp
    }

    public var isValidSignal: Bool {
        BLESignalValidator.isValid(rssi: rssi)
    }
}

// MARK: - Apple Find My Manufacturer Payload Decoding

public struct DecodedManufacturerSignature: Sendable, Equatable {
    public static let appleCompanyID: UInt16 = 0x004C
    public static let findMyOfflineFindingType: UInt8 = 0x12
    public static let continuityProximityPairingType: UInt8 = 0x07
    public static let findMyNearbyActionType: UInt8 = 0x19
    public static let findMyServiceUUID = "FD44"

    private static let compatiblePayloadTypes: Set<UInt8> = [
        findMyOfflineFindingType,
        continuityProximityPairingType,
        findMyNearbyActionType
    ]

    public let companyID: UInt16
    public let payloadType: UInt8?
    public let payloadLength: Int?
    public let rotatingPayloadHex: String?

    public init(
        companyID: UInt16,
        payloadType: UInt8?,
        payloadLength: Int?,
        rotatingPayloadHex: String? = nil
    ) {
        self.companyID = companyID
        self.payloadType = payloadType
        self.payloadLength = payloadLength
        self.rotatingPayloadHex = rotatingPayloadHex
    }

    public var isAppleFindMyCompatible: Bool {
        guard companyID == Self.appleCompanyID, let payloadType else { return false }
        return Self.compatiblePayloadTypes.contains(payloadType)
    }
}

public enum BLEManufacturerParser {
    private enum ByteOffset {
        static let companyIDLow = 0
        static let companyIDHigh = 1
        static let payloadType = 2
        static let declaredLength = 3
        static let rotatingKeyPayloadStart = 4
    }

    public static func decode(_ data: Data?) -> DecodedManufacturerSignature? {
        guard let data, data.count >= 2 else { return nil }

        let companyID = decodeLittleEndianUInt16(from: data)
        guard data.count >= 3 else {
            return DecodedManufacturerSignature(
                companyID: companyID,
                payloadType: nil,
                payloadLength: nil
            )
        }

        let start = data.startIndex
        let payloadType = data[data.index(start, offsetBy: ByteOffset.payloadType)]
        let declaredLength: Int = data.count >= 4
            ? Int(data[data.index(start, offsetBy: ByteOffset.declaredLength)])
            : (data.count - ByteOffset.declaredLength)

        let payloadHex: String?
        if data.count > ByteOffset.rotatingKeyPayloadStart {
            let payloadRange = data.index(start, offsetBy: ByteOffset.rotatingKeyPayloadStart)..<data.endIndex
            payloadHex = data[payloadRange].map { String(format: "%02X", $0) }.joined()
        } else {
            payloadHex = nil
        }

        return DecodedManufacturerSignature(
            companyID: companyID,
            payloadType: payloadType,
            payloadLength: declaredLength,
            rotatingPayloadHex: payloadHex
        )
    }

    public static func formatShortHardwareID(_ uuid: UUID) -> String {
        let hexDigits = uuid.uuidString.replacingOccurrences(of: "-", with: "").uppercased()
        let firstGroup = hexDigits.prefix(4)
        let secondGroup = hexDigits.dropFirst(4).prefix(4)
        return "#\(firstGroup)-\(secondGroup)"
    }

    public static func isFindMyCandidate(_ packet: BLEAdvertisementPacket) -> Bool {
        if let signature = decode(packet.manufacturerData), signature.isAppleFindMyCompatible {
            return true
        }
        return packet.serviceUUIDs.contains(DecodedManufacturerSignature.findMyServiceUUID)
    }

    private static func decodeLittleEndianUInt16(from data: Data) -> UInt16 {
        let start = data.startIndex
        let low = UInt16(data[data.index(start, offsetBy: ByteOffset.companyIDLow)])
        let high = UInt16(data[data.index(start, offsetBy: ByteOffset.companyIDHigh)]) << 8
        return low | high
    }
}

// MARK: - Live Candidate Metadata & Reduced-Sensitivity Pairing Evaluator

/// Live identification details of a close BLE candidate currently sensed during pairing.
public struct DetectedCandidateInfo: Sendable, Equatable {
    public let peripheralID: UUID
    public let shortID: String
    public let localName: String?
    public let companyIDHex: String?
    public let payloadTypeHex: String?
    public let rotatingPayloadHex: String?
    public let averageRSSI: Double
    public let sampleCount: Int
    public let requiredCount: Int

    public init(
        peripheralID: UUID,
        localName: String?,
        decoded: DecodedManufacturerSignature?,
        averageRSSI: Double,
        sampleCount: Int,
        requiredCount: Int
    ) {
        self.peripheralID = peripheralID
        self.shortID = BLEManufacturerParser.formatShortHardwareID(peripheralID)
        self.localName = localName
        self.companyIDHex = decoded.map { String(format: "0x%04X", $0.companyID) }
        self.payloadTypeHex = decoded?.payloadType.map { String(format: "0x%02X", $0) }
        self.rotatingPayloadHex = decoded?.rotatingPayloadHex
        self.averageRSSI = averageRSSI
        self.sampleCount = sampleCount
        self.requiredCount = requiredCount
    }
}

public enum ProximityEnrollmentStatus: Sendable, Equatable {
    case waitingForCloseProximity(closestCandidate: DetectedCandidateInfo?)
    case collecting(candidate: DetectedCandidateInfo)
    case ambiguousMultipleStrongEmitters(candidates: [DetectedCandidateInfo])
    case enrolled(TrackerFingerprint)
}

/// Reduced-sensitivity close-contact detector:
/// - Completely ignores any already-paired tracker (by peripheral UUID or Find My payload hex).
/// - Completely drops any signal weaker than `strictDetectionCutoffRSSI` (default `-50 dBm`) so distant devices are ignored.
/// - Requires immediate physical proximity (`> minimumProximityRSSI`, default `-42 dBm`) to lock and enroll.
public struct ProximityEnrollmentEvaluator: Sendable {
    private struct RankedCandidate {
        let info: DetectedCandidateInfo
        let packets: [BLEAdvertisementPacket]
        let decoded: DecodedManufacturerSignature?
    }

    public let minimumProximityRSSI: Double
    public let strictDetectionCutoffRSSI: Double
    public let requiredSampleCount: Int
    public let windowDurationSeconds: TimeInterval
    public let isolationMarginDBm: Double
    public let excludedPeripheralIDs: Set<UUID>
    public let excludedPayloadHexes: Set<String>

    private var recentPackets: [BLEAdvertisementPacket] = []

    public init(
        minimumProximityRSSI: Double = -42.0,
        strictDetectionCutoffRSSI: Double = -50.0,
        requiredSampleCount: Int = 5,
        windowDurationSeconds: TimeInterval = 3.0,
        isolationMarginDBm: Double = 10.0,
        excludedPeripheralIDs: Set<UUID> = [],
        excludedPayloadHexes: Set<String> = []
    ) {
        self.minimumProximityRSSI = minimumProximityRSSI
        self.strictDetectionCutoffRSSI = min(strictDetectionCutoffRSSI, minimumProximityRSSI)
        self.requiredSampleCount = requiredSampleCount
        self.windowDurationSeconds = windowDurationSeconds
        self.isolationMarginDBm = isolationMarginDBm
        self.excludedPeripheralIDs = excludedPeripheralIDs
        self.excludedPayloadHexes = excludedPayloadHexes
    }

    public mutating func reset() {
        recentPackets.removeAll(keepingCapacity: true)
    }

    public mutating func ingest(
        _ packet: BLEAdvertisementPacket,
        trackerLabel: String = "UGREEN FineTrack",
        iconName: String = TrackerFingerprint.defaultIconName
    ) -> ProximityEnrollmentStatus {
        pruneExpiredPackets(relativeTo: packet.timestamp)

        guard packet.isValidSignal,
              !isAlreadyPairedEmitter(packet),
              packet.rssi >= strictDetectionCutoffRSSI else {
            return currentWaitingStatus()
        }

        recentPackets.append(packet)

        let ranked = rankedCandidates()
        guard let leader = ranked.first else {
            return .waitingForCloseProximity(closestCandidate: nil)
        }

        guard leader.info.averageRSSI > minimumProximityRSSI else {
            return .waitingForCloseProximity(closestCandidate: leader.info)
        }

        if ranked.count >= 2 {
            let runnerUp = ranked[1]
            if (leader.info.averageRSSI - runnerUp.info.averageRSSI) < isolationMarginDBm {
                return .ambiguousMultipleStrongEmitters(candidates: [leader.info, runnerUp.info])
            }
        }

        let closeSamples = leader.packets.filter { $0.rssi > minimumProximityRSSI }
        guard closeSamples.count >= requiredSampleCount else {
            let collectingInfo = DetectedCandidateInfo(
                peripheralID: leader.info.peripheralID,
                localName: leader.info.localName,
                decoded: leader.decoded,
                averageRSSI: leader.info.averageRSSI,
                sampleCount: closeSamples.count,
                requiredCount: requiredSampleCount
            )
            return .collecting(candidate: collectingInfo)
        }

        let representative = closeSamples.last ?? packet
        return .enrolled(
            makeFingerprint(
                from: representative,
                leader: leader.info,
                label: trackerLabel,
                iconName: iconName,
                timestamp: packet.timestamp
            )
        )
    }

    private mutating func pruneExpiredPackets(relativeTo timestamp: TimeInterval) {
        let cutoff = timestamp - windowDurationSeconds
        recentPackets.removeAll { $0.timestamp < cutoff }
    }

    private func isAlreadyPairedEmitter(_ packet: BLEAdvertisementPacket) -> Bool {
        if excludedPeripheralIDs.contains(packet.peripheralID) {
            return true
        }
        guard let payloadHex = BLEManufacturerParser.decode(packet.manufacturerData)?.rotatingPayloadHex else {
            return false
        }
        return excludedPayloadHexes.contains(payloadHex)
    }

    private func currentWaitingStatus() -> ProximityEnrollmentStatus {
        .waitingForCloseProximity(closestCandidate: rankedCandidates().first?.info)
    }

    private func rankedCandidates() -> [RankedCandidate] {
        let packetsByPeripheral = Dictionary(grouping: recentPackets, by: \.peripheralID)
        return packetsByPeripheral.compactMap { peripheralID, packets in
            guard let latestPacket = packets.last else { return nil }
            let meanRSSI = packets.reduce(0.0) { $0 + $1.rssi } / Double(packets.count)
            let decoded = BLEManufacturerParser.decode(latestPacket.manufacturerData)
            let closeSampleCount = packets.filter { $0.rssi > minimumProximityRSSI }.count
            let candidateInfo = DetectedCandidateInfo(
                peripheralID: peripheralID,
                localName: latestPacket.localName,
                decoded: decoded,
                averageRSSI: meanRSSI,
                sampleCount: closeSampleCount,
                requiredCount: requiredSampleCount
            )
            return RankedCandidate(info: candidateInfo, packets: packets, decoded: decoded)
        }
        .sorted { $0.info.averageRSSI > $1.info.averageRSSI }
    }

    private func makeFingerprint(
        from representativePacket: BLEAdvertisementPacket,
        leader: DetectedCandidateInfo,
        label: String,
        iconName: String,
        timestamp: TimeInterval
    ) -> TrackerFingerprint {
        let decoded = BLEManufacturerParser.decode(representativePacket.manufacturerData)
        return TrackerFingerprint(
            label: label,
            iconName: iconName,
            companyID: decoded?.companyID ?? DecodedManufacturerSignature.appleCompanyID,
            payloadType: decoded?.payloadType,
            payloadLength: decoded?.payloadLength,
            lastPayloadFingerprintHex: decoded?.rotatingPayloadHex,
            serviceUUIDs: representativePacket.serviceUUIDs,
            calibratedTxPowerAt1m: LogDistanceRadioModel.defaultTxPowerAt1m,
            enrolledRSSIAtPairing: leader.averageRSSI,
            activeSessionPeripheralID: leader.peripheralID,
            lastSeenTimestamp: timestamp
        )
    }
}

// MARK: - Active Session Tracker Matcher (BLE MAC Rotation Resilient)

public struct SessionTrackerMatcher: Sendable {
    private static let rssiSmoothingPreviousWeight: Double = 0.7
    private static let rssiSmoothingIncomingWeight: Double = 0.3

    public private(set) var fingerprint: TrackerFingerprint
    public private(set) var lastSmoothedRSSI: Double?
    public let excludedPeripheralIDs: Set<UUID>
    public let excludedPayloadHexes: Set<String>

    public let activeLockTimeoutSeconds: TimeInterval = 20.0
    public let rotationSilenceThresholdSeconds: TimeInterval = 4.0
    public let maxRotationRSSIJumpDBm: Double = 12.0

    private var hasReceivedPacketInCurrentRun: Bool = false

    public init(
        fingerprint: TrackerFingerprint,
        excludedPeripheralIDs: Set<UUID> = [],
        excludedPayloadHexes: Set<String> = []
    ) {
        self.fingerprint = fingerprint
        self.excludedPeripheralIDs = excludedPeripheralIDs
        self.excludedPayloadHexes = excludedPayloadHexes
    }

    public mutating func accept(_ packet: BLEAdvertisementPacket) -> RSSISample? {
        guard packet.isValidSignal,
              !excludedPeripheralIDs.contains(packet.peripheralID) else {
            return nil
        }

        let decoded = BLEManufacturerParser.decode(packet.manufacturerData)
        if let incomingHex = decoded?.rotatingPayloadHex,
           excludedPayloadHexes.contains(incomingHex) {
            return nil
        }

        // 1. Direct match on bound peripheral UUID or identical rolling Find My payload
        if matchesDirectlyBoundIdentity(packet: packet, decoded: decoded) {
            return bindAndAccept(packet: packet, decoded: decoded)
        }

        // 2. While the bound tracker was heard < 4.0s ago, ignore all other emitters
        guard !isWithinSilenceGuardWindow(at: packet.timestamp) else {
            return nil
        }

        // 3. Post-MAC-rotation handover (> 4.0s silence with matching signature & coherent RSSI)
        guard fingerprint.matchesSignature(of: packet),
              isCoherentRSSIForRotation(incomingRSSI: packet.rssi, at: packet.timestamp) else {
            return nil
        }

        return bindAndAccept(packet: packet, decoded: decoded)
    }

    private func matchesDirectlyBoundIdentity(
        packet: BLEAdvertisementPacket,
        decoded: DecodedManufacturerSignature?
    ) -> Bool {
        if let lockedID = fingerprint.activeSessionPeripheralID, packet.peripheralID == lockedID {
            return true
        }
        if let savedHex = fingerprint.lastPayloadFingerprintHex,
           !savedHex.isEmpty,
           savedHex == decoded?.rotatingPayloadHex {
            return true
        }
        return false
    }

    private func isWithinSilenceGuardWindow(at timestamp: TimeInterval) -> Bool {
        guard let lastSeen = fingerprint.lastSeenTimestamp else { return false }
        let elapsed = timestamp - lastSeen
        if hasReceivedPacketInCurrentRun {
            return elapsed <= rotationSilenceThresholdSeconds
        }
        return elapsed >= 0 && elapsed <= rotationSilenceThresholdSeconds
    }

    private func isCoherentRSSIForRotation(incomingRSSI: Double, at timestamp: TimeInterval) -> Bool {
        guard hasReceivedPacketInCurrentRun,
              let previousRSSI = lastSmoothedRSSI,
              let lastSeen = fingerprint.lastSeenTimestamp,
              (timestamp - lastSeen) <= activeLockTimeoutSeconds else {
            return true
        }
        return abs(incomingRSSI - previousRSSI) <= maxRotationRSSIJumpDBm
    }

    private mutating func bindAndAccept(
        packet: BLEAdvertisementPacket,
        decoded: DecodedManufacturerSignature?
    ) -> RSSISample {
        fingerprint.activeSessionPeripheralID = packet.peripheralID
        if let rotatingHex = decoded?.rotatingPayloadHex {
            fingerprint.lastPayloadFingerprintHex = rotatingHex
        }
        hasReceivedPacketInCurrentRun = true
        fingerprint.lastSeenTimestamp = packet.timestamp

        if let currentRSSI = lastSmoothedRSSI {
            lastSmoothedRSSI =
                currentRSSI * Self.rssiSmoothingPreviousWeight +
                packet.rssi * Self.rssiSmoothingIncomingWeight
        } else {
            lastSmoothedRSSI = packet.rssi
        }

        return RSSISample(rssi: packet.rssi, timestamp: packet.timestamp)
    }
}
