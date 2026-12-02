import CoreBluetooth
import Foundation
import SpatialRadarCore

/// Hardware BLE scanner running on a dedicated serial queue and publishing `AsyncStream` events.
public final class BLETrackerScanner: NSObject, @unchecked Sendable {
    private let bleQueue = DispatchQueue(label: "com.kiwi.tracker.ble.scanner", qos: .userInitiated)
    private var centralManager: CBCentralManager?

    private var sessionMatcher: SessionTrackerMatcher?
    private var sampleContinuation: AsyncStream<RSSISample>.Continuation?

    private var enrollmentEvaluator: ProximityEnrollmentEvaluator?
    private var enrollmentLabel: String = "UGREEN FineTrack"
    private var enrollmentContinuation: AsyncStream<ProximityEnrollmentStatus>.Continuation?

    public override init() {
        super.init()
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.centralManager = CBCentralManager(delegate: self, queue: self.bleQueue)
        }
    }

    /// Streams filtered `RSSISample` values for the enrolled tracker, surviving BLE MAC address rotations.
    public func sampleStream(matching fingerprint: TrackerFingerprint) -> AsyncStream<RSSISample> {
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
                self.sessionMatcher = SessionTrackerMatcher(fingerprint: fingerprint)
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

    /// Streams immediate-proximity calibration progress (> -45 dBm, >= 5 samples, >= 10 dBm isolation).
    public func enrollmentStream(trackerLabel: String) -> AsyncStream<ProximityEnrollmentStatus> {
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
                self.enrollmentEvaluator = ProximityEnrollmentEvaluator()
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
            let status = evaluator.ingest(packet, trackerLabel: enrollmentLabel)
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
                continuation.yield(sample)
            }
        }
    }
}
