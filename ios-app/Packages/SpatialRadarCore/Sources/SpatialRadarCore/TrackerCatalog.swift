import Foundation

// MARK: - Enrolled Tracker Fingerprint

public struct TrackerFingerprint: Codable, Sendable, Equatable, Identifiable {
    public static let defaultIconName = "tag.fill"

    public let id: UUID
    public var label: String
    public var iconName: String
    public let companyID: UInt16
    public let payloadType: UInt8?
    public let payloadLength: Int?
    public var lastPayloadFingerprintHex: String?
    public let serviceUUIDs: [String]
    public let calibratedTxPowerAt1m: Double
    public var enrolledRSSIAtPairing: Double?
    public var activeSessionPeripheralID: UUID?
    public var lastSeenTimestamp: TimeInterval?
    public var targetCoordinate: GeoCoordinate?
    public let enrolledAt: Date

    public init(
        id: UUID = UUID(),
        label: String,
        iconName: String = Self.defaultIconName,
        companyID: UInt16 = DecodedManufacturerSignature.appleCompanyID,
        payloadType: UInt8? = DecodedManufacturerSignature.findMyOfflineFindingType,
        payloadLength: Int? = nil,
        lastPayloadFingerprintHex: String? = nil,
        serviceUUIDs: [String] = [DecodedManufacturerSignature.findMyServiceUUID],
        calibratedTxPowerAt1m: Double = LogDistanceRadioModel.defaultTxPowerAt1m,
        enrolledRSSIAtPairing: Double? = nil,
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
        self.enrolledRSSIAtPairing = enrolledRSSIAtPairing
        self.activeSessionPeripheralID = activeSessionPeripheralID
        self.lastSeenTimestamp = lastSeenTimestamp
        self.targetCoordinate = targetCoordinate
        self.enrolledAt = enrolledAt
    }

    /// Human-readable short Bluetooth identifier (e.g. `#A4F2-9C1E`) to distinguish multiple trackers.
    public var shortHardwareID: String {
        BLEManufacturerParser.formatShortHardwareID(activeSessionPeripheralID ?? id)
    }

    public var companyIDHexString: String {
        String(format: "0x%04X", companyID)
    }

    public var payloadTypeHexString: String {
        guard let payloadType else { return "—" }
        return String(format: "0x%02X", payloadType)
    }

    public static func ugreenFineTrackDefault(label: String = "UGREEN FineTrack") -> TrackerFingerprint {
        TrackerFingerprint(
            label: label,
            iconName: defaultIconName,
            companyID: DecodedManufacturerSignature.appleCompanyID,
            payloadType: DecodedManufacturerSignature.findMyOfflineFindingType,
            payloadLength: nil,
            serviceUUIDs: [DecodedManufacturerSignature.findMyServiceUUID],
            calibratedTxPowerAt1m: LogDistanceRadioModel.defaultTxPowerAt1m
        )
    }

    public func matchesSignature(of packet: BLEAdvertisementPacket) -> Bool {
        if let decoded = BLEManufacturerParser.decode(packet.manufacturerData) {
            return matchesManufacturerSignature(decoded)
        }
        guard !serviceUUIDs.isEmpty else { return false }
        return !Set(serviceUUIDs).isDisjoint(with: Set(packet.serviceUUIDs))
    }

    private func matchesManufacturerSignature(_ decoded: DecodedManufacturerSignature) -> Bool {
        guard decoded.companyID == companyID else { return false }
        if let expectedType = payloadType,
           let actualType = decoded.payloadType,
           expectedType != actualType {
            return false
        }
        if let expectedLength = payloadLength,
           let actualLength = decoded.payloadLength,
           expectedLength != actualLength {
            return false
        }
        return true
    }
}

// MARK: - Multi-Tracker Catalog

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
        guard let index = trackers.firstIndex(where: { $0.id == trackerID }) else { return }

        let trimmedLabel = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLabel.isEmpty {
            trackers[index].label = trimmedLabel
        }
        if let newIconName, !newIconName.isEmpty {
            trackers[index].iconName = newIconName
        }
    }

    public mutating func setTargetCoordinate(_ coordinate: GeoCoordinate?, for trackerID: UUID) {
        guard let index = trackers.firstIndex(where: { $0.id == trackerID }) else { return }
        trackers[index].targetCoordinate = coordinate
    }

    /// Returns active BLE peripheral UUIDs belonging to all other paired trackers so their signals are ignored.
    public func excludedPeripheralIDs(except trackerID: UUID? = nil) -> Set<UUID> {
        Set(
            trackers
                .lazy
                .filter { $0.id != trackerID }
                .compactMap(\.activeSessionPeripheralID)
        )
    }

    /// Returns Find My rotating payload hex signatures belonging to already paired trackers.
    public func excludedPayloadHexes(except trackerID: UUID? = nil) -> Set<String> {
        Set(
            trackers
                .lazy
                .filter { $0.id != trackerID }
                .compactMap(\.lastPayloadFingerprintHex)
                .filter { !$0.isEmpty }
        )
    }
}
