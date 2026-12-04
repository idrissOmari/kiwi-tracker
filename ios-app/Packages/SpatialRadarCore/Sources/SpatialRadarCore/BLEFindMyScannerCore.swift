import Foundation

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
        rssi < 0 && rssi >= -105 && rssi != 127
    }
}

public struct DecodedManufacturerSignature: Sendable, Equatable {
    public static let appleCompanyID: UInt16 = 0x004C
    public static let findMyOfflineFindingType: UInt8 = 0x12
    public static let findMyServiceUUID = "FD44"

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
        companyID == Self.appleCompanyID && (payloadType == Self.findMyOfflineFindingType || payloadType == 0x07 || payloadType == 0x19)
    }
}

public enum BLEManufacturerParser {
    public static func decode(_ data: Data?) -> DecodedManufacturerSignature? {
        guard let data, data.count >= 2 else { return nil }
        let start = data.startIndex
        let low = UInt16(data[start])
        let high = UInt16(data[data.index(after: start)]) << 8
        let companyID = low | high

        guard data.count >= 3 else {
            return DecodedManufacturerSignature(companyID: companyID, payloadType: nil, payloadLength: nil)
        }
        let typeByte = data[data.index(start, offsetBy: 2)]
        let declaredLength: Int? = data.count >= 4 ? Int(data[data.index(start, offsetBy: 3)]) : (data.count - 3)

        let payloadHex: String?
        if data.count > 4 {
            let bodySlice = data[data.index(start, offsetBy: 4)..<data.endIndex]
            payloadHex = bodySlice.map { String(format: "%02X", $0) }.joined()
        } else {
            payloadHex = nil
        }

        return DecodedManufacturerSignature(
            companyID: companyID,
            payloadType: typeByte,
            payloadLength: declaredLength,
            rotatingPayloadHex: payloadHex
        )
    }

    public static func isFindMyCandidate(_ packet: BLEAdvertisementPacket) -> Bool {
        if let sig = decode(packet.manufacturerData), sig.isAppleFindMyCompatible {
            return true
        }
        return packet.serviceUUIDs.contains(DecodedManufacturerSignature.findMyServiceUUID)
    }
}

public struct TrackerFingerprint: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var label: String
    public var iconName: String
    public let companyID: UInt16
    public let payloadType: UInt8?
    public let payloadLength: Int?
    public var lastPayloadFingerprintHex: String?
    public let serviceUUIDs: [String]
    public let calibratedTxPowerAt1m: Double
    public var activeSessionPeripheralID: UUID?
    public var lastSeenTimestamp: TimeInterval?
    public var targetCoordinate: GeoCoordinate?
    public let enrolledAt: Date

    public init(
        id: UUID = UUID(),
        label: String,
        iconName: String = "tag.fill",
        companyID: UInt16 = DecodedManufacturerSignature.appleCompanyID,
        payloadType: UInt8? = DecodedManufacturerSignature.findMyOfflineFindingType,
        payloadLength: Int? = nil,
        lastPayloadFingerprintHex: String? = nil,
        serviceUUIDs: [String] = [DecodedManufacturerSignature.findMyServiceUUID],
        calibratedTxPowerAt1m: Double = -59.0,
        activeSessionPeripheralID: UUID? = nil,
        lastSeenTimestamp: TimeInterval? = nil,
        targetCoordinate: GeoCoordinate? = nil,
        enrolledAt: Date = Date()
    ) {
        self.id = id
        self.label = label
        self.iconName = iconName
        self.companyID = companyID
        self.payloadType = payloadType
        self.payloadLength = payloadLength
        self.lastPayloadFingerprintHex = lastPayloadFingerprintHex
        self.serviceUUIDs = serviceUUIDs.map { $0.uppercased() }
        self.calibratedTxPowerAt1m = calibratedTxPowerAt1m
        self.activeSessionPeripheralID = activeSessionPeripheralID
        self.lastSeenTimestamp = lastSeenTimestamp
        self.targetCoordinate = targetCoordinate
        self.enrolledAt = enrolledAt
    }

    public static func ugreenFineTrackDefault(label: String = "UGREEN FineTrack") -> TrackerFingerprint {
        TrackerFingerprint(
            label: label,
            iconName: "tag.fill",
            companyID: DecodedManufacturerSignature.appleCompanyID,
            payloadType: DecodedManufacturerSignature.findMyOfflineFindingType,
            payloadLength: nil,
            serviceUUIDs: [DecodedManufacturerSignature.findMyServiceUUID],
            calibratedTxPowerAt1m: -59.0
        )
    }

    public func matchesSignature(of packet: BLEAdvertisementPacket) -> Bool {
        if let decoded = BLEManufacturerParser.decode(packet.manufacturerData) {
            guard decoded.companyID == companyID else { return false }
            if let expectedType = payloadType, let actualType = decoded.payloadType, expectedType != actualType {
                return false
            }
            if let expectedLength = payloadLength, let actualLength = decoded.payloadLength, expectedLength != actualLength {
                return false
            }
            return true
        }
        if !serviceUUIDs.isEmpty {
            return !Set(serviceUUIDs).isDisjoint(with: Set(packet.serviceUUIDs))
        }
        return false
    }
}

/// Manages a persistent multi-tracker catalog and the user's currently selected tracker.
public struct TrackerCatalog: Codable, Sendable, Equatable {
    public private(set) var trackers: [TrackerFingerprint]
    public var selectedTrackerID: UUID?

    public init(trackers: [TrackerFingerprint] = [], selectedTrackerID: UUID? = nil) {
        self.trackers = trackers
        if let selectedTrackerID, trackers.contains(where: { $0.id == selectedTrackerID }) {
            self.selectedTrackerID = selectedTrackerID
        } else {
            self.selectedTrackerID = trackers.first?.id
        }
    }

    public var selectedTracker: TrackerFingerprint? {
        guard let selectedTrackerID else { return trackers.first }
        return trackers.first(where: { $0.id == selectedTrackerID }) ?? trackers.first
    }

    public mutating func addOrUpdate(_ tracker: TrackerFingerprint, selectImmediately: Bool = true) {
        if let index = trackers.firstIndex(where: { $0.id == tracker.id }) {
            trackers[index] = tracker
        } else {
            trackers.append(tracker)
        }
        if selectImmediately || selectedTrackerID == nil {
            selectedTrackerID = tracker.id
        }
    }

    public mutating func select(trackerID: UUID) {
        guard trackers.contains(where: { $0.id == trackerID }) else { return }
        selectedTrackerID = trackerID
    }

    public mutating func remove(trackerID: UUID) {
        trackers.removeAll { $0.id == trackerID }
        if selectedTrackerID == trackerID {
            selectedTrackerID = trackers.first?.id
        }
    }

    public mutating func rename(trackerID: UUID, newLabel: String, newIconName: String? = nil) {
        guard let idx = trackers.firstIndex(where: { $0.id == trackerID }) else { return }
        let trimmed = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            trackers[idx].label = trimmed
        }
        if let newIconName, !newIconName.isEmpty {
            trackers[idx].iconName = newIconName
        }
    }

    public mutating func setTargetCoordinate(_ coordinate: GeoCoordinate?, for trackerID: UUID) {
        guard let idx = trackers.firstIndex(where: { $0.id == trackerID }) else { return }
        trackers[idx].targetCoordinate = coordinate
    }

    /// Returns active BLE peripheral UUIDs belonging to all OTHER paired trackers so they don't collide.
    public func excludedPeripheralIDs(except trackerID: UUID? = nil) -> Set<UUID> {
        var ids = Set<UUID>()
        for item in trackers where item.id != trackerID {
            if let periph = item.activeSessionPeripheralID {
                ids.insert(periph)
            }
        }
        return ids
    }
}

public enum ProximityEnrollmentStatus: Sendable, Equatable {
    case waitingForCloseProximity(strongestRSSI: Double?)
    case collecting(candidateID: UUID, sampleCount: Int, requiredCount: Int, averageRSSI: Double)
    case ambiguousMultipleStrongEmitters
    case alreadyPaired(peripheralID: UUID)
    case enrolled(TrackerFingerprint)
}

/// Enrolls a tracker placed within < 10 cm of the phone (> -45 dBm, >= 5 samples in 2.5s, >= 10 dBm isolation).
public struct ProximityEnrollmentEvaluator: Sendable {
    public let minimumProximityRSSI: Double
    public let requiredSampleCount: Int
    public let windowDurationSeconds: TimeInterval
    public let isolationMarginDBm: Double
    public let excludedPeripheralIDs: Set<UUID>

    private var recentPackets: [BLEAdvertisementPacket] = []

    public init(
        minimumProximityRSSI: Double = -45.0,
        requiredSampleCount: Int = 5,
        windowDurationSeconds: TimeInterval = 2.5,
        isolationMarginDBm: Double = 10.0,
        excludedPeripheralIDs: Set<UUID> = []
    ) {
        self.minimumProximityRSSI = minimumProximityRSSI
        self.requiredSampleCount = requiredSampleCount
        self.windowDurationSeconds = windowDurationSeconds
        self.isolationMarginDBm = isolationMarginDBm
        self.excludedPeripheralIDs = excludedPeripheralIDs
    }

    public mutating func reset() {
        recentPackets.removeAll(keepingCapacity: true)
    }

    public mutating func ingest(
        _ packet: BLEAdvertisementPacket,
        trackerLabel: String = "UGREEN FineTrack",
        iconName: String = "tag.fill"
    ) -> ProximityEnrollmentStatus {
        guard packet.isValidSignal else {
            return .waitingForCloseProximity(strongestRSSI: recentPackets.map(\.rssi).max())
        }

        recentPackets.append(packet)
        let cutoff = packet.timestamp - windowDurationSeconds
        recentPackets.removeAll { $0.timestamp < cutoff }

        var grouped: [UUID: [BLEAdvertisementPacket]] = [:]
        for item in recentPackets {
            grouped[item.peripheralID, default: []].append(item)
        }

        let averages: [(id: UUID, avgRSSI: Double, packets: [BLEAdvertisementPacket])] = grouped.map { id, list in
            let mean = list.reduce(0.0) { $0 + $1.rssi } / Double(list.count)
            return (id, mean, list)
        }.sorted { $0.avgRSSI > $1.avgRSSI }

        guard let leader = averages.first else {
            return .waitingForCloseProximity(strongestRSSI: nil)
        }

        guard leader.avgRSSI > minimumProximityRSSI else {
            return .waitingForCloseProximity(strongestRSSI: leader.avgRSSI)
        }

        // Prevent re-pairing an already registered tracker held against the phone
        if excludedPeripheralIDs.contains(leader.id) {
            return .alreadyPaired(peripheralID: leader.id)
        }

        if averages.count >= 2 {
            let runnerUp = averages[1]
            if (leader.avgRSSI - runnerUp.avgRSSI) < isolationMarginDBm {
                return .ambiguousMultipleStrongEmitters
            }
        }

        let closeSamples = leader.packets.filter { $0.rssi > minimumProximityRSSI }
        guard closeSamples.count >= requiredSampleCount else {
            return .collecting(
                candidateID: leader.id,
                sampleCount: closeSamples.count,
                requiredCount: requiredSampleCount,
                averageRSSI: leader.avgRSSI
            )
        }

        let representative = closeSamples.last ?? packet
        let decoded = BLEManufacturerParser.decode(representative.manufacturerData)
        let fingerprint = TrackerFingerprint(
            label: trackerLabel,
            iconName: iconName,
            companyID: decoded?.companyID ?? DecodedManufacturerSignature.appleCompanyID,
            payloadType: decoded?.payloadType,
            payloadLength: decoded?.payloadLength,
            lastPayloadFingerprintHex: decoded?.rotatingPayloadHex,
            serviceUUIDs: representative.serviceUUIDs,
            calibratedTxPowerAt1m: -59.0,
            activeSessionPeripheralID: leader.id,
            lastSeenTimestamp: packet.timestamp
        )
        return .enrolled(fingerprint)
    }
}

/// Tracks an enrolled Find My beacon across an active session, surviving BLE MAC / UUID rotations
/// while ignoring other paired trackers in the user's catalog.
public struct SessionTrackerMatcher: Sendable {
    public private(set) var fingerprint: TrackerFingerprint
    public private(set) var lastSmoothedRSSI: Double?
    public let excludedPeripheralIDs: Set<UUID>

    public let activeLockTimeoutSeconds: TimeInterval = 20.0
    public let rotationSilenceThresholdSeconds: TimeInterval = 4.0
    public let maxRotationRSSIJumpDBm: Double = 12.0

    private var hasReceivedPacketInCurrentRun: Bool = false

    public init(fingerprint: TrackerFingerprint, excludedPeripheralIDs: Set<UUID> = []) {
        self.fingerprint = fingerprint
        self.excludedPeripheralIDs = excludedPeripheralIDs
    }

    public mutating func accept(_ packet: BLEAdvertisementPacket) -> RSSISample? {
        guard packet.isValidSignal else { return nil }
        guard !excludedPeripheralIDs.contains(packet.peripheralID) else { return nil }

        let decoded = BLEManufacturerParser.decode(packet.manufacturerData)

        // 1. Direct match on bound peripheral UUID or identical Find My rolling key payload
        if let lockedID = fingerprint.activeSessionPeripheralID, packet.peripheralID == lockedID {
            if let hex = decoded?.rotatingPayloadHex {
                fingerprint.lastPayloadFingerprintHex = hex
            }
            recordAccepted(packet)
            return RSSISample(rssi: packet.rssi, timestamp: packet.timestamp)
        }

        if let savedHex = fingerprint.lastPayloadFingerprintHex,
           !savedHex.isEmpty,
           let incomingHex = decoded?.rotatingPayloadHex,
           savedHex == incomingHex {
            fingerprint.activeSessionPeripheralID = packet.peripheralID
            recordAccepted(packet)
            return RSSISample(rssi: packet.rssi, timestamp: packet.timestamp)
        }

        // 2. While the bound tracker was heard < 4.0s ago in this run, ignore all other emitters
        if hasReceivedPacketInCurrentRun,
           let lastSeen = fingerprint.lastSeenTimestamp,
           (packet.timestamp - lastSeen) <= rotationSilenceThresholdSeconds {
            return nil
        }

        // If we haven't heard anything yet in this run, still respect a recent pairing timestamp (< 4.0s)
        if !hasReceivedPacketInCurrentRun,
           let lastSeen = fingerprint.lastSeenTimestamp,
           packet.timestamp >= lastSeen,
           (packet.timestamp - lastSeen) <= rotationSilenceThresholdSeconds {
            return nil
        }

        // 3. Post-MAC-rotation handover (> 4.0s silence on previous UUID/payload)
        guard fingerprint.matchesSignature(of: packet) else {
            return nil
        }

        if hasReceivedPacketInCurrentRun,
           let previousRSSI = lastSmoothedRSSI,
           let lastSeen = fingerprint.lastSeenTimestamp,
           (packet.timestamp - lastSeen) <= activeLockTimeoutSeconds {
            guard abs(packet.rssi - previousRSSI) <= maxRotationRSSIJumpDBm else {
                return nil
            }
        }

        fingerprint.activeSessionPeripheralID = packet.peripheralID
        if let hex = decoded?.rotatingPayloadHex {
            fingerprint.lastPayloadFingerprintHex = hex
        }
        recordAccepted(packet)
        return RSSISample(rssi: packet.rssi, timestamp: packet.timestamp)
    }

    private mutating func recordAccepted(_ packet: BLEAdvertisementPacket) {
        hasReceivedPacketInCurrentRun = true
        fingerprint.lastSeenTimestamp = packet.timestamp
        if let current = lastSmoothedRSSI {
            lastSmoothedRSSI = current * 0.7 + packet.rssi * 0.3
        } else {
            lastSmoothedRSSI = packet.rssi
        }
    }
}
