import Foundation
import Observation
import SpatialRadarCore
import UIKit
import simd

/// Main UI coordinator managing:
/// 1. Multi-tracker pairing & catalog persistence (`TrackerCatalog`)
/// 2. Tracker selection
/// 3. Active ARKit + BLE + GPS localization session when the user taps "Localiser"
@Observable
@MainActor
public final class RadarSessionViewModel {
    private enum Constants {
        static let particleCount: Int = 400
        static let rfSigmaDBm: Double = 4.5
        static let requiredCalibrationMeters: Float = 1.5
        static let initialCalibrationRSSI: Double = -95.0
        static let findMyAppURLString = "findmy://"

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

    private var bleTask: Task<Void, Never>?
    private var gpsTask: Task<Void, Never>?
    private var enrollmentTask: Task<Void, Never>?
    private var simulationTask: Task<Void, Never>?

    // MARK: - Observable State

    public private(set) var catalog: TrackerCatalog
    public private(set) var isLocatingActive: Bool = false

    public private(set) var userCoordinate: GeoCoordinate?
    public private(set) var userHeadingDegrees: Double = 0.0

    public private(set) var guidanceState: RadarGuidanceState = .awaitingSignal
    public private(set) var trackingMode: TrackingMode = Constants.defaultCalibrationTrackingMode
    public private(set) var latestSmoothedRSSI: Double?
    public private(set) var enrollmentStatus: ProximityEnrollmentStatus = .waitingForCloseProximity(closestCandidate: nil)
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
        if isLocatingActive && selectedTracker?.id == trackerID {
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
        enrollmentTask?.cancel()
        enrollmentStatus = .waitingForCloseProximity(closestCandidate: nil)

        let resolvedLabel = resolvedEnrollmentLabel(from: label)
        let excludedIDs = catalog.excludedPeripheralIDs()
        let excludedPayloads = catalog.excludedPayloadHexes()

        enrollmentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let stream = self.bleScanner.enrollmentStream(
                trackerLabel: resolvedLabel,
                iconName: iconName,
                excludedPeripheralIDs: excludedIDs,
                excludedPayloadHexes: excludedPayloads
            )
            for await status in stream {
                if Task.isCancelled { break }
                self.enrollmentStatus = status
                if case let .enrolled(newFingerprint) = status {
                    self.catalog.addOrUpdate(newFingerprint, selectImmediately: true)
                    self.persistCatalog()
                    break
                }
            }
        }
    }

    public func cancelProximityEnrollment() {
        enrollmentTask?.cancel()
        enrollmentTask = nil
        bleScanner.stopAll()
        if isLocatingActive {
            startBLEPipeline()
        }
    }

    // MARK: - Active AR + BLE Localization ("Localiser")

    public func beginLocatingSelectedTracker() {
        guard let activeTracker = selectedTracker else { return }
        stopSimulation()

        engine = Self.makeEngine(for: activeTracker)
        handoffMachine = HybridTrackingStateMachine()
        guidanceState = .awaitingSignal
        latestSmoothedRSSI = nil
        trackingMode = Constants.defaultCalibrationTrackingMode
        isLocatingActive = true

        arPoseProvider.startWorldTracking(resetAnchors: true)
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
        guidanceState = .awaitingSignal
        latestSmoothedRSSI = nil
    }

    public func stopAllSensors() {
        bleTask?.cancel()
        bleTask = nil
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
            guidanceState = .awaitingSignal
            latestSmoothedRSSI = nil
            haptics.stop()
            arPoseProvider.startWorldTracking(resetAnchors: true)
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

    /// Runs a synthetic indoor L-walk converging down to `< 1.0 m` so the full UI can be verified without walking.
    public func toggleSyntheticWalkDemo() {
        if isSimulationRunning {
            stopSimulation()
            if selectedTracker != nil {
                startBLEPipeline()
            }
            return
        }

        bleTask?.cancel()
        bleTask = nil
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
                self.applyDomainUpdate(
                    guidance: nextGuidance,
                    smoothedRSSI: smoothedRSSI,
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
                self.persistRotatedFingerprintIfNeeded(tracked.updatedFingerprint)

                let cameraTransform = await self.arPoseProvider.poseStore.read()
                let nextGuidance = await self.engine.ingest(
                    sample: tracked.sample,
                    cameraTransform: cameraTransform
                )
                let smoothedRSSI = await self.engine.currentSmoothedRSSI() ?? tracked.sample.rssi
                self.applyDomainUpdate(
                    guidance: nextGuidance,
                    smoothedRSSI: smoothedRSSI,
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
        timestamp: TimeInterval
    ) {
        guidanceState = guidance
        latestSmoothedRSSI = smoothedRSSI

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

        if case let .tracking(_, _, distanceMeters, confidence) = guidance {
            haptics.update(with: HapticPulseProfile(distanceMeters: distanceMeters, confidence: confidence))
        } else {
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
