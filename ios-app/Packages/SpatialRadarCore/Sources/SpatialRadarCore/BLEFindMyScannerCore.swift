import Foundation

// MARK: - Raw BLE Advertisement Packet

public struct BLEAdvertisementPacket: Sendable, Equatable {
    public let peripheralID: UUID
    public let localName: String?
    public let manufacturerData: Data?
    public let serviceUUIDs: [String]
    public let serviceDataHex: [String: String]
    public let isConnectable: Bool?
    public let txPowerLevel: Int?
    public let rssi: Double
    public let timestamp: TimeInterval

    public init(
        peripheralID: UUID,
        localName: String? = nil,
        manufacturerData: Data? = nil,
        serviceUUIDs: [String] = [],
        serviceDataHex: [String: String] = [:],
        isConnectable: Bool? = nil,
        txPowerLevel: Int? = nil,
        rssi: Double,
        timestamp: TimeInterval
    ) {
        self.peripheralID = peripheralID
        self.localName = localName
        self.manufacturerData = manufacturerData
        self.serviceUUIDs = serviceUUIDs.map { $0.uppercased() }
        self.serviceDataHex = Dictionary(
            uniqueKeysWithValues: serviceDataHex.map { ($0.key.uppercased(), $0.value.uppercased()) }
        )
        self.isConnectable = isConnectable
        self.txPowerLevel = txPowerLevel
        self.rssi = rssi
        self.timestamp = timestamp
    }

    public var isValidSignal: Bool {
        BLESignalValidator.isValid(rssi: rssi)
    }

    public var rawManufacturerHex: String? {
        BLEManufacturerParser.formatGroupedHex(manufacturerData)
    }
}

// MARK: - Apple Find My Manufacturer Payload Decoding

public struct DecodedManufacturerSignature: Sendable, Equatable {
    public static let appleCompanyID: UInt16 = 0x004C
    public static let findMyOfflineFindingType: UInt8 = 0x12
    public static let continuityProximityPairingType: UInt8 = 0x07
    public static let findMyNearbyActionType: UInt8 = 0x19
    public static let findMyServiceUUID = "FD44"

    /// Apple Continuity sub-protocols emitted strictly by macOS / iOS / watchOS / tvOS hosts (never by a Find My tracker):
    /// 0x05 AirDrop, 0x09/0x0A AirPlay, 0x0B MagicSwitch, 0x0C Handoff, 0x0D/0x0E Hotspot, 0x0F NearbyAction, 0x10 NearbyInfo, 0x16 Tether.
    public static let nonTrackerAppleContinuityTypes: Set<UInt8> = [
        0x05, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x10, 0x16
    ]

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

    /// Minimum hex character count (4 bytes = 8 hex chars) for a rotating payload to act as a unique tracker key.
    /// Short 2-byte Find My Nearby status payloads (e.g. "0000") are shared across trackers and must not be treated as unique IDs.
    public static let minimumUniquePayloadHexLength = 8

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

    public static func formatGroupedHex(_ data: Data?) -> String? {
        guard let data, !data.isEmpty else { return nil }
        var groups: [String] = []
        groups.reserveCapacity((data.count + 1) / 2)
        var current = ""
        for (idx, byte) in data.enumerated() {
            current.append(String(format: "%02X", byte))
            if idx.isMultiple(of: 2) == false || idx == data.count - 1 {
                groups.append(current)
                current = ""
            }
        }
        return groups.joined(separator: " ")
    }

    public static func isUniquePayloadFingerprintHex(_ hex: String?) -> Bool {
        guard let hex else { return false }
        return hex.count >= minimumUniquePayloadHexLength
    }

    public static func isFindMyCandidate(_ packet: BLEAdvertisementPacket) -> Bool {
        if let signature = decode(packet.manufacturerData), signature.isAppleFindMyCompatible {
            return true
        }
        if packet.serviceUUIDs.contains(DecodedManufacturerSignature.findMyServiceUUID) {
            return true
        }
        return packet.serviceDataHex.keys.contains(DecodedManufacturerSignature.findMyServiceUUID)
    }

    /// Identifies system Continuity packets sent by nearby Macs, iPhones, iPads, or Apple Watches so they are never paired as trackers.
    public static func isKnownNonTrackerAppleContinuityDevice(_ packet: BLEAdvertisementPacket) -> Bool {
        if packet.serviceUUIDs.contains(DecodedManufacturerSignature.findMyServiceUUID) ||
           packet.serviceDataHex.keys.contains(DecodedManufacturerSignature.findMyServiceUUID) {
            return false
        }
        guard let decoded = decode(packet.manufacturerData),
              decoded.companyID == DecodedManufacturerSignature.appleCompanyID,
              let payloadType = decoded.payloadType else {
            return false
        }
        return DecodedManufacturerSignature.nonTrackerAppleContinuityTypes.contains(payloadType)
    }

    public static func describeFrame(_ packet: BLEAdvertisementPacket) -> String {
        if let decoded = decode(packet.manufacturerData) {
            if decoded.companyID == DecodedManufacturerSignature.appleCompanyID {
                switch decoded.payloadType {
                case 0x12:
                    if let len = decoded.payloadLength {
                        let mode = len <= 4 ? "Nearby" : "Separated"
                        return "Find My \(mode) (0x12 • \(len) oct.)"
                    }
                    return "Apple Find My (0x12)"
                case 0x19:
                    return "Find My Item (0x19)"
                case 0x07:
                    return "Proximité Accessoire (0x07)"
                case 0x02:
                    return "Balise iBeacon (0x02)"
                case let .some(other) where DecodedManufacturerSignature.nonTrackerAppleContinuityTypes.contains(other):
                    return String(format: "Apple Continuity Mac/iOS (0x%02X)", other)
                case let .some(other):
                    return String(format: "Apple BLE (0x%02X)", other)
                case .none:
                    return "Apple BLE (0x004C)"
                }
            }
            let companyHex = String(format: "0x%04X", decoded.companyID)
            if let type = decoded.payloadType {
                return String(format: "Constructeur %@ (type 0x%02X)", companyHex, type)
            }
            return "Constructeur \(companyHex)"
        }

        if packet.serviceUUIDs.contains(DecodedManufacturerSignature.findMyServiceUUID) ||
           packet.serviceDataHex.keys.contains(DecodedManufacturerSignature.findMyServiceUUID) {
            return "Service Apple Find My (FD44)"
        }

        if !packet.serviceUUIDs.isEmpty {
            return "Services BLE (\(packet.serviceUUIDs.joined(separator: ", ")))"
        }

        if !packet.serviceDataHex.isEmpty {
            return "Service Data (\(packet.serviceDataHex.keys.sorted().joined(separator: ", ")))"
        }

        if let name = packet.localName, !name.isEmpty {
            return "Périphérique BLE « \(name) »"
        }

        return "Annonce BLE Standard"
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
    public let frameDescription: String
    public let averageRSSI: Double
    public let sampleCount: Int
    public let requiredCount: Int

    public init(
        peripheralID: UUID,
        localName: String?,
        decoded: DecodedManufacturerSignature?,
        frameDescription: String = "Annonce BLE",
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
        self.frameDescription = frameDescription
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
/// - Ignores known Mac/iPhone/Watch Continuity frames (`0x10`, `0x0C`, `0x09`, `0x05`, etc.).
/// - Completely ignores any already-paired tracker (by peripheral UUID or unique Find My payload hex).
/// - Completely drops any signal weaker than `strictDetectionCutoffRSSI` (default `-50 dBm`).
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
              !BLEManufacturerParser.isKnownNonTrackerAppleContinuityDevice(packet),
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
                frameDescription: leader.info.frameDescription,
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
        guard let payloadHex = BLEManufacturerParser.decode(packet.manufacturerData)?.rotatingPayloadHex,
              BLEManufacturerParser.isUniquePayloadFingerprintHex(payloadHex) else {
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
                frameDescription: BLEManufacturerParser.describeFrame(latestPacket),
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
        let mergedServices = Array(
            Set(representativePacket.serviceUUIDs).union(representativePacket.serviceDataHex.keys)
        ).sorted()

        return TrackerFingerprint(
            label: label,
            iconName: iconName,
            companyID: decoded?.companyID ?? DecodedManufacturerSignature.appleCompanyID,
            payloadType: decoded?.payloadType,
            payloadLength: decoded?.payloadLength,
            lastPayloadFingerprintHex: decoded?.rotatingPayloadHex,
            serviceUUIDs: mergedServices,
            hasExplicitManufacturerData: decoded != nil,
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
    public let allowHeuristicMACRotation: Bool

    public let activeLockTimeoutSeconds: TimeInterval = 20.0
    public let rotationSilenceThresholdSeconds: TimeInterval = 4.0
    public let maxRotationRSSIJumpDBm: Double = 12.0

    private var hasReceivedPacketInCurrentRun: Bool = false

    public init(
        fingerprint: TrackerFingerprint,
        excludedPeripheralIDs: Set<UUID> = [],
        excludedPayloadHexes: Set<String> = [],
        allowHeuristicMACRotation: Bool = true
    ) {
        self.fingerprint = fingerprint
        self.excludedPeripheralIDs = excludedPeripheralIDs
        self.excludedPayloadHexes = excludedPayloadHexes
        self.allowHeuristicMACRotation = allowHeuristicMACRotation
    }

    public mutating func accept(_ packet: BLEAdvertisementPacket) -> RSSISample? {
        guard packet.isValidSignal,
              !BLEManufacturerParser.isKnownNonTrackerAppleContinuityDevice(packet),
              !excludedPeripheralIDs.contains(packet.peripheralID) else {
            return nil
        }

        let decoded = BLEManufacturerParser.decode(packet.manufacturerData)
        if let incomingHex = decoded?.rotatingPayloadHex,
           BLEManufacturerParser.isUniquePayloadFingerprintHex(incomingHex),
           excludedPayloadHexes.contains(incomingHex) {
            return nil
        }

        // 1. Direct match on bound peripheral UUID or identical unique Find My payload key
        if matchesDirectlyBoundIdentity(packet: packet, decoded: decoded) {
            return bindAndAccept(packet: packet, decoded: decoded)
        }

        // 2. Never auto-switch onto another UUID unless heuristic MAC rotation is enabled
        //    AND we already heard the bound tracker in this session (prevents startup hijacking).
        guard allowHeuristicMACRotation,
              hasReceivedPacketInCurrentRun,
              !isWithinSilenceGuardWindow(at: packet.timestamp) else {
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
           BLEManufacturerParser.isUniquePayloadFingerprintHex(savedHex),
           savedHex == decoded?.rotatingPayloadHex {
            return true
        }
        return false
    }

    private func isWithinSilenceGuardWindow(at timestamp: TimeInterval) -> Bool {
        guard let lastSeen = fingerprint.lastSeenTimestamp else { return false }
        let elapsed = timestamp - lastSeen
        return elapsed >= 0 && elapsed <= rotationSilenceThresholdSeconds
    }

    private func isCoherentRSSIForRotation(incomingRSSI: Double, at timestamp: TimeInterval) -> Bool {
        guard let previousRSSI = lastSmoothedRSSI,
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
