import CoreBluetooth
import Foundation
import SpatialRadarCore

public struct TrackedBLESample: Sendable, Equatable {
    public let sample: RSSISample
    public let updatedFingerprint: TrackerFingerprint
}

/// Hardware BLE scanner running on a dedicated serial queue and publishing `AsyncStream` events.
public final class BLETrackerScanner: NSObject, @unchecked Sendable {
    private enum Constants {
        static let queueLabel = "com.kiwi.tracker.ble.scanner"
        static let sampleBufferLimit = 32
        static let enrollmentBufferLimit = 16
        static let enrollmentMinimumProximityRSSI: Double = -42.0
        static let enrollmentStrictCutoffRSSI: Double = -50.0
        static let enrollmentRequiredSamples = 5
        static let enrollmentWindowSeconds: TimeInterval = 3.0
        static let enrollmentIsolationMarginDBm: Double = 10.0
    }

    private let bleQueue = DispatchQueue(label: Constants.queueLabel, qos: .userInitiated)
    private var centralManager: CBCentralManager?

    private var sessionMatcher: SessionTrackerMatcher?
    private var sampleContinuation: AsyncStream<TrackedBLESample>.Continuation?

    private var enrollmentEvaluator: ProximityEnrollmentEvaluator?
    private var enrollmentLabel: String = "UGREEN FineTrack"
    private var enrollmentIconName: String = TrackerFingerprint.defaultIconName
    private var enrollmentContinuation: AsyncStream<ProximityEnrollmentStatus>.Continuation?

    public override init() {
        super.init()
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.centralManager = CBCentralManager(delegate: self, queue: self.bleQueue)
        }
    }

    // MARK: - Public Async Streams

    /// Streams filtered `RSSISample` values for the selected tracker while ignoring other paired trackers.
    public func sampleStream(
        matching fingerprint: TrackerFingerprint,
        excludedPeripheralIDs: Set<UUID> = [],
        excludedPayloadHexes: Set<String> = []
    ) -> AsyncStream<TrackedBLESample> {
        AsyncStream(bufferingPolicy: .bufferingNewest(Constants.sampleBufferLimit)) { continuation in
            bleQueue.async { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                self.finishEnrollmentSession()
                self.finishSampleSession()

                self.sessionMatcher = SessionTrackerMatcher(
                    fingerprint: fingerprint,
                    excludedPeripheralIDs: excludedPeripheralIDs,
                    excludedPayloadHexes: excludedPayloadHexes
                )
                self.sampleContinuation = continuation
                self.startScanningIfPoweredOn()
            }

            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.bleQueue.async {
                    self.sampleContinuation = nil
                    self.sessionMatcher = nil
                    self.stopScanningIfIdle()
                }
            }
        }
    }

    /// Streams reduced-sensitivity close-contact pairing progress (`> -42 dBm`, ambient `< -50 dBm` ignored).
    public func enrollmentStream(
        trackerLabel: String,
        iconName: String,
        excludedPeripheralIDs: Set<UUID> = [],
        excludedPayloadHexes: Set<String> = []
    ) -> AsyncStream<ProximityEnrollmentStatus> {
        AsyncStream(bufferingPolicy: .bufferingNewest(Constants.enrollmentBufferLimit)) { continuation in
            bleQueue.async { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                self.finishSampleSession()
                self.finishEnrollmentSession()

                self.enrollmentLabel = trackerLabel
                self.enrollmentIconName = iconName
                self.enrollmentEvaluator = ProximityEnrollmentEvaluator(
                    minimumProximityRSSI: Constants.enrollmentMinimumProximityRSSI,
                    strictDetectionCutoffRSSI: Constants.enrollmentStrictCutoffRSSI,
                    requiredSampleCount: Constants.enrollmentRequiredSamples,
                    windowDurationSeconds: Constants.enrollmentWindowSeconds,
                    isolationMarginDBm: Constants.enrollmentIsolationMarginDBm,
                    excludedPeripheralIDs: excludedPeripheralIDs,
                    excludedPayloadHexes: excludedPayloadHexes
                )
                self.enrollmentContinuation = continuation
                self.startScanningIfPoweredOn()
            }

            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.bleQueue.async {
                    self.enrollmentContinuation = nil
                    self.enrollmentEvaluator = nil
                    self.stopScanningIfIdle()
                }
            }
        }
    }

    public func stopAll() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.finishSampleSession()
            self.finishEnrollmentSession()
            self.centralManager?.stopScan()
        }
    }

    // MARK: - Queue-Isolated Lifecycle Helpers

    private var hasActiveStream: Bool {
        sampleContinuation != nil || enrollmentContinuation != nil
    }

    private func finishSampleSession() {
        sampleContinuation?.finish()
        sampleContinuation = nil
        sessionMatcher = nil
    }

    private func finishEnrollmentSession() {
        enrollmentContinuation?.finish()
        enrollmentContinuation = nil
        enrollmentEvaluator = nil
    }

    private func startScanningIfPoweredOn() {
        guard let centralManager, centralManager.state == .poweredOn else { return }
        centralManager.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    private func stopScanningIfIdle() {
        guard !hasActiveStream else { return }
        centralManager?.stopScan()
    }
}

// MARK: - CBCentralManagerDelegate

extension BLETrackerScanner: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn where hasActiveStream:
            startScanningIfPoweredOn()
        default:
            central.stopScan()
        }
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let packet = Self.makePacket(
            from: peripheral,
            advertisementData: advertisementData,
            rssi: RSSI.doubleValue,
            timestamp: ProcessInfo.processInfo.systemUptime
        )

        if enrollmentEvaluator != nil, enrollmentContinuation != nil {
            processEnrollmentPacket(packet)
        } else if sessionMatcher != nil, sampleContinuation != nil {
            processTrackingPacket(packet)
        }
    }

    private static func makePacket(
        from peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi: Double,
        timestamp: TimeInterval
    ) -> BLEAdvertisementPacket {
        let manufacturerData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let serviceUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map(\.uuidString) ?? []
        let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name

        return BLEAdvertisementPacket(
            peripheralID: peripheral.identifier,
            localName: localName,
            manufacturerData: manufacturerData,
            serviceUUIDs: serviceUUIDs,
            rssi: rssi,
            timestamp: timestamp
        )
    }

    private func processEnrollmentPacket(_ packet: BLEAdvertisementPacket) {
        guard var evaluator = enrollmentEvaluator, let continuation = enrollmentContinuation else { return }
        let status = evaluator.ingest(
            packet,
            trackerLabel: enrollmentLabel,
            iconName: enrollmentIconName
        )
        enrollmentEvaluator = evaluator
        continuation.yield(status)

        if case .enrolled = status {
            finishEnrollmentSession()
            stopScanningIfIdle()
        }
    }

    private func processTrackingPacket(_ packet: BLEAdvertisementPacket) {
        guard var matcher = sessionMatcher, let continuation = sampleContinuation else { return }
        let matchedSample = matcher.accept(packet)
        sessionMatcher = matcher

        guard let matchedSample else { return }
        continuation.yield(
            TrackedBLESample(
                sample: matchedSample,
                updatedFingerprint: matcher.fingerprint
            )
        )
    }
}
