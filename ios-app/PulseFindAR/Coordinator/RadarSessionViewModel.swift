import Foundation
import Observation
import SpatialRadarCore
import UIKit
import simd

/// Main UI coordinator managing:
/// 1. Multi-tracker pairing & catalog persistence (`TrackerCatalog`)
/// 2. Tracker selection & detailed inspection
/// 3. Post-pairing live BLE Signal & Event Monitor (`TrackerSignalMonitorView`, active focus)
/// 4. ARKit + Compass pipeline (set aside while validating raw tracker BLE signaling)
@Observable
@MainActor
public final class RadarSessionViewModel {
    private enum Constants {
        static let particleCount: Int = 400
        static let rfSigmaDBm: Double = 4.5
        static let requiredCalibrationMeters: Float = 1.5
        static let initialCalibrationRSSI: Double = -95.0
        static let findMyAppURLString = "findmy://"
        static let maxStoredSignalEvents: Int = 150

        static let defaultCalibrationTrackingMode: TrackingMode = .bleCalibrationWalk(
            walkedMeters: 0,
            requiredMeters: requiredCalibrationMeters,
            smoothedRSSI: initialCalibrationRSSI
        )

        static let demoTargetPosition = simd_float3(2.3, -0.1, -2.2)
        static let demoFirstLegMeters: Float = 2.1
        static let demoSecondLegMeters: Float = 1.9
        static let demoStepSizeMeters: Float = 0.08
        static let demoGaussianSigmaDBm: Double = 2.8
        static let demoRandomSeed: UInt64 = 0x2026_ABCD
        static let demoStepInterval: Duration = .milliseconds(140)
    }

    // MARK: - Dependencies

    public let arPoseProvider = ARKitPoseProvider()
    private let catalogStore = TrackerCatalogStore()
    private let bleScanner = BLETrackerScanner()
    private let gpsSensor = GPSHeadingSensor()
    private let haptics = ProximityHapticController()

    private var engine: TrilaterationEngine
    private var handoffMachine = HybridTrackingStateMachine()
    private var proximityPolicy = ProximityGuidancePolicy(hideArrowBelowMeters: 1.0, restoreArrowAboveMeters: 1.15)

    private var bleTask: Task<Void, Never>?
    private var signalMonitorTask: Task<Void, Never>?
    private var globalSnifferTask: Task<Void, Never>?
    private var poseTask: Task<Void, Never>?
    private var gpsTask: Task<Void, Never>?
    private var enrollmentTask: Task<Void, Never>?
    private var simulationTask: Task<Void, Never>?

    // MARK: - Observable State

    public private(set) var catalog: TrackerCatalog

    /// Dedicated Post-Pairing BLE Signal & Event Monitor mode (Compass/AR set aside)
    public private(set) var isSignalMonitorActive: Bool = false
    public private(set) var isSignalStreamPaused: Bool = false
    public private(set) var includeNearbyDiagnosticCandidates: Bool = false
    public private(set) var receivedSignalEvents: [TrackerSignalEvent] = []
    public private(set) var signalSessionStats = TrackerSignalSessionStats()
    public private(set) var bleHardwareDiagnostics = BLEHardwareDiagnostics()
    public private(set) var lastEventFlashToken: Int = 0

    /// Global Raw BLE Frame Sniffer & Byte-by-Byte Inspector mode
    public private(set) var isGlobalInspectorActive: Bool = false
    public private(set) var isGlobalInspectorPaused: Bool = false
    public private(set) var globalSnifferFilter: GlobalBLESnifferFilter = .ugreenFinderProOnly
    public private(set) var globalActiveEmitters: [SniffedBLEFrameRecord] = []
    public private(set) var globalRecentFrames: [SniffedBLEFrameRecord] = []
    public private(set) var globalTotalFramesSeen: Int = 0
    public private(set) var globalBlockedFramesCount: Int = 0
    public private(set) var globalBluetoothStateLabel: String = "Initialisation..."

    /// Active Localization mode (Arrow > 1.0 m, Distance-Only <= 1.0 m, Private 4 Hz GATT link)
    public private(set) var isLocatingActive: Bool = false
    public private(set) var isTrackerGATTConnected: Bool = false
    public private(set) var proximityGuidanceStage: ProximityGuidanceStage = .awaitingSignal

    public private(set) var userCoordinate: GeoCoordinate?
    public private(set) var userHeadingDegrees: Double = 0.0

    public private(set) var guidanceState: RadarGuidanceState = .awaitingSignal
    public private(set) var trackingMode: TrackingMode = Constants.defaultCalibrationTrackingMode
    public private(set) var latestSmoothedRSSI: Double?
    public private(set) var rssiTrendDBm: Double = 0.0
    public private(set) var enrollmentStatus: ProximityEnrollmentStatus = .waitingForCloseProximity(closestCandidate: nil)
    public private(set) var enrollmentSnapshot = EnrollmentScanSnapshot()
    public private(set) var requireVerifiedTrackerSignatureDuringPairing: Bool = true
    public private(set) var strictUGREENFinderProOnlyDuringPairing: Bool = true
    public private(set) var isSimulationRunning: Bool = false
    public var importErrorMessage: String?

    // MARK: - Derived Properties

    public var trackers: [TrackerFingerprint] {
        catalog.trackers
    }

    public var selectedTracker: TrackerFingerprint? {
        catalog.selectedTracker
    }

    public var targetCoordinate: GeoCoordinate? {
        selectedTracker?.targetCoordinate
    }

    public var isCloseRangeFindMyReady: Bool {
        guard case let .tracking(_, _, distanceMeters, confidence) = guidanceState else {
            return false
        }
        return HapticPulseProfile(distanceMeters: distanceMeters, confidence: confidence).isCloseRangeFindMyReady
    }

    // MARK: - Initialization

    public init() {
        let savedCatalog = catalogStore.loadCatalog()
        self.catalog = savedCatalog
        self.engine = Self.makeEngine(for: savedCatalog.selectedTracker)
    }

    // MARK: - Multi-Tracker Catalog Management

    public func tracker(withID id: UUID) -> TrackerFingerprint? {
        catalog.trackers.first { $0.id == id }
    }

    public func selectTracker(_ trackerID: UUID) {
        catalog.select(trackerID: trackerID)
        persistCatalog()
    }

    public func deleteTracker(_ trackerID: UUID) {
        if (isLocatingActive || isSignalMonitorActive) && selectedTracker?.id == trackerID {
            stopSignalMonitoringAndReturnHome()
            stopLocalizationAndReturnHome()
        }
        catalog.remove(trackerID: trackerID)
        persistCatalog()
    }

    public func renameTracker(_ trackerID: UUID, newLabel: String, newIconName: String) {
        catalog.rename(trackerID: trackerID, newLabel: newLabel, newIconName: newIconName)
        persistCatalog()
    }

    public func pairedTrackerName(matching peripheralID: UUID) -> String? {
        catalog.trackers.first { $0.activeSessionPeripheralID == peripheralID }?.label
    }

    // MARK: - Proximity Pairing

    public func startProximityEnrollment(label: String, iconName: String) {
        bleTask?.cancel()
        bleTask = nil
        signalMonitorTask?.cancel()
        signalMonitorTask = nil
        enrollmentTask?.cancel()
        enrollmentStatus = .waitingForCloseProximity(closestCandidate: nil)
        enrollmentSnapshot = EnrollmentScanSnapshot()
        requireVerifiedTrackerSignatureDuringPairing = true
        strictUGREENFinderProOnlyDuringPairing = true

        let resolvedLabel = resolvedEnrollmentLabel(from: label)
        let excludedIDs = catalog.excludedPeripheralIDs()
        let excludedPayloads = catalog.excludedPayloadHexes()

        enrollmentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let stream = self.bleScanner.enrollmentStream(
                trackerLabel: resolvedLabel,
                iconName: iconName,
                requireVerifiedTrackerSignature: true,
                targetLocalNameFilter: BLEManufacturerParser.ugreenFinderProLocalName,
                excludedPeripheralIDs: excludedIDs,
                excludedPayloadHexes: excludedPayloads
            )
            for await update in stream {
                if Task.isCancelled { break }
                self.enrollmentStatus = update.status
                self.enrollmentSnapshot = update.snapshot
                if case let .enrolled(newFingerprint) = update.status {
                    self.catalog.addOrUpdate(newFingerprint, selectImmediately: true)
                    self.persistCatalog()
                    break
                }
            }
        }
    }

    public func setPairingStrictUGREENFinderProOnly(_ strictUGREENOnly: Bool) {
        strictUGREENFinderProOnlyDuringPairing = strictUGREENOnly
        bleScanner.setEnrollmentTargetLocalNameFilter(
            strictUGREENOnly ? BLEManufacturerParser.ugreenFinderProLocalName : nil
        )
    }

    public func setPairingRequireVerifiedTrackerSignature(_ required: Bool) {
        requireVerifiedTrackerSignatureDuringPairing = required
        if !required {
            strictUGREENFinderProOnlyDuringPairing = false
            bleScanner.setEnrollmentTargetLocalNameFilter(nil)
        }
        bleScanner.setEnrollmentRequireVerifiedTrackerSignature(required)
    }

    public func confirmPairingCandidate(_ candidate: DetectedCandidateInfo, label: String, iconName: String) {
        let resolvedLabel = resolvedEnrollmentLabel(from: label)
        bleScanner.confirmEnrollmentCandidate(
            peripheralID: candidate.peripheralID,
            label: resolvedLabel,
            iconName: iconName
        )
    }

    public func cancelProximityEnrollment() {
        enrollmentTask?.cancel()
        enrollmentTask = nil
        bleScanner.stopAll()
        if isSignalMonitorActive {
            startSignalMonitorPipeline()
        } else if isLocatingActive {
            startBLEPipeline()
        }
    }

    // MARK: - Post-Pairing Live BLE Signal & Event Monitor (Active Primary Mode)

    public func beginSignalMonitoringForSelectedTracker() {
        guard selectedTracker != nil else { return }
        stopAllSensors()

        isLocatingActive = false
        isSignalStreamPaused = false
        includeNearbyDiagnosticCandidates = false
        receivedSignalEvents.removeAll()
        signalSessionStats = TrackerSignalSessionStats()
        bleHardwareDiagnostics = BLEHardwareDiagnostics()
        isSignalMonitorActive = true

        startSignalMonitorPipeline()
    }

    public func beginSignalMonitoring(trackerID: UUID) {
        selectTracker(trackerID)
        beginSignalMonitoringForSelectedTracker()
    }

    public func stopSignalMonitoringAndReturnHome() {
        signalMonitorTask?.cancel()
        signalMonitorTask = nil
        bleScanner.stopAll()
        isSignalMonitorActive = false
        isSignalStreamPaused = false
    }

    public func toggleSignalMonitorPause() {
        isSignalStreamPaused.toggle()
    }

    public func clearSignalMonitorEvents() {
        receivedSignalEvents.removeAll()
        signalSessionStats = TrackerSignalSessionStats()
        bleScanner.resetSignalMonitorCounters()
    }

    public func setDiagnosticCandidatesEnabled(_ enabled: Bool) {
        includeNearbyDiagnosticCandidates = enabled
        bleScanner.setIncludeNearbyDiagnosticCandidates(enabled)
    }

    /// Explicitly re-binds the selected tracker to a candidate event observed in diagnostic mode (e.g. after MAC rotation).
    public func rebindSelectedTrackerToCandidate(_ event: TrackerSignalEvent) {
        guard let activeID = selectedTracker?.id else { return }
        catalog.rebindPeripheral(
            event.peripheralID,
            payloadHex: event.rotatingPayloadHex,
            timestamp: event.uptimeTimestamp,
            for: activeID
        )
        persistCatalog()
        includeNearbyDiagnosticCandidates = false
        receivedSignalEvents.removeAll()
        signalSessionStats = TrackerSignalSessionStats()
        startSignalMonitorPipeline()
    }

    public func exportSignalDiagnosticReport() -> String {
        var lines: [String] = []
        lines.append("=== PulseFind — Journal de Signalisation BLE Post-Appairage ===")
        lines.append("Date export : \(Date().formatted(date: .numeric, time: .standard))")

        if let tracker = selectedTracker {
            lines.append("Tracker : \(tracker.label) (\(tracker.shortHardwareID))")
            lines.append("UUID CBPeripheral : \(tracker.activeSessionPeripheralID?.uuidString ?? "nil")")
            lines.append("Company ID : \(tracker.companyIDHexString) | Type : \(tracker.payloadTypeHexString) | Longueur : \(tracker.payloadLength.map(String.init) ?? "nil")")
            lines.append("Payload Hex enregistré : \(tracker.lastPayloadFingerprintHex ?? "nil")")
            lines.append("Services BLE : \(tracker.serviceUUIDs.isEmpty ? "aucun" : tracker.serviceUUIDs.joined(separator: ", "))")
            if let rssiAtPairing = tracker.enrolledRSSIAtPairing {
                lines.append(String(format: "RSSI à l'appairage : %.0f dBm", rssiAtPairing))
            }
        }

        lines.append("--- État Radio & Statistiques ---")
        lines.append("Bluetooth iPhone : \(bleHardwareDiagnostics.bluetoothStateLabel) | Scan actif : \(bleHardwareDiagnostics.isScanningActive ? "Oui" : "Non")")
        lines.append("Périphériques GATT connectés système : \(bleHardwareDiagnostics.systemConnectedPeripheralsSummary.isEmpty ? "aucun" : bleHardwareDiagnostics.systemConnectedPeripheralsSummary.joined(separator: ", "))")
        lines.append("Événements reçus du tracker : \(signalSessionStats.matchedEventCount)")
        lines.append("Trames BLE ambiantes vues : \(signalSessionStats.totalAmbientValidPacketsSeen) (Continuity Mac/iOS filtrées : \(signalSessionStats.filteredAppleContinuityPackets), Autres trackers appairés ignorés : \(signalSessionStats.ignoredOtherPairedTrackerPackets))")

        lines.append("--- Derniers événements reçus avec contenu global (max 15) ---")
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"

        for event in receivedSignalEvents.prefix(15) {
            let timeStr = formatter.string(from: event.receivedAt)
            let dtStr = event.deltaSincePreviousSeconds.map { String(format: "+%.2fs", $0) } ?? "initial"
            lines.append("--------------------------------------------------")
            lines.append(
                String(
                    format: "#%d [%@ | %@] %@ | Brut %.0f dBm (Lissé %.1f dBm) | %@",
                    event.sequenceNumber,
                    timeStr,
                    dtStr,
                    event.shortID,
                    event.rawRSSI,
                    event.smoothedRSSI,
                    event.matchKind.badgeTitle
                )
            )
            lines.append(Self.formatInspectedFrameReport(event.inspectedFrame))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Global Raw BLE Frame Sniffer & Byte-by-Byte Inspector

    public func beginGlobalFrameInspector() {
        stopAllSensors()
        isLocatingActive = false
        isSignalMonitorActive = false
        isGlobalInspectorPaused = false
        globalSnifferFilter = .ugreenFinderProOnly
        globalActiveEmitters.removeAll()
        globalRecentFrames.removeAll()
        globalTotalFramesSeen = 0
        globalBlockedFramesCount = 0
        isGlobalInspectorActive = true

        startGlobalSnifferPipeline()
    }

    public func stopGlobalFrameInspectorAndReturnHome() {
        globalSnifferTask?.cancel()
        globalSnifferTask = nil
        bleScanner.stopAll()
        isGlobalInspectorActive = false
        isGlobalInspectorPaused = false
    }

    public func toggleGlobalInspectorPause() {
        isGlobalInspectorPaused.toggle()
    }

    public func setGlobalInspectorFilter(_ filter: GlobalBLESnifferFilter) {
        globalSnifferFilter = filter
        globalActiveEmitters.removeAll()
        globalRecentFrames.removeAll()
        bleScanner.setGlobalSnifferFilter(filter)
    }

    public func clearGlobalInspectorFrames() {
        globalActiveEmitters.removeAll()
        globalRecentFrames.removeAll()
        globalTotalFramesSeen = 0
        globalBlockedFramesCount = 0
        bleScanner.resetGlobalSniffer()
    }

    /// Pairs a device directly from the Global BLE Frame Inspector and jumps into its live Signal Monitor.
    public func pairEmitterFromInspector(_ record: SniffedBLEFrameRecord, customLabel: String? = nil) {
        let decoded = BLEManufacturerParser.decode(record.packet.manufacturerData)
        let mergedServices = Array(
            Set(record.packet.serviceUUIDs).union(record.packet.serviceDataHex.keys)
        ).sorted()
        let label = resolvedEnrollmentLabel(from: customLabel ?? record.packet.localName ?? "")

        let newFingerprint = TrackerFingerprint(
            label: label,
            iconName: TrackerFingerprint.defaultIconName,
            companyID: decoded?.companyID ?? DecodedManufacturerSignature.appleCompanyID,
            payloadType: decoded?.payloadType,
            payloadLength: decoded?.payloadLength,
            lastPayloadFingerprintHex: decoded?.rotatingPayloadHex,
            serviceUUIDs: mergedServices,
            hasExplicitManufacturerData: decoded != nil,
            advertisedLocalName: record.packet.localName,
            advertisedTxPowerLevel: record.packet.txPowerLevel,
            calibratedTxPowerAt1m: LogDistanceRadioModel.calibratedTxPowerAt1m(
                fromAdvertisedTxPower: record.packet.txPowerLevel
            ),
            enrolledRSSIAtPairing: record.packet.rssi,
            activeSessionPeripheralID: record.packet.peripheralID,
            lastSeenTimestamp: record.packet.timestamp
        )

        catalog.addOrUpdate(newFingerprint, selectImmediately: true)
        persistCatalog()
        isGlobalInspectorActive = false
        beginSignalMonitoring(trackerID: newFingerprint.id)
    }

    public func exportGlobalInspectorReport() -> String {
        var lines: [String] = []
        lines.append("=== PulseFind — Inspecteur Global des Trames BLE Reçues ===")
        lines.append("Date export : \(Date().formatted(date: .numeric, time: .standard))")
        lines.append("Filtre actif : \(globalSnifferFilter.rawValue)")
        lines.append("Bluetooth : \(globalBluetoothStateLabel) | Trames totales vues : \(globalTotalFramesSeen) | WHOOP/Mac filtrées : \(globalBlockedFramesCount)")
        lines.append("Émetteurs actifs détectés : \(globalActiveEmitters.count)")

        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"

        for record in globalActiveEmitters.prefix(20) {
            lines.append("==================================================")
            lines.append(
                String(
                    format: "Émetteur %@ (UUID %@) | %.0f dBm | %d trames reçues | Dernière à %@",
                    record.shortID,
                    record.packet.peripheralID.uuidString,
                    record.packet.rssi,
                    record.frameCountForEmitter,
                    formatter.string(from: record.receivedAt)
                )
            )
            lines.append(Self.formatInspectedFrameReport(record.inspected))
        }
        return lines.joined(separator: "\n")
    }

    public static func formatInspectedFrameReport(_ inspected: InspectedBLEFrame) -> String {
        var out: [String] = []
        out.append("Résumé : \(inspected.summaryTitle)")
        if let hexDump = inspected.indexedHexDump {
            out.append("Hexadécimal brut (\(inspected.totalManufacturerBytes) octets) :\n\(hexDump)")
        }
        out.append("Champs décodés :")
        for field in inspected.decodedFields {
            out.append("  • [\(field.byteRange)] \(field.label) = \(field.value)")
            out.append("      ↳ \(field.explanation)")
        }
        if !inspected.rawDictionaryLines.isEmpty {
            out.append("Dictionnaire brut CoreBluetooth (advertisementData) :")
            for pair in inspected.rawDictionaryLines {
                out.append("  • \(pair.key) : \(pair.value)")
            }
        }
        return out.joined(separator: "\n")
    }

    // MARK: - Active AR + BLE Localization (Arrow > 1 m, Distance-Only <= 1 m)

    public func beginLocatingSelectedTracker() {
        guard let activeTracker = selectedTracker else { return }
        stopAllSensors()

        engine = Self.makeEngine(for: activeTracker)
        handoffMachine = HybridTrackingStateMachine()
        proximityPolicy.reset()
        proximityGuidanceStage = .awaitingSignal
        isTrackerGATTConnected = false
        guidanceState = .awaitingSignal
        latestSmoothedRSSI = nil
        rssiTrendDBm = 0.0
        trackingMode = Constants.defaultCalibrationTrackingMode
        isSignalMonitorActive = false
        isGlobalInspectorActive = false
        isLocatingActive = true

        arPoseProvider.startWorldTracking(resetAnchors: true)
        startPoseReprojectionPipeline()
        startBLEPipeline()
        startGPSPipeline()
    }

    public func beginLocating(trackerID: UUID) {
        selectTracker(trackerID)
        beginLocatingSelectedTracker()
    }

    public func beginDemoLocalization() {
        isLocatingActive = true
        arPoseProvider.startWorldTracking(resetAnchors: true)
        toggleSyntheticWalkDemo()
    }

    public func stopLocalizationAndReturnHome() {
        stopAllSensors()
        isLocatingActive = false
        isTrackerGATTConnected = false
        proximityGuidanceStage = .awaitingSignal
        guidanceState = .awaitingSignal
        latestSmoothedRSSI = nil
        rssiTrendDBm = 0.0
    }

    public func stopAllSensors() {
        bleTask?.cancel()
        bleTask = nil
        signalMonitorTask?.cancel()
        signalMonitorTask = nil
        globalSnifferTask?.cancel()
        globalSnifferTask = nil
        poseTask?.cancel()
        poseTask = nil
        gpsTask?.cancel()
        gpsTask = nil
        enrollmentTask?.cancel()
        enrollmentTask = nil

        stopSimulation()
        bleScanner.stopAll()
        gpsSensor.stopUpdates()
        arPoseProvider.pause()
        haptics.stop()
    }

    public func resetRadarSession() {
        Task { @MainActor in
            await engine.reset()
            handoffMachine = HybridTrackingStateMachine()
            proximityPolicy.reset()
            proximityGuidanceStage = .awaitingSignal
            guidanceState = .awaitingSignal
            latestSmoothedRSSI = nil
            rssiTrendDBm = 0.0
            trackingMode = Constants.defaultCalibrationTrackingMode
            haptics.stop()
            arPoseProvider.startWorldTracking(resetAnchors: true)
            startPoseReprojectionPipeline()
        }
    }

    /// Opens Apple's native Find My app (`findmy://`) to trigger the final 80 dB acoustic ring.
    public func openAppleFindMyApp() {
        guard let url = URL(string: Constants.findMyAppURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - External GPS Coordinate Import (> 25 m)

    @discardableResult
    public func importSharedCoordinate(_ rawText: String, for trackerID: UUID? = nil) -> Bool {
        guard let targetID = trackerID ?? selectedTracker?.id else { return false }
        guard let parsedCoordinate = CoordinateShareParser.parse(rawText) else {
            importErrorMessage = "Aucune coordonnée GPS valide détectée. Collez un lien Apple Plans, Google Maps ou une paire latitude, longitude."
            return false
        }

        importErrorMessage = nil
        catalog.setTargetCoordinate(parsedCoordinate, for: targetID)
        persistCatalog()

        if isLocatingActive, selectedTracker?.id == targetID, let userCoordinate {
            trackingMode = handoffMachine.updateLocation(
                userCoordinate: userCoordinate,
                targetCoordinate: parsedCoordinate,
                userTrueHeading: userHeadingDegrees,
                now: ProcessInfo.processInfo.systemUptime
            )
        }
        return true
    }

    public func clearImportedCoordinate(for trackerID: UUID? = nil) {
        guard let targetID = trackerID ?? selectedTracker?.id else { return }
        catalog.setTargetCoordinate(nil, for: targetID)
        persistCatalog()
    }

    // MARK: - Synthetic Indoor Walk Demo

    public func toggleSyntheticWalkDemo() {
        if isSimulationRunning {
            stopSimulation()
            if selectedTracker != nil {
                startPoseReprojectionPipeline()
                startBLEPipeline()
            }
            return
        }

        bleTask?.cancel()
        bleTask = nil
        poseTask?.cancel()
        poseTask = nil
        bleScanner.stopAll()
        isSimulationRunning = true

        simulationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.engine.reset()
            self.handoffMachine = HybridTrackingStateMachine()

            let steps = SyntheticWalkSimulator.generateLWalk(
                origin: .zero,
                target: Constants.demoTargetPosition,
                firstLegMeters: Constants.demoFirstLegMeters,
                secondLegMeters: Constants.demoSecondLegMeters,
                stepSizeMeters: Constants.demoStepSizeMeters,
                gaussianSigmaDBm: Constants.demoGaussianSigmaDBm,
                seed: Constants.demoRandomSeed
            )

            for step in steps {
                if Task.isCancelled { break }
                let nextGuidance = await self.engine.ingest(
                    sample: step.sample,
                    cameraTransform: step.cameraTransform
                )
                let smoothedRSSI = await self.engine.currentSmoothedRSSI() ?? step.sample.rssi
                let liveDistance = await self.engine.currentLiveDistanceMeters()
                let trend = await self.engine.currentRSSITrendDBm()
                self.rssiTrendDBm = trend
                self.applyDomainUpdate(
                    guidance: nextGuidance,
                    smoothedRSSI: smoothedRSSI,
                    liveRadioDistance: liveDistance,
                    timestamp: step.sample.timestamp
                )
                try? await Task.sleep(for: Constants.demoStepInterval)
            }
            self.isSimulationRunning = false
        }
    }

    // MARK: - Sensor Pipelines & Private Helpers

    private func stopSimulation() {
        simulationTask?.cancel()
        simulationTask = nil
        isSimulationRunning = false
    }

    private func startGlobalSnifferPipeline() {
        globalSnifferTask?.cancel()
        let activeFilter = globalSnifferFilter

        globalSnifferTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let stream = self.bleScanner.globalSnifferStream(
                filter: activeFilter,
                minimumRSSI: -82.0
            )
            for await update in stream {
                if Task.isCancelled { break }
                self.globalBluetoothStateLabel = update.bluetoothStateLabel
                guard !self.isGlobalInspectorPaused else { continue }

                self.globalTotalFramesSeen = update.totalValidFramesSeen
                self.globalBlockedFramesCount = update.blockedWearableAndMacFrames
                self.globalActiveEmitters = update.activeEmitters

                if let record = update.latestRecord {
                    self.globalRecentFrames.insert(record, at: 0)
                    if self.globalRecentFrames.count > Constants.maxStoredSignalEvents {
                        self.globalRecentFrames.removeLast(
                            self.globalRecentFrames.count - Constants.maxStoredSignalEvents
                        )
                    }
                }
            }
        }
    }

    private func startSignalMonitorPipeline() {
        signalMonitorTask?.cancel()
        guard let activeTracker = selectedTracker else { return }
        let excludedIDs = catalog.excludedPeripheralIDs(except: activeTracker.id)
        let excludedPayloads = catalog.excludedPayloadHexes(except: activeTracker.id)
        let includeCandidates = includeNearbyDiagnosticCandidates

        signalMonitorTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let stream = self.bleScanner.signalMonitorStream(
                for: activeTracker,
                excludedPeripheralIDs: excludedIDs,
                excludedPayloadHexes: excludedPayloads,
                includeNearbyDiagnosticCandidates: includeCandidates
            )
            for await update in stream {
                if Task.isCancelled { break }
                self.bleHardwareDiagnostics = update.hardwareDiagnostics

                if !self.isSignalStreamPaused {
                    self.signalSessionStats = update.stats
                    if let event = update.event {
                        self.receivedSignalEvents.insert(event, at: 0)
                        if self.receivedSignalEvents.count > Constants.maxStoredSignalEvents {
                            self.receivedSignalEvents.removeLast(
                                self.receivedSignalEvents.count - Constants.maxStoredSignalEvents
                            )
                        }
                        if event.matchKind.isConfirmedPairedTracker {
                            self.lastEventFlashToken &+= 1
                            self.persistRotatedFingerprintIfNeeded(update.updatedFingerprint)
                        }
                    }
                }
            }
        }
    }

    private func startPoseReprojectionPipeline() {
        poseTask?.cancel()
        poseTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for await pose in self.arPoseProvider.poseStream() {
                if Task.isCancelled || self.isSimulationRunning { break }
                let reprojected = await self.engine.reproject(cameraTransform: pose)
                guard reprojected != .awaitingSignal else { continue }
                self.guidanceState = reprojected
                if case let .tracking(newDirection, _, newDistance, newConfidence) = reprojected,
                   case let .directionalArrow(_, _, _, existingTrend) = self.proximityGuidanceStage {
                    self.proximityGuidanceStage = .directionalArrow(
                        directionInCameraSpace: newDirection,
                        distanceMeters: newDistance,
                        confidence: newConfidence,
                        trend: existingTrend
                    )
                }
            }
        }
    }

    private func startBLEPipeline() {
        bleTask?.cancel()
        guard let activeTracker = selectedTracker else { return }
        let excludedIDs = catalog.excludedPeripheralIDs(except: activeTracker.id)
        let excludedPayloads = catalog.excludedPayloadHexes(except: activeTracker.id)

        bleTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let stream = self.bleScanner.sampleStream(
                matching: activeTracker,
                excludedPeripheralIDs: excludedIDs,
                excludedPayloadHexes: excludedPayloads
            )
            for await tracked in stream {
                if Task.isCancelled { break }
                self.isTrackerGATTConnected = tracked.isGATTConnected
                self.persistRotatedFingerprintIfNeeded(tracked.updatedFingerprint)

                let resolvedTransform: simd_float4x4
                if let liveTransform = await self.arPoseProvider.poseStore.read() {
                    resolvedTransform = liveTransform
                } else if !self.arPoseProvider.isWorldTrackingSupported {
                    resolvedTransform = matrix_identity_float4x4
                } else {
                    continue
                }

                let nextGuidance = await self.engine.ingest(
                    sample: tracked.sample,
                    cameraTransform: resolvedTransform
                )
                let smoothedRSSI = await self.engine.currentSmoothedRSSI() ?? tracked.sample.rssi
                let liveDistance = await self.engine.currentLiveDistanceMeters()
                let trend = await self.engine.currentRSSITrendDBm()
                self.rssiTrendDBm = trend
                self.applyDomainUpdate(
                    guidance: nextGuidance,
                    smoothedRSSI: smoothedRSSI,
                    liveRadioDistance: liveDistance,
                    timestamp: tracked.sample.timestamp
                )
            }
        }
    }

    private func startGPSPipeline() {
        gpsTask?.cancel()
        gpsTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for await snapshot in self.gpsSensor.updates() {
                if Task.isCancelled { break }
                self.userHeadingDegrees = snapshot.headingDegrees
                guard let coordinate = snapshot.coordinate else { continue }

                self.userCoordinate = coordinate
                if let targetCoordinate = self.targetCoordinate {
                    self.trackingMode = self.handoffMachine.updateLocation(
                        userCoordinate: coordinate,
                        targetCoordinate: targetCoordinate,
                        userTrueHeading: snapshot.headingDegrees,
                        now: snapshot.timestamp
                    )
                }
            }
        }
    }

    private func applyDomainUpdate(
        guidance: RadarGuidanceState,
        smoothedRSSI: Double,
        liveRadioDistance: Float?,
        timestamp: TimeInterval
    ) {
        guidanceState = guidance
        latestSmoothedRSSI = smoothedRSSI

        proximityGuidanceStage = proximityPolicy.evaluate(
            guidanceState: guidance,
            liveRadioDistanceMeters: liveRadioDistance,
            rssiTrendDBm: rssiTrendDBm
        )

        let fallbackGPS: HybridTrackingStateMachine.GPSFallbackContext?
        if let userCoordinate, let targetCoordinate {
            fallbackGPS = (userCoordinate, targetCoordinate, userHeadingDegrees)
        } else {
            fallbackGPS = nil
        }

        trackingMode = handoffMachine.ingestBLERadarUpdate(
            smoothedRSSI: smoothedRSSI,
            guidance: guidance,
            timestamp: timestamp,
            fallbackGPS: fallbackGPS
        )

        switch proximityGuidanceStage {
        case let .directionalArrow(_, distanceMeters, confidence, _):
            haptics.update(with: HapticPulseProfile(distanceMeters: distanceMeters, confidence: confidence))
        case let .closeRangeDistanceOnly(distanceMeters, _):
            haptics.update(with: HapticPulseProfile(distanceMeters: distanceMeters, confidence: 0.90))
        default:
            haptics.stop()
        }
    }

    private func persistRotatedFingerprintIfNeeded(_ updatedFingerprint: TrackerFingerprint) {
        guard updatedFingerprint != selectedTracker else { return }
        catalog.addOrUpdate(updatedFingerprint, selectImmediately: false)
        persistCatalog()
    }

    private func persistCatalog() {
        catalogStore.saveCatalog(catalog)
    }

    private func resolvedEnrollmentLabel(from rawLabel: String) -> String {
        let trimmed = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "Tracker UGREEN #\(catalog.trackers.count + 1)"
        }
        return trimmed
    }

    private static func makeEngine(for tracker: TrackerFingerprint?) -> TrilaterationEngine {
        TrilaterationEngine(
            particleCount: Constants.particleCount,
            txPowerAt1m: tracker?.calibratedTxPowerAt1m ?? LogDistanceRadioModel.defaultTxPowerAt1m,
            pathLossExponent: LogDistanceRadioModel.defaultPathLossExponent,
            rfSigma: Constants.rfSigmaDBm
        )
    }
}
