import Foundation

// MARK: - Post-Pairing Signal Match Classification

public enum TrackerSignalMatchKind: String, Sendable, Equatable, Codable {
    /// Exact match on the `CBPeripheral.identifier` bound during physical pairing.
    case exactPeripheralUUID
    /// Exact match on the >= 4-byte Find My cryptographic rotating payload hex.
    case exactPayloadSignature
    /// Unbound nearby tracker candidate (emitted ONLY when diagnostic mode is explicitly toggled on).
    case nearbyDiagnosticCandidate

    public var isConfirmedPairedTracker: Bool {
        switch self {
        case .exactPeripheralUUID, .exactPayloadSignature:
            return true
        case .nearbyDiagnosticCandidate:
            return false
        }
    }

    public var badgeTitle: String {
        switch self {
        case .exactPeripheralUUID:
            return "UUID exact d'appairage"
        case .exactPayloadSignature:
            return "Clé Payload Find My identique"
        case .nearbyDiagnosticCandidate:
            return "Diagnostic : autre émetteur proche"
        }
    }
}

// MARK: - Post-Pairing Received BLE Event

public struct TrackerSignalEvent: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let sequenceNumber: Int
    public let receivedAt: Date
    public let uptimeTimestamp: TimeInterval
    public let deltaSincePreviousSeconds: TimeInterval?
    public let peripheralID: UUID
    public let shortID: String
    public let matchKind: TrackerSignalMatchKind
    public let rawRSSI: Double
    public let smoothedRSSI: Double
    public let proximityZoneLabel: String
    public let frameDescription: String
    public let companyIDHex: String?
    public let payloadTypeHex: String?
    public let payloadLength: Int?
    public let rotatingPayloadHex: String?
    public let rawManufacturerHex: String?
    public let serviceUUIDs: [String]
    public let serviceDataHex: [String: String]
    public let localName: String?
    public let isConnectable: Bool?
    public let txPowerLevel: Int?
    public let inspectedFrame: InspectedBLEFrame

    public init(
        id: UUID = UUID(),
        sequenceNumber: Int,
        receivedAt: Date,
        uptimeTimestamp: TimeInterval,
        deltaSincePreviousSeconds: TimeInterval?,
        peripheralID: UUID,
        matchKind: TrackerSignalMatchKind,
        rawRSSI: Double,
        smoothedRSSI: Double,
        frameDescription: String,
        decoded: DecodedManufacturerSignature?,
        rawManufacturerHex: String?,
        serviceUUIDs: [String],
        serviceDataHex: [String: String],
        localName: String?,
        isConnectable: Bool?,
        txPowerLevel: Int?,
        inspectedFrame: InspectedBLEFrame
    ) {
        self.id = id
        self.sequenceNumber = sequenceNumber
        self.receivedAt = receivedAt
        self.uptimeTimestamp = uptimeTimestamp
        self.deltaSincePreviousSeconds = deltaSincePreviousSeconds
        self.peripheralID = peripheralID
        self.shortID = BLEManufacturerParser.formatShortHardwareID(peripheralID)
        self.matchKind = matchKind
        self.rawRSSI = rawRSSI
        self.smoothedRSSI = smoothedRSSI
        self.proximityZoneLabel = Self.describeProximityZone(smoothedRSSI: smoothedRSSI)
        self.frameDescription = frameDescription
        self.companyIDHex = decoded.map { String(format: "0x%04X", $0.companyID) }
        self.payloadTypeHex = decoded?.payloadType.map { String(format: "0x%02X", $0) }
        self.payloadLength = decoded?.payloadLength
        self.rotatingPayloadHex = decoded?.rotatingPayloadHex
        self.rawManufacturerHex = rawManufacturerHex
        self.serviceUUIDs = serviceUUIDs
        self.serviceDataHex = serviceDataHex
        self.localName = localName
        self.isConnectable = isConnectable
        self.txPowerLevel = txPowerLevel
        self.inspectedFrame = inspectedFrame
    }

    public static func describeProximityZone(smoothedRSSI: Double) -> String {
        if smoothedRSSI > -45.0 {
            return "Contact immédiat (< 10 cm)"
        } else if smoothedRSSI > -58.0 {
            return "Très proche (< 1 m)"
        } else if smoothedRSSI > -72.0 {
            return "Proche (1 à 3 m)"
        } else if smoothedRSSI > -85.0 {
            return "Distance moyenne (3 à 8 m)"
        } else {
            return "Éloigné / Signal faible (> 8 m)"
        }
    }
}

// MARK: - Live Signal Session Telemetry Snapshot

public struct TrackerSignalSessionStats: Sendable, Equatable {
    public var matchedEventCount: Int = 0
    public var latestRawRSSI: Double?
    public var latestSmoothedRSSI: Double?
    public var minRSSI: Double?
    public var maxRSSI: Double?
    public var lastMatchedUptime: TimeInterval?
    public var lastMatchedDate: Date?
    public var latestIntervalSeconds: TimeInterval?
    public var averageIntervalSeconds: TimeInterval?

    public var totalAmbientValidPacketsSeen: Int = 0
    public var filteredAppleContinuityPackets: Int = 0
    public var ignoredOtherPairedTrackerPackets: Int = 0

    public init() {}

    public var currentProximityZoneLabel: String? {
        latestSmoothedRSSI.map(TrackerSignalEvent.describeProximityZone(smoothedRSSI:))
    }
}

// MARK: - Pure Domain Post-Pairing Signal Monitor

/// Monitors live BLE advertisement events for a paired tracker with strict identity matching
/// (zero silent UUID hijacking) and optional diagnostic visibility into nearby candidates.
public struct TrackerSignalSessionMonitor: Sendable {
    public private(set) var fingerprint: TrackerFingerprint
    public let excludedPeripheralIDs: Set<UUID>
    public let excludedPayloadHexes: Set<String>
    public var includeNearbyDiagnosticCandidates: Bool
    public let diagnosticCandidateCutoffRSSI: Double

    public private(set) var stats = TrackerSignalSessionStats()

    private var kalman = KalmanFilter1D(baseProcessNoise: 0.25, measurementNoise: 5.0)
    private var cumulativeIntervalsSeconds: TimeInterval = 0
    private var intervalCount: Int = 0
    private var diagnosticSequenceCounter: Int = 0

    public init(
        fingerprint: TrackerFingerprint,
        excludedPeripheralIDs: Set<UUID> = [],
        excludedPayloadHexes: Set<String> = [],
        includeNearbyDiagnosticCandidates: Bool = false,
        diagnosticCandidateCutoffRSSI: Double = -75.0
    ) {
        self.fingerprint = fingerprint
        self.excludedPeripheralIDs = excludedPeripheralIDs
        self.excludedPayloadHexes = excludedPayloadHexes
        self.includeNearbyDiagnosticCandidates = includeNearbyDiagnosticCandidates
        self.diagnosticCandidateCutoffRSSI = diagnosticCandidateCutoffRSSI
    }

    public mutating func resetCounters() {
        stats = TrackerSignalSessionStats()
        kalman = KalmanFilter1D(baseProcessNoise: 0.25, measurementNoise: 5.0)
        cumulativeIntervalsSeconds = 0
        intervalCount = 0
        diagnosticSequenceCounter = 0
    }

    public mutating func ingest(
        _ packet: BLEAdvertisementPacket,
        receivedAt: Date = Date()
    ) -> TrackerSignalEvent? {
        guard packet.isValidSignal else {
            return nil
        }

        stats.totalAmbientValidPacketsSeen += 1
        let decoded = BLEManufacturerParser.decode(packet.manufacturerData)

        // 1. Always check exact paired-tracker match FIRST (even if an older profile was saved before filtering)
        if let strictMatch = classifyStrictMatch(packet: packet, decoded: decoded) {
            return recordConfirmedMatch(
                packet: packet,
                decoded: decoded,
                matchKind: strictMatch,
                receivedAt: receivedAt
            )
        }

        // 2. Count & drop known non-tracker peripherals (WHOOP, watches, headphones, Mac/iPhone Continuity)
        if BLEManufacturerParser.isKnownNonTrackerDevice(packet) {
            stats.filteredAppleContinuityPackets += 1
            return nil
        }

        // 3. Count & drop packets belonging to the user's OTHER already-paired trackers
        if isOtherPairedTracker(packet: packet, decoded: decoded) {
            stats.ignoredOtherPairedTrackerPackets += 1
            return nil
        }

        // 4. Optional diagnostic mode: surface nearby candidate frames without altering paired tracker stats
        guard includeNearbyDiagnosticCandidates,
              packet.rssi >= diagnosticCandidateCutoffRSSI else {
            return nil
        }

        diagnosticSequenceCounter += 1
        return TrackerSignalEvent(
            sequenceNumber: diagnosticSequenceCounter,
            receivedAt: receivedAt,
            uptimeTimestamp: packet.timestamp,
            deltaSincePreviousSeconds: nil,
            peripheralID: packet.peripheralID,
            matchKind: .nearbyDiagnosticCandidate,
            rawRSSI: packet.rssi,
            smoothedRSSI: packet.rssi,
            frameDescription: BLEManufacturerParser.describeFrame(packet),
            decoded: decoded,
            rawManufacturerHex: packet.rawManufacturerHex,
            serviceUUIDs: packet.serviceUUIDs,
            serviceDataHex: packet.serviceDataHex,
            localName: packet.localName,
            isConnectable: packet.isConnectable,
            txPowerLevel: packet.txPowerLevel,
            inspectedFrame: BLEFrameInspector.inspect(packet)
        )
    }

    // MARK: - Private Helpers

    private func classifyStrictMatch(
        packet: BLEAdvertisementPacket,
        decoded: DecodedManufacturerSignature?
    ) -> TrackerSignalMatchKind? {
        if let boundUUID = fingerprint.activeSessionPeripheralID,
           packet.peripheralID == boundUUID {
            return .exactPeripheralUUID
        }

        if let savedHex = fingerprint.lastPayloadFingerprintHex,
           BLEManufacturerParser.isUniquePayloadFingerprintHex(savedHex),
           savedHex == decoded?.rotatingPayloadHex {
            return .exactPayloadSignature
        }

        return nil
    }

    private func isOtherPairedTracker(
        packet: BLEAdvertisementPacket,
        decoded: DecodedManufacturerSignature?
    ) -> Bool {
        if excludedPeripheralIDs.contains(packet.peripheralID) {
            return true
        }
        if let incomingHex = decoded?.rotatingPayloadHex,
           BLEManufacturerParser.isUniquePayloadFingerprintHex(incomingHex),
           excludedPayloadHexes.contains(incomingHex) {
            return true
        }
        return false
    }

    private mutating func recordConfirmedMatch(
        packet: BLEAdvertisementPacket,
        decoded: DecodedManufacturerSignature?,
        matchKind: TrackerSignalMatchKind,
        receivedAt: Date
    ) -> TrackerSignalEvent {
        stats.matchedEventCount += 1

        let delta: TimeInterval?
        if let previousUptime = stats.lastMatchedUptime, packet.timestamp >= previousUptime {
            let dt = packet.timestamp - previousUptime
            delta = dt
            stats.latestIntervalSeconds = dt
            cumulativeIntervalsSeconds += dt
            intervalCount += 1
            stats.averageIntervalSeconds = cumulativeIntervalsSeconds / Double(intervalCount)
        } else {
            delta = nil
        }

        let smoothed = kalman.update(measurement: packet.rssi, cameraStepMeters: 0)
        stats.latestRawRSSI = packet.rssi
        stats.latestSmoothedRSSI = smoothed
        stats.minRSSI = min(stats.minRSSI ?? packet.rssi, packet.rssi)
        stats.maxRSSI = max(stats.maxRSSI ?? packet.rssi, packet.rssi)
        stats.lastMatchedUptime = packet.timestamp
        stats.lastMatchedDate = receivedAt

        if let rotatingHex = decoded?.rotatingPayloadHex,
           BLEManufacturerParser.isUniquePayloadFingerprintHex(rotatingHex) {
            fingerprint.lastPayloadFingerprintHex = rotatingHex
        }
        fingerprint.lastSeenTimestamp = packet.timestamp

        return TrackerSignalEvent(
            sequenceNumber: stats.matchedEventCount,
            receivedAt: receivedAt,
            uptimeTimestamp: packet.timestamp,
            deltaSincePreviousSeconds: delta,
            peripheralID: packet.peripheralID,
            matchKind: matchKind,
            rawRSSI: packet.rssi,
            smoothedRSSI: smoothed,
            frameDescription: BLEManufacturerParser.describeFrame(packet),
            decoded: decoded,
            rawManufacturerHex: packet.rawManufacturerHex,
            serviceUUIDs: packet.serviceUUIDs,
            serviceDataHex: packet.serviceDataHex,
            localName: packet.localName,
            isConnectable: packet.isConnectable,
            txPowerLevel: packet.txPowerLevel,
            inspectedFrame: BLEFrameInspector.inspect(packet)
        )
    }
}
