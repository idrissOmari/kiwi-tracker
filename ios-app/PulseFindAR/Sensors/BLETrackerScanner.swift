import CoreBluetooth
import Foundation
import SpatialRadarCore

public struct TrackedBLESample: Sendable, Equatable {
    public let sample: RSSISample
    public let updatedFingerprint: TrackerFingerprint
}

public struct BLEHardwareDiagnostics: Sendable, Equatable {
    public var bluetoothStateLabel: String
    public var isBluetoothPoweredOn: Bool
    public var isScanningActive: Bool
    public var isKnownToCoreBluetoothCache: Bool
    public var systemConnectedPeripheralsSummary: [String]

    public init(
        bluetoothStateLabel: String = "Initialisation...",
        isBluetoothPoweredOn: Bool = false,
        isScanningActive: Bool = false,
        isKnownToCoreBluetoothCache: Bool = false,
        systemConnectedPeripheralsSummary: [String] = []
    ) {
        self.bluetoothStateLabel = bluetoothStateLabel
        self.isBluetoothPoweredOn = isBluetoothPoweredOn
        self.isScanningActive = isScanningActive
        self.isKnownToCoreBluetoothCache = isKnownToCoreBluetoothCache
        self.systemConnectedPeripheralsSummary = systemConnectedPeripheralsSummary
    }
}

public struct BLESignalMonitorUpdate: Sendable, Equatable {
    public let event: TrackerSignalEvent?
    public let stats: TrackerSignalSessionStats
    public let updatedFingerprint: TrackerFingerprint
    public let hardwareDiagnostics: BLEHardwareDiagnostics
}

public struct BLEEnrollmentUpdate: Sendable, Equatable {
    public let status: ProximityEnrollmentStatus
    public let snapshot: EnrollmentScanSnapshot
}

/// Hardware BLE scanner running on a dedicated serial queue and publishing `AsyncStream` events.
public final class BLETrackerScanner: NSObject, @unchecked Sendable {
    private enum Constants {
        static let queueLabel = "com.kiwi.tracker.ble.scanner"
        static let sampleBufferLimit = 32
        static let monitorBufferLimit = 64
        static let enrollmentBufferLimit = 24

        // Tuned for Apple Find My 2.0-second advertising intervals (CR2032 tags like UGREEN FineTrack)
        static let enrollmentMinimumProximityRSSI: Double = -50.0
        static let enrollmentStrictCutoffRSSI: Double = -75.0
        static let enrollmentRequiredSamples = 3
        static let enrollmentWindowSeconds: TimeInterval = 10.0
        static let enrollmentIsolationMarginDBm: Double = 8.0

        static let ambientStatsThrottleInterval: TimeInterval = 0.5
        static let connectedRSSIPollIntervalSeconds: TimeInterval = 1.0

        // Strictly tracker-specific GATT services (excludes 180F/180A which WHOOP & headphones expose)
        static let trackerConnectedServiceUUIDs = ["FD44", "FCB2", "1802", "FEAA"]
    }

    private let bleQueue = DispatchQueue(label: Constants.queueLabel, qos: .userInitiated)
    private var centralManager: CBCentralManager?

    private var sessionMatcher: SessionTrackerMatcher?
    private var sampleContinuation: AsyncStream<TrackedBLESample>.Continuation?

    private var signalMonitor: TrackerSignalSessionMonitor?
    private var monitorContinuation: AsyncStream<BLESignalMonitorUpdate>.Continuation?
    private var lastAmbientStatsYieldUptime: TimeInterval = 0

    private var enrollmentEvaluator: ProximityEnrollmentEvaluator?
    private var enrollmentLabel: String = "UGREEN FineTrack"
    private var enrollmentIconName: String = TrackerFingerprint.defaultIconName
    private var enrollmentContinuation: AsyncStream<BLEEnrollmentUpdate>.Continuation?

    private var connectedTrackerPeripherals: [UUID: CBPeripheral] = [:]
    private var connectedRSSITimer: DispatchSourceTimer?

    public override init() {
        super.init()
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.centralManager = CBCentralManager(delegate: self, queue: self.bleQueue)
        }
    }

    // MARK: - Public Async Streams

    /// Streams post-pairing BLE events and live telemetry strictly for the selected tracker.
    public func signalMonitorStream(
        for fingerprint: TrackerFingerprint,
        excludedPeripheralIDs: Set<UUID> = [],
        excludedPayloadHexes: Set<String> = [],
        includeNearbyDiagnosticCandidates: Bool = false
    ) -> AsyncStream<BLESignalMonitorUpdate> {
        AsyncStream(bufferingPolicy: .bufferingNewest(Constants.monitorBufferLimit)) { continuation in
            bleQueue.async { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                self.finishEnrollmentSession()
                self.finishSampleSession()
                self.finishMonitorSession()

                let monitor = TrackerSignalSessionMonitor(
                    fingerprint: fingerprint,
                    excludedPeripheralIDs: excludedPeripheralIDs,
                    excludedPayloadHexes: excludedPayloadHexes,
                    includeNearbyDiagnosticCandidates: includeNearbyDiagnosticCandidates
                )
                self.signalMonitor = monitor
                self.monitorContinuation = continuation
                self.lastAmbientStatsYieldUptime = 0
                self.startScanningIfPoweredOn()

                continuation.yield(
                    BLESignalMonitorUpdate(
                        event: nil,
                        stats: monitor.stats,
                        updatedFingerprint: monitor.fingerprint,
                        hardwareDiagnostics: self.snapshotHardwareDiagnostics(for: monitor.fingerprint)
                    )
                )
            }

            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.bleQueue.async {
                    self.monitorContinuation = nil
                    self.signalMonitor = nil
                    self.stopScanningIfIdle()
                }
            }
        }
    }

    public func setIncludeNearbyDiagnosticCandidates(_ enabled: Bool) {
        bleQueue.async { [weak self] in
            guard let self, var monitor = self.signalMonitor else { return }
            monitor.includeNearbyDiagnosticCandidates = enabled
            self.signalMonitor = monitor
        }
    }

    public func resetSignalMonitorCounters() {
        bleQueue.async { [weak self] in
            guard let self, var monitor = self.signalMonitor else { return }
            monitor.resetCounters()
            self.signalMonitor = monitor
            self.monitorContinuation?.yield(
                BLESignalMonitorUpdate(
                    event: nil,
                    stats: monitor.stats,
                    updatedFingerprint: monitor.fingerprint,
                    hardwareDiagnostics: self.snapshotHardwareDiagnostics(for: monitor.fingerprint)
                )
            )
        }
    }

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
                self.finishMonitorSession()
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

    /// Streams live Find My / UGREEN tracker candidates while blocking WHOOP, watches, headphones, and Macs.
    public func enrollmentStream(
        trackerLabel: String,
        iconName: String,
        requireVerifiedTrackerSignature: Bool = true,
        excludedPeripheralIDs: Set<UUID> = [],
        excludedPayloadHexes: Set<String> = []
    ) -> AsyncStream<BLEEnrollmentUpdate> {
        AsyncStream(bufferingPolicy: .bufferingNewest(Constants.enrollmentBufferLimit)) { continuation in
            bleQueue.async { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                self.finishSampleSession()
                self.finishMonitorSession()
                self.finishEnrollmentSession()

                self.enrollmentLabel = trackerLabel
                self.enrollmentIconName = iconName
                let evaluator = ProximityEnrollmentEvaluator(
                    minimumProximityRSSI: Constants.enrollmentMinimumProximityRSSI,
                    strictDetectionCutoffRSSI: Constants.enrollmentStrictCutoffRSSI,
                    requiredSampleCount: Constants.enrollmentRequiredSamples,
                    windowDurationSeconds: Constants.enrollmentWindowSeconds,
                    isolationMarginDBm: Constants.enrollmentIsolationMarginDBm,
                    excludedPeripheralIDs: excludedPeripheralIDs,
                    excludedPayloadHexes: excludedPayloadHexes,
                    requireVerifiedTrackerSignature: requireVerifiedTrackerSignature,
                    manualConfirmationOnly: true
                )
                self.enrollmentEvaluator = evaluator
                self.enrollmentContinuation = continuation
                self.startScanningIfPoweredOn()

                continuation.yield(
                    BLEEnrollmentUpdate(
                        status: .waitingForCloseProximity(closestCandidate: nil),
                        snapshot: evaluator.currentSnapshot()
                    )
                )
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

    public func setEnrollmentRequireVerifiedTrackerSignature(_ required: Bool) {
        bleQueue.async { [weak self] in
            guard let self, var evaluator = self.enrollmentEvaluator else { return }
            evaluator.requireVerifiedTrackerSignature = required
            evaluator.reset()
            self.enrollmentEvaluator = evaluator
            self.enrollmentContinuation?.yield(
                BLEEnrollmentUpdate(
                    status: .waitingForCloseProximity(closestCandidate: nil),
                    snapshot: evaluator.currentSnapshot()
                )
            )
        }
    }

    public func confirmEnrollmentCandidate(
        peripheralID: UUID,
        label: String,
        iconName: String
    ) {
        bleQueue.async { [weak self] in
            guard let self,
                  let evaluator = self.enrollmentEvaluator,
                  let continuation = self.enrollmentContinuation else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard let fingerprint = evaluator.enrollCandidate(
                peripheralID: peripheralID,
                label: label,
                iconName: iconName,
                timestamp: now
            ) else {
                return
            }

            continuation.yield(
                BLEEnrollmentUpdate(
                    status: .enrolled(fingerprint),
                    snapshot: evaluator.currentSnapshot()
                )
            )
            self.finishEnrollmentSession()
            self.stopScanningIfIdle()
        }
    }

    public func stopAll() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.finishSampleSession()
            self.finishMonitorSession()
            self.finishEnrollmentSession()
            self.stopConnectedRSSIPolling()
            self.centralManager?.stopScan()
        }
    }

    // MARK: - Queue-Isolated Lifecycle Helpers

    private var hasActiveStream: Bool {
        sampleContinuation != nil || monitorContinuation != nil || enrollmentContinuation != nil
    }

    private func finishSampleSession() {
        sampleContinuation?.finish()
        sampleContinuation = nil
        sessionMatcher = nil
    }

    private func finishMonitorSession() {
        monitorContinuation?.finish()
        monitorContinuation = nil
        signalMonitor = nil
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
        startConnectedTrackerRSSIPollingIfNeeded()
    }

    private func stopScanningIfIdle() {
        guard !hasActiveStream else { return }
        stopConnectedRSSIPolling()
        centralManager?.stopScan()
    }

    /// Also polls system-connected `FD44` / `FCB2` Find My tracker peripherals in case iOS holds an active GATT link.
    private func startConnectedTrackerRSSIPollingIfNeeded() {
        guard connectedRSSITimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(
            deadline: .now() + .milliseconds(300),
            repeating: Constants.connectedRSSIPollIntervalSeconds
        )
        timer.setEventHandler { [weak self] in
            self?.pollSystemConnectedFindMyTrackers()
        }
        connectedRSSITimer = timer
        timer.resume()
    }

    private func stopConnectedRSSIPolling() {
        connectedRSSITimer?.cancel()
        connectedRSSITimer = nil
        if let centralManager {
            for peripheral in connectedTrackerPeripherals.values where peripheral.state == .connected || peripheral.state == .connecting {
                centralManager.cancelPeripheralConnection(peripheral)
            }
        }
        connectedTrackerPeripherals.removeAll()
    }

    private func pollSystemConnectedFindMyTrackers() {
        guard hasActiveStream, let centralManager, centralManager.state == .poweredOn else { return }
        let serviceUUIDs = Constants.trackerConnectedServiceUUIDs.map { CBUUID(string: $0) }
        let systemConnected = centralManager.retrieveConnectedPeripherals(withServices: serviceUUIDs)

        for peripheral in systemConnected {
            let probePacket = BLEAdvertisementPacket(
                peripheralID: peripheral.identifier,
                localName: peripheral.name,
                serviceUUIDs: [DecodedManufacturerSignature.findMyServiceUUID],
                rssi: -55.0,
                timestamp: ProcessInfo.processInfo.systemUptime
            )
            guard !BLEManufacturerParser.isKnownNonTrackerDevice(probePacket) else { continue }

            if connectedTrackerPeripherals[peripheral.identifier] == nil {
                peripheral.delegate = self
                connectedTrackerPeripherals[peripheral.identifier] = peripheral
            }

            switch peripheral.state {
            case .connected:
                peripheral.readRSSI()
            case .disconnected:
                centralManager.connect(peripheral, options: nil)
            default:
                break
            }
        }
    }

    private func snapshotHardwareDiagnostics(for fingerprint: TrackerFingerprint) -> BLEHardwareDiagnostics {
        guard let centralManager else {
            return BLEHardwareDiagnostics()
        }

        let stateLabel = Self.describeBluetoothState(centralManager.state)
        let isPoweredOn = centralManager.state == .poweredOn
        var isKnownInCache = false

        if isPoweredOn, let targetUUID = fingerprint.activeSessionPeripheralID {
            let cached = centralManager.retrievePeripherals(withIdentifiers: [targetUUID])
            isKnownInCache = !cached.isEmpty
        }

        var connectedSummaries: [String] = []
        if isPoweredOn {
            let serviceUUIDs = Constants.trackerConnectedServiceUUIDs.map { CBUUID(string: $0) }
            let connected = centralManager.retrieveConnectedPeripherals(withServices: serviceUUIDs)
            connectedSummaries = connected.map { peripheral in
                let shortID = BLEManufacturerParser.formatShortHardwareID(peripheral.identifier)
                let isTarget = peripheral.identifier == fingerprint.activeSessionPeripheralID
                let nameSuffix = peripheral.name.map { " (\($0))" } ?? ""
                return isTarget ? "\(shortID)\(nameSuffix) [CE TRACKER]" : "\(shortID)\(nameSuffix)"
            }
        }

        return BLEHardwareDiagnostics(
            bluetoothStateLabel: stateLabel,
            isBluetoothPoweredOn: isPoweredOn,
            isScanningActive: centralManager.isScanning,
            isKnownToCoreBluetoothCache: isKnownInCache,
            systemConnectedPeripheralsSummary: connectedSummaries
        )
    }

    private static func describeBluetoothState(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn:
            return "Activé (.poweredOn)"
        case .poweredOff:
            return "Désactivé (.poweredOff)"
        case .unauthorized:
            return "Accès refusé (.unauthorized)"
        case .unsupported:
            return "Non supporté (.unsupported)"
        case .resetting:
            return "Réinitialisation (.resetting)"
        case .unknown:
            return "Initialisation (.unknown)"
        @unknown default:
            return "État inconnu"
        }
    }
}

// MARK: - CBCentralManagerDelegate & CBPeripheralDelegate

extension BLETrackerScanner: CBCentralManagerDelegate, CBPeripheralDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn where hasActiveStream:
            startScanningIfPoweredOn()
            if let monitor = signalMonitor, let continuation = monitorContinuation {
                continuation.yield(
                    BLESignalMonitorUpdate(
                        event: nil,
                        stats: monitor.stats,
                        updatedFingerprint: monitor.fingerprint,
                        hardwareDiagnostics: snapshotHardwareDiagnostics(for: monitor.fingerprint)
                    )
                )
            }
        default:
            stopConnectedRSSIPolling()
            central.stopScan()
            if let monitor = signalMonitor, let continuation = monitorContinuation {
                continuation.yield(
                    BLESignalMonitorUpdate(
                        event: nil,
                        stats: monitor.stats,
                        updatedFingerprint: monitor.fingerprint,
                        hardwareDiagnostics: snapshotHardwareDiagnostics(for: monitor.fingerprint)
                    )
                )
            }
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.delegate = self
        peripheral.readRSSI()
    }

    public func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard error == nil else { return }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let packet = BLEAdvertisementPacket(
            peripheralID: peripheral.identifier,
            localName: peripheral.name,
            serviceUUIDs: [DecodedManufacturerSignature.findMyServiceUUID],
            isConnectable: true,
            rssi: RSSI.doubleValue,
            timestamp: nowUptime
        )
        routeIncomingPacket(packet, nowUptime: nowUptime)
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let packet = Self.makePacket(
            from: peripheral,
            advertisementData: advertisementData,
            rssi: RSSI.doubleValue,
            timestamp: nowUptime
        )
        routeIncomingPacket(packet, nowUptime: nowUptime)
    }

    private func routeIncomingPacket(_ packet: BLEAdvertisementPacket, nowUptime: TimeInterval) {
        if enrollmentEvaluator != nil, enrollmentContinuation != nil {
            processEnrollmentPacket(packet, nowUptime: nowUptime)
        } else if signalMonitor != nil, monitorContinuation != nil {
            processSignalMonitorPacket(packet, nowUptime: nowUptime)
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

        let primaryServices = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map(\.uuidString) ?? []
        let overflowServices = (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID])?.map(\.uuidString) ?? []
        let mergedServices = Array(Set(primaryServices + overflowServices)).sorted()

        var serviceDataHex: [String: String] = [:]
        if let rawServiceData = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
            for (uuid, data) in rawServiceData {
                if let formatted = BLEManufacturerParser.formatGroupedHex(data) {
                    serviceDataHex[uuid.uuidString.uppercased()] = formatted
                }
            }
        }

        let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        let isConnectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue
        let txPowerLevel = (advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber)?.intValue

        return BLEAdvertisementPacket(
            peripheralID: peripheral.identifier,
            localName: localName,
            manufacturerData: manufacturerData,
            serviceUUIDs: mergedServices,
            serviceDataHex: serviceDataHex,
            isConnectable: isConnectable,
            txPowerLevel: txPowerLevel,
            rssi: rssi,
            timestamp: timestamp
        )
    }

    private func processEnrollmentPacket(_ packet: BLEAdvertisementPacket, nowUptime: TimeInterval) {
        guard var evaluator = enrollmentEvaluator, let continuation = enrollmentContinuation else { return }
        let beforeCandidates = evaluator.currentSnapshot().candidates
        let status = evaluator.ingest(
            packet,
            trackerLabel: enrollmentLabel,
            iconName: enrollmentIconName
        )
        enrollmentEvaluator = evaluator
        let afterSnapshot = evaluator.currentSnapshot()

        // Throttle pure noise-counter updates so UI stays buttery-smooth when WHOOP emits 10 Hz
        let candidatesChanged = afterSnapshot.candidates != beforeCandidates
        if candidatesChanged || (nowUptime - lastAmbientStatsYieldUptime) >= Constants.ambientStatsThrottleInterval {
            lastAmbientStatsYieldUptime = nowUptime
            continuation.yield(
                BLEEnrollmentUpdate(
                    status: status,
                    snapshot: afterSnapshot
                )
            )
        }

        if case .enrolled = status {
            finishEnrollmentSession()
            stopScanningIfIdle()
        }
    }

    private func processSignalMonitorPacket(_ packet: BLEAdvertisementPacket, nowUptime: TimeInterval) {
        guard var monitor = signalMonitor, let continuation = monitorContinuation else { return }
        let matchedEvent = monitor.ingest(packet, receivedAt: Date())
        signalMonitor = monitor

        if let matchedEvent {
            lastAmbientStatsYieldUptime = nowUptime
            continuation.yield(
                BLESignalMonitorUpdate(
                    event: matchedEvent,
                    stats: monitor.stats,
                    updatedFingerprint: monitor.fingerprint,
                    hardwareDiagnostics: snapshotHardwareDiagnostics(for: monitor.fingerprint)
                )
            )
        } else if (nowUptime - lastAmbientStatsYieldUptime) >= Constants.ambientStatsThrottleInterval {
            lastAmbientStatsYieldUptime = nowUptime
            continuation.yield(
                BLESignalMonitorUpdate(
                    event: nil,
                    stats: monitor.stats,
                    updatedFingerprint: monitor.fingerprint,
                    hardwareDiagnostics: snapshotHardwareDiagnostics(for: monitor.fingerprint)
                )
            )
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
