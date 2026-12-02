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
        return DecodedManufacturerSignature(
            companyID: companyID,
            payloadType: typeByte,
            payloadLength: declaredLength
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
    public let companyID: UInt16
    public let payloadType: UInt8?
    public let payloadLength: Int?
    public let serviceUUIDs: [String]
    public let calibratedTxPowerAt1m: Double
    public var activeSessionPeripheralID: UUID?
    public var lastSeenTimestamp: TimeInterval?

    public init(
        id: UUID = UUID(),
        label: String,
        companyID: UInt16 = DecodedManufacturerSignature.appleCompanyID,
        payloadType: UInt8? = DecodedManufacturerSignature.findMyOfflineFindingType,
        payloadLength: Int? = nil,
        serviceUUIDs: [String] = [DecodedManufacturerSignature.findMyServiceUUID],
        calibratedTxPowerAt1m: Double = -59.0,
        activeSessionPeripheralID: UUID? = nil,
        lastSeenTimestamp: TimeInterval? = nil
    ) {
        self.id = id
        self.label = label
        self.companyID = companyID
        self.payloadType = payloadType
        self.payloadLength = payloadLength
        self.serviceUUIDs = serviceUUIDs.map { $0.uppercased() }
        self.calibratedTxPowerAt1m = calibratedTxPowerAt1m
        self.activeSessionPeripheralID = activeSessionPeripheralID
        self.lastSeenTimestamp = lastSeenTimestamp
    }

    public static func ugreenFineTrackDefault(label: String = "UGREEN FineTrack") -> TrackerFingerprint {
        TrackerFingerprint(
            label: label,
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

public enum ProximityEnrollmentStatus: Sendable, Equatable {
    case waitingForCloseProximity(strongestRSSI: Double?)
    case collecting(candidateID: UUID, sampleCount: Int, requiredCount: Int, averageRSSI: Double)
    case ambiguousMultipleStrongEmitters
    case enrolled(TrackerFingerprint)
}

/// Enrolls a tracker placed within < 10 cm of the phone (> -45 dBm, >= 5 samples in 2.5s, >= 10 dBm isolation).
public struct ProximityEnrollmentEvaluator: Sendable {
    public let minimumProximityRSSI: Double
    public let requiredSampleCount: Int
    public let windowDurationSeconds: TimeInterval
    public let isolationMarginDBm: Double

    private var recentPackets: [BLEAdvertisementPacket] = []

    public init(
        minimumProximityRSSI: Double = -45.0,
        requiredSampleCount: Int = 5,
        windowDurationSeconds: TimeInterval = 2.5,
        isolationMarginDBm: Double = 10.0
    ) {
        self.minimumProximityRSSI = minimumProximityRSSI
        self.requiredSampleCount = requiredSampleCount
        self.windowDurationSeconds = windowDurationSeconds
        self.isolationMarginDBm = isolationMarginDBm
    }

    public mutating func reset() {
        recentPackets.removeAll(keepingCapacity: true)
    }

    public mutating func ingest(
        _ packet: BLEAdvertisementPacket,
        trackerLabel: String = "UGREEN FineTrack"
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
            companyID: decoded?.companyID ?? DecodedManufacturerSignature.appleCompanyID,
            payloadType: decoded?.payloadType,
            payloadLength: decoded?.payloadLength,
            serviceUUIDs: representative.serviceUUIDs,
            calibratedTxPowerAt1m: -59.0,
            activeSessionPeripheralID: leader.id,
            lastSeenTimestamp: packet.timestamp
        )
        return .enrolled(fingerprint)
    }
}

/// Tracks an enrolled Find My beacon across an active session, surviving BLE MAC / UUID rotations.
public struct SessionTrackerMatcher: Sendable {
    public private(set) var fingerprint: TrackerFingerprint
    public private(set) var lastSmoothedRSSI: Double?

    public let activeLockTimeoutSeconds: TimeInterval = 20.0
    public let rotationSilenceThresholdSeconds: TimeInterval = 4.0
    public let maxRotationRSSIJumpDBm: Double = 12.0

    public init(fingerprint: TrackerFingerprint) {
        self.fingerprint = fingerprint
    }

    public mutating func accept(_ packet: BLEAdvertisementPacket) -> RSSISample? {
        guard packet.isValidSignal else { return nil }

        // 1. Primary session lock when the currently bound peripheral is actively advertising
        if let lockedID = fingerprint.activeSessionPeripheralID,
           let lastSeen = fingerprint.lastSeenTimestamp {
            let silence = packet.timestamp - lastSeen

            if packet.peripheralID == lockedID, silence <= activeLockTimeoutSeconds {
                recordAccepted(packet)
                return RSSISample(rssi: packet.rssi, timestamp: packet.timestamp)
            }

            // While primary peripheral spoke < 4.0s ago, ignore all other peripherals
            if silence <= rotationSilenceThresholdSeconds {
                return nil
            }
        }

        // 2. Initial bind or post-MAC-rotation handover (> 4.0s silence on previous UUID)
        guard fingerprint.matchesSignature(of: packet) else {
            return nil
        }

        if let previousRSSI = lastSmoothedRSSI,
           let lastSeen = fingerprint.lastSeenTimestamp,
           (packet.timestamp - lastSeen) <= activeLockTimeoutSeconds {
            guard abs(packet.rssi - previousRSSI) <= maxRotationRSSIJumpDBm else {
                return nil
            }
        }

        fingerprint.activeSessionPeripheralID = packet.peripheralID
        recordAccepted(packet)
        return RSSISample(rssi: packet.rssi, timestamp: packet.timestamp)
    }

    private mutating func recordAccepted(_ packet: BLEAdvertisementPacket) {
        fingerprint.lastSeenTimestamp = packet.timestamp
        if let current = lastSmoothedRSSI {
            lastSmoothedRSSI = current * 0.7 + packet.rssi * 0.3
        } else {
            lastSmoothedRSSI = packet.rssi
        }
    }
}
