import CoreBluetooth
import Foundation
import SpatialRadarCore

public struct TrackedBLESample: Sendable, Equatable {
    public let sample: RSSISample
    public let updatedFingerprint: TrackerFingerprint
    public let isGATTConnected: Bool

    public init(sample: RSSISample, updatedFingerprint: TrackerFingerprint, isGATTConnected: Bool = false) {
        self.sample = sample
        self.updatedFingerprint = updatedFingerprint
        self.isGATTConnected = isGATTConnected
    }
}

public struct BLEHardwareDiagnostics: Sendable, Equatable {
    public var bluetoothStateLabel: String
    public var isBluetoothPoweredOn: Bool
    public var isScanningActive: Bool
    public var isTargetGATTConnected: Bool
    public var isKnownToCoreBluetoothCache: Bool
    public var systemConnectedPeripheralsSummary: [String]

    public init(
        bluetoothStateLabel: String = "Initialisation...",
        isBluetoothPoweredOn: Bool = false,
        isScanningActive: Bool = false,
        isTargetGATTConnected: Bool = false,
        isKnownToCoreBluetoothCache: Bool = false,
        systemConnectedPeripheralsSummary: [String] = []
    ) {
        self.bluetoothStateLabel = bluetoothStateLabel
        self.isBluetoothPoweredOn = isBluetoothPoweredOn
        self.isScanningActive = isScanningActive
        self.isTargetGATTConnected = isTargetGATTConnected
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

public struct BLEGlobalSnifferUpdate: Sendable, Equatable {
    public let latestRecord: SniffedBLEFrameRecord?
    public let activeEmitters: [SniffedBLEFrameRecord]
    public let totalValidFramesSeen: Int
    public let blockedWearableAndMacFrames: Int
    public let isBluetoothPoweredOn: Bool
    public let bluetoothStateLabel: String
}

/// Hardware BLE scanner running on a dedicated serial queue and publishing `AsyncStream` events.
public final class BLETrackerScanner: NSObject, @unchecked Sendable {
    private enum Constants {
        static let queueLabel = "com.kiwi.tracker.ble.scanner"
        static let sampleBufferLimit = 32
        static let monitorBufferLimit = 64
        static let snifferBufferLimit = 64
        static let enrollmentBufferLimit = 24

        // Calibrated for UGREEN Finder Pro (-10 dBm TxPower -> ~ -57 dBm at < 1 m)
        static let enrollmentMinimumProximityRSSI: Double = -62.0
        static let enrollmentStrictCutoffRSSI: Double = -82.0
        static let enrollmentRequiredSamples = 2
        static let enrollmentWindowSeconds: TimeInterval = 10.0
        static let enrollmentIsolationMarginDBm: Double = 8.0

        static let ambientStatsThrottleInterval: TimeInterval = 0.5
        /// High-rate 4 Hz RSSI polling when actively GATT-connected to UGREEN Finder Pro (`kCBAdvDataIsConnectable = 1`)
        static let connectedRSSIPollIntervalSeconds: TimeInterval = 0.28
        static let trackerConnectedServiceUUIDs = ["FD44", "FCB2", "1802", "FEAA", "FE2C"]
    }

    private let bleQueue = DispatchQueue(label: Constants.queueLabel, qos: .userInitiated)
    private var centralManager: CBCentralManager?

    private var sessionMatcher: SessionTrackerMatcher?
    private var sampleContinuation: AsyncStream<TrackedBLESample>.Continuation?

    private var signalMonitor: TrackerSignalSessionMonitor?
    private var monitorContinuation: AsyncStream<BLESignalMonitorUpdate>.Continuation?
    private var lastAmbientStatsYieldUptime: TimeInterval = 0

    private var globalSniffer: BLEGlobalPacketSniffer?
    private var snifferContinuation: AsyncStream<BLEGlobalSnifferUpdate>.Continuation?

    private var enrollmentEvaluator: ProximityEnrollmentEvaluator?
    private var enrollmentLabel: String = "UGREEN Finder Pro"
    private var enrollmentIconName: String = TrackerFingerprint.defaultIconName
    private var enrollmentContinuation: AsyncStream<BLEEnrollmentUpdate>.Continuation?

    private var activeBoundTargetUUID: UUID?
    private var connectedTrackerPeripherals: [UUID: CBPeripheral] = [:]
    private var connectedRSSITimer: DispatchSourceTimer?

    public override init() {
        super.init()
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.centralManager = CBCentralManager(delegate: self, queue: self.bleQueue)
        }
    }

    // MARK: - Global Raw BLE Frame Sniffer Stream

    public func globalSnifferStream(
        filter: GlobalBLESnifferFilter = .nearbyWithoutWearables,
        minimumRSSI: Double = -80.0
    ) -> AsyncStream<BLEGlobalSnifferUpdate> {
        AsyncStream(bufferingPolicy: .bufferingNewest(Constants.snifferBufferLimit)) { continuation in
            bleQueue.async { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                self.finishEnrollmentSession()
                self.finishSampleSession()
                self.finishMonitorSession()
                self.finishSnifferSession()

                let sniffer = BLEGlobalPacketSniffer(filter: filter, minimumRSSI: minimumRSSI)
                self.globalSniffer = sniffer
                self.snifferContinuation = continuation
                self.lastAmbientStatsYieldUptime = 0
                self.startScanningIfPoweredOn()

                continuation.yield(self.makeSnifferUpdate(from: sniffer, latestRecord: nil))
            }

            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.bleQueue.async {
                    self.snifferContinuation = nil
                    self.globalSniffer = nil
                    self.stopScanningIfIdle()
                }
            }
        }
    }

    public func setGlobalSnifferFilter(_ filter: GlobalBLESnifferFilter) {
        bleQueue.async { [weak self] in
            guard let self, var sniffer = self.globalSniffer else { return }
            sniffer.filter = filter
            sniffer.reset()
            self.globalSniffer = sniffer
            self.snifferContinuation?.yield(self.makeSnifferUpdate(from: sniffer, latestRecord: nil))
        }
    }

    public func setGlobalSnifferMinimumRSSI(_ minimumRSSI: Double) {
        bleQueue.async { [weak self] in
            guard let self, var sniffer = self.globalSniffer else { return }
            sniffer.minimumRSSI = minimumRSSI
            sniffer.reset()
            self.globalSniffer = sniffer
            self.snifferContinuation?.yield(self.makeSnifferUpdate(from: sniffer, latestRecord: nil))
        }
    }

    public func resetGlobalSniffer() {
        bleQueue.async { [weak self] in
            guard let self, var sniffer = self.globalSniffer else { return }
            sniffer.reset()
            self.globalSniffer = sniffer
            self.snifferContinuation?.yield(self.makeSnifferUpdate(from: sniffer, latestRecord: nil))
        }
    }

    // MARK: - Post-Pairing Signal Monitor Stream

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
                self.finishSnifferSession()
                self.finishMonitorSession()

                let monitor = TrackerSignalSessionMonitor(
                    fingerprint: fingerprint,
                    excludedPeripheralIDs: excludedPeripheralIDs,
                    excludedPayloadHexes: excludedPayloadHexes,
                    includeNearbyDiagnosticCandidates: includeNearbyDiagnosticCandidates
                )
                self.activeBoundTargetUUID = fingerprint.activeSessionPeripheralID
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

    // MARK: - Radar RSSISample Stream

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
                self.finishSnifferSession()
                self.finishSampleSession()

                self.activeBoundTargetUUID = fingerprint.activeSessionPeripheralID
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

    // MARK: - Proximity Pairing Stream

    public func enrollmentStream(
        trackerLabel: String,
        iconName: String,
        requireVerifiedTrackerSignature: Bool = true,
        targetLocalNameFilter: String? = BLEManufacturerParser.ugreenFinderProLocalName,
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
                self.finishSnifferSession()
                self.finishEnrollmentSession()

                self.activeBoundTargetUUID = nil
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
                    targetLocalNameFilter: targetLocalNameFilter,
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

    public func setEnrollmentTargetLocalNameFilter(_ localNameFilter: String?) {
        bleQueue.async { [weak self] in
            guard let self, var evaluator = self.enrollmentEvaluator else { return }
            evaluator.targetLocalNameFilter = localNameFilter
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
            self.finishSnifferSession()
            self.finishEnrollmentSession()
            self.stopConnectedRSSIPolling()
            self.centralManager?.stopScan()
        }
    }

    // MARK: - Queue-Isolated Lifecycle Helpers

    private var hasActiveStream: Bool {
        sampleContinuation != nil || monitorContinuation != nil || snifferContinuation != nil || enrollmentContinuation != nil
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

    private func finishSnifferSession() {
        snifferContinuation?.finish()
        snifferContinuation = nil
        globalSniffer = nil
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

        // 1. Actively connect & poll readRSSI() at ~3.5 Hz on the bound connectable UGREEN Finder Pro
        if let targetUUID = activeBoundTargetUUID {
            if connectedTrackerPeripherals[targetUUID] == nil,
               let cached = centralManager.retrievePeripherals(withIdentifiers: [targetUUID]).first {
                cached.delegate = self
                connectedTrackerPeripherals[targetUUID] = cached
            }
            if let boundPeripheral = connectedTrackerPeripherals[targetUUID] {
                switch boundPeripheral.state {
                case .connected:
                    boundPeripheral.readRSSI()
                case .disconnected:
                    centralManager.connect(boundPeripheral, options: nil)
                default:
                    break
                }
            }
        }

        // 2. Also probe any system-connected tracker services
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

    private func makeSnifferUpdate(
        from sniffer: BLEGlobalPacketSniffer,
        latestRecord: SniffedBLEFrameRecord?
    ) -> BLEGlobalSnifferUpdate {
        let state = centralManager?.state ?? .unknown
        return BLEGlobalSnifferUpdate(
            latestRecord: latestRecord,
            activeEmitters: sniffer.activeEmitterSummaries,
            totalValidFramesSeen: sniffer.totalValidFramesSeen,
            blockedWearableAndMacFrames: sniffer.blockedWearableAndMacFrames,
            isBluetoothPoweredOn: state == .poweredOn,
            bluetoothStateLabel: Self.describeBluetoothState(state)
        )
    }

    private func snapshotHardwareDiagnostics(for fingerprint: TrackerFingerprint) -> BLEHardwareDiagnostics {
        guard let centralManager else {
            return BLEHardwareDiagnostics()
        }

        let stateLabel = Self.describeBluetoothState(centralManager.state)
        let isPoweredOn = centralManager.state == .poweredOn
        var isKnownInCache = false
        var isTargetConnected = false

        if isPoweredOn, let targetUUID = fingerprint.activeSessionPeripheralID {
            let cached = centralManager.retrievePeripherals(withIdentifiers: [targetUUID])
            isKnownInCache = !cached.isEmpty
            if let tracked = connectedTrackerPeripherals[targetUUID] ?? cached.first {
                isTargetConnected = (tracked.state == .connected)
            }
        }

        var connectedSummaries: [String] = []
        if isTargetConnected, let targetUUID = fingerprint.activeSessionPeripheralID {
            let shortID = BLEManufacturerParser.formatShortHardwareID(targetUUID)
            connectedSummaries.append("\(shortID) (Mode Connecté Privé 4 Hz)")
        }
        if isPoweredOn {
            let serviceUUIDs = Constants.trackerConnectedServiceUUIDs.map { CBUUID(string: $0) }
            let connected = centralManager.retrieveConnectedPeripherals(withServices: serviceUUIDs)
            for peripheral in connected where peripheral.identifier != fingerprint.activeSessionPeripheralID {
                let shortID = BLEManufacturerParser.formatShortHardwareID(peripheral.identifier)
                let nameSuffix = peripheral.name.map { " (\($0))" } ?? ""
                connectedSummaries.append("\(shortID)\(nameSuffix)")
            }
        }

        return BLEHardwareDiagnostics(
            bluetoothStateLabel: stateLabel,
            isBluetoothPoweredOn: isPoweredOn,
            isScanningActive: centralManager.isScanning,
            isTargetGATTConnected: isTargetConnected,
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
            yieldCurrentStateSnapshots()
        default:
            stopConnectedRSSIPolling()
            central.stopScan()
            yieldCurrentStateSnapshots()
        }
    }

    private func yieldCurrentStateSnapshots() {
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
        if let sniffer = globalSniffer, let continuation = snifferContinuation {
            continuation.yield(makeSnifferUpdate(from: sniffer, latestRecord: nil))
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.delegate = self
        peripheral.readRSSI()
        yieldCurrentStateSnapshots()
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        yieldCurrentStateSnapshots()
        if hasActiveStream, peripheral.identifier == activeBoundTargetUUID, central.state == .poweredOn {
            central.connect(peripheral, options: nil)
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard error == nil else { return }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let packet = BLEAdvertisementPacket(
            peripheralID: peripheral.identifier,
            localName: peripheral.name ?? BLEManufacturerParser.ugreenFinderProLocalName,
            serviceUUIDs: [BLEManufacturerParser.googleFastPairServiceUUID],
            rawAdvertisementEntries: [
                "Mode": "Connecté Privé GATT (~3.5 Hz readRSSI — invisible aux autres téléphones)",
                "CBPeripheral.identifier": peripheral.identifier.uuidString,
                "CBPeripheral.name": peripheral.name ?? BLEManufacturerParser.ugreenFinderProLocalName
            ],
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

        // Immediately initiate GATT connection when our bound connectable UGREEN Finder Pro is discovered
        if peripheral.identifier == activeBoundTargetUUID,
           packet.isConnectable != false {
            if connectedTrackerPeripherals[peripheral.identifier] == nil {
                peripheral.delegate = self
                connectedTrackerPeripherals[peripheral.identifier] = peripheral
            }
            if peripheral.state == .disconnected {
                central.connect(peripheral, options: nil)
            }
        }

        routeIncomingPacket(packet, nowUptime: nowUptime)
    }

    private func routeIncomingPacket(_ packet: BLEAdvertisementPacket, nowUptime: TimeInterval) {
        if enrollmentEvaluator != nil, enrollmentContinuation != nil {
            processEnrollmentPacket(packet, nowUptime: nowUptime)
        } else if globalSniffer != nil, snifferContinuation != nil {
            processGlobalSnifferPacket(packet, nowUptime: nowUptime)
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
        let solicitedServices = (advertisementData[CBAdvertisementDataSolicitedServiceUUIDsKey] as? [CBUUID])?.map(\.uuidString) ?? []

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
        let rawEntries = serializeAdvertisementDictionary(advertisementData, peripheral: peripheral)

        return BLEAdvertisementPacket(
            peripheralID: peripheral.identifier,
            localName: localName,
            manufacturerData: manufacturerData,
            serviceUUIDs: mergedServices,
            solicitedServiceUUIDs: solicitedServices,
            serviceDataHex: serviceDataHex,
            rawAdvertisementEntries: rawEntries,
            isConnectable: isConnectable,
            txPowerLevel: txPowerLevel,
            rssi: rssi,
            timestamp: timestamp
        )
    }

    /// Serializes EVERY single key/value present in CoreBluetooth's `advertisementData` dictionary without omission.
    private static func serializeAdvertisementDictionary(
        _ advertisementData: [String: Any],
        peripheral: CBPeripheral
    ) -> [String: String] {
        var entries: [String: String] = [:]
        entries["CBPeripheral.identifier"] = peripheral.identifier.uuidString
        if let cachedName = peripheral.name, !cachedName.isEmpty {
            entries["CBPeripheral.name (cache GATT)"] = cachedName
        }

        for (key, rawValue) in advertisementData {
            if let data = rawValue as? Data {
                let hex = BLEManufacturerParser.formatGroupedHex(data) ?? "vide"
                entries[key] = "<\(hex)> (\(data.count) octets)"
            } else if let uuids = rawValue as? [CBUUID] {
                entries[key] = "[\(uuids.map(\.uuidString).joined(separator: ", "))]"
            } else if let serviceDict = rawValue as? [CBUUID: Data] {
                let parts = serviceDict.keys.sorted(by: { $0.uuidString < $1.uuidString }).map { uuid -> String in
                    let data = serviceDict[uuid] ?? Data()
                    let hex = BLEManufacturerParser.formatGroupedHex(data) ?? ""
                    return "\(uuid.uuidString): <\(hex)> (\(data.count) oct.)"
                }
                entries[key] = "{ \(parts.joined(separator: " ; ")) }"
            } else if let number = rawValue as? NSNumber {
                entries[key] = "\(number)"
            } else if let text = rawValue as? String {
                entries[key] = "\"\(text)\""
            } else {
                entries[key] = String(describing: rawValue)
            }
        }

        return entries
    }

    private func processGlobalSnifferPacket(_ packet: BLEAdvertisementPacket, nowUptime: TimeInterval) {
        guard var sniffer = globalSniffer, let continuation = snifferContinuation else { return }
        let matchedRecord = sniffer.ingest(packet, receivedAt: Date())
        globalSniffer = sniffer

        if let matchedRecord {
            lastAmbientStatsYieldUptime = nowUptime
            continuation.yield(makeSnifferUpdate(from: sniffer, latestRecord: matchedRecord))
        } else if (nowUptime - lastAmbientStatsYieldUptime) >= Constants.ambientStatsThrottleInterval {
            lastAmbientStatsYieldUptime = nowUptime
            continuation.yield(makeSnifferUpdate(from: sniffer, latestRecord: nil))
        }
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
        let isConnected = activeBoundTargetUUID
            .flatMap { connectedTrackerPeripherals[$0]?.state == .connected } ?? false
        continuation.yield(
            TrackedBLESample(
                sample: matchedSample,
                updatedFingerprint: matcher.fingerprint,
                isGATTConnected: isConnected
            )
        )
    }
}
