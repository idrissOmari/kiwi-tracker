import CoreBluetooth
import Foundation
import SpatialRadarCore

public struct TrackedBLESample: Sendable, Equatable {
    public let sample: RSSISample
    public let updatedFingerprint: TrackerFingerprint
}

/// Hardware BLE scanner running on a dedicated serial queue and publishing `AsyncStream` events.
public final class BLETrackerScanner: NSObject, @unchecked Sendable {
    private let bleQueue = DispatchQueue(label: "com.kiwi.tracker.ble.scanner", qos: .userInitiated)
    private var centralManager: CBCentralManager?

    private var sessionMatcher: SessionTrackerMatcher?
    private var sampleContinuation: AsyncStream<TrackedBLESample>.Continuation?

    private var enrollmentEvaluator: ProximityEnrollmentEvaluator?
    private var enrollmentLabel: String = "UGREEN FineTrack"
    private var enrollmentIconName: String = "tag.fill"
    private var enrollmentContinuation: AsyncStream<ProximityEnrollmentStatus>.Continuation?

    public override init() {
        super.init()
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.centralManager = CBCentralManager(delegate: self, queue: self.bleQueue)
        }
    }

    /// Streams filtered `RSSISample` values for the selected tracker while ignoring other paired trackers.
    public func sampleStream(
        matching fingerprint: TrackerFingerprint,
        excludedPeripheralIDs: Set<UUID> = []
    ) -> AsyncStream<TrackedBLESample> {
        AsyncStream(bufferingPolicy: .bufferingNewest(32)) { continuation in
            bleQueue.async { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                self.enrollmentContinuation?.finish()
                self.enrollmentContinuation = nil
                self.enrollmentEvaluator = nil

                self.sampleContinuation?.finish()
                self.sessionMatcher = SessionTrackerMatcher(
                    fingerprint: fingerprint,
                    excludedPeripheralIDs: excludedPeripheralIDs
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

    /// Streams immediate-proximity pairing progress (> -48 dBm on real iPhone cases, >= 5 samples, >= 10 dBm isolation).
    public func enrollmentStream(
        trackerLabel: String,
        iconName: String,
        excludedPeripheralIDs: Set<UUID> = []
    ) -> AsyncStream<ProximityEnrollmentStatus> {
        AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            bleQueue.async { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                self.sampleContinuation?.finish()
                self.sampleContinuation = nil
                self.sessionMatcher = nil

                self.enrollmentContinuation?.finish()
                self.enrollmentLabel = trackerLabel
                self.enrollmentIconName = iconName
                self.enrollmentEvaluator = ProximityEnrollmentEvaluator(
                    minimumProximityRSSI: -48.0,
                    requiredSampleCount: 5,
                    windowDurationSeconds: 2.5,
                    isolationMarginDBm: 10.0,
                    excludedPeripheralIDs: excludedPeripheralIDs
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
            self.sampleContinuation?.finish()
            self.sampleContinuation = nil
            self.sessionMatcher = nil
            self.enrollmentContinuation?.finish()
            self.enrollmentContinuation = nil
            self.enrollmentEvaluator = nil
            self.centralManager?.stopScan()
        }
    }

    private func startScanningIfPoweredOn() {
        guard let central = centralManager, central.state == .poweredOn else { return }
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    private func stopScanningIfIdle() {
        if sampleContinuation == nil && enrollmentContinuation == nil {
            centralManager?.stopScan()
        }
    }
}

extension BLETrackerScanner: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if sampleContinuation != nil || enrollmentContinuation != nil {
                central.scanForPeripherals(
                    withServices: nil,
                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
                )
            }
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
        let rawRSSI = RSSI.doubleValue
        let now = ProcessInfo.processInfo.systemUptime

        let manufacturerData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let serviceUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map(\.uuidString) ?? []
        let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name

        let packet = BLEAdvertisementPacket(
            peripheralID: peripheral.identifier,
            localName: localName,
            manufacturerData: manufacturerData,
            serviceUUIDs: serviceUUIDs,
            rssi: rawRSSI,
            timestamp: now
        )

        if var evaluator = enrollmentEvaluator, let continuation = enrollmentContinuation {
            let status = evaluator.ingest(
                packet,
                trackerLabel: enrollmentLabel,
                iconName: enrollmentIconName
            )
            enrollmentEvaluator = evaluator
            continuation.yield(status)
            if case .enrolled = status {
                continuation.finish()
                enrollmentContinuation = nil
                enrollmentEvaluator = nil
                stopScanningIfIdle()
            }
            return
        }

        if var matcher = sessionMatcher, let continuation = sampleContinuation {
            let sample = matcher.accept(packet)
            sessionMatcher = matcher
            if let sample {
                continuation.yield(
                    TrackedBLESample(
                        sample: sample,
                        updatedFingerprint: matcher.fingerprint
                    )
                )
            }
        }
    }
}
