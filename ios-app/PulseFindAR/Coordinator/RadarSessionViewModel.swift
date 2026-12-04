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
    private static let catalogStorageKey = "com.kiwi.tracker.catalog.v2"
    private static let legacyFingerprintStorageKey = "com.kiwi.tracker.enrolledFingerprint"

    public let arPoseProvider = ARKitPoseProvider()
    private let bleScanner = BLETrackerScanner()
    private let gpsSensor = GPSHeadingSensor()
    private let haptics = ProximityHapticController()

    private var engine: TrilaterationEngine
    private var handoffMachine = HybridTrackingStateMachine()

    private var bleTask: Task<Void, Never>?
    private var gpsTask: Task<Void, Never>?
    private var enrollmentTask: Task<Void, Never>?
    private var simulationTask: Task<Void, Never>?

    public private(set) var catalog: TrackerCatalog
    public private(set) var isLocatingActive: Bool = false

    public private(set) var userCoordinate: GeoCoordinate?
    public private(set) var userHeadingDegrees: Double = 0.0

    public private(set) var guidanceState: RadarGuidanceState = .awaitingSignal
    public private(set) var trackingMode: TrackingMode = .bleCalibrationWalk(
        walkedMeters: 0,
        requiredMeters: 1.5,
        smoothedRSSI: -95.0
    )
    public private(set) var latestSmoothedRSSI: Double?
    public private(set) var enrollmentStatus: ProximityEnrollmentStatus = .waitingForCloseProximity(strongestRSSI: nil)
    public private(set) var isSimulationRunning: Bool = false
    public var importErrorMessage: String?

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

    public init() {
        let loadedCatalog = Self.loadSavedCatalog()
        self.catalog = loadedCatalog
        let txPower = loadedCatalog.selectedTracker?.calibratedTxPowerAt1m ?? -59.0
        self.engine = TrilaterationEngine(
            particleCount: 400,
            txPowerAt1m: txPower,
            pathLossExponent: 2.6,
            rfSigma: 4.5
        )
    }

    // MARK: - Step 1 & 2: Multi-Tracker Pairing & Selection

    public func selectTracker(_ trackerID: UUID) {
        catalog.select(trackerID: trackerID)
        Self.saveCatalog(catalog)
    }

    public func deleteTracker(_ trackerID: UUID) {
        if isLocatingActive && selectedTracker?.id == trackerID {
            stopLocalizationAndReturnHome()
        }
        catalog.remove(trackerID: trackerID)
        Self.saveCatalog(catalog)
    }

    public func renameTracker(_ trackerID: UUID, newLabel: String, newIconName: String) {
        catalog.rename(trackerID: trackerID, newLabel: newLabel, newIconName: newIconName)
        Self.saveCatalog(catalog)
    }

    public func pairedTrackerName(matching peripheralID: UUID) -> String? {
        catalog.trackers.first(where: { $0.activeSessionPeripheralID == peripheralID })?.label
    }

    public func startProximityEnrollment(label: String, iconName: String) {
        bleTask?.cancel()
        bleTask = nil
        enrollmentTask?.cancel()
        enrollmentStatus = .waitingForCloseProximity(strongestRSSI: nil)

        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Tracker UGREEN #\(catalog.trackers.count + 1)"
            : label.trimmingCharacters(in: .whitespacesAndNewlines)

        let excludedIDs = catalog.excludedPeripheralIDs()

        enrollmentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let stream = self.bleScanner.enrollmentStream(
                trackerLabel: cleanLabel,
                iconName: iconName,
                excludedPeripheralIDs: excludedIDs
            )
            for await status in stream {
                if Task.isCancelled { break }
                self.enrollmentStatus = status
                if case let .enrolled(newFingerprint) = status {
                    self.catalog.addOrUpdate(newFingerprint, selectImmediately: true)
                    Self.saveCatalog(self.catalog)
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

    // MARK: - Step 3: Active AR + BLE Localization ("Localiser")

    public func beginLocatingSelectedTracker() {
        guard let active = selectedTracker else { return }
        stopSimulation()
        engine = TrilaterationEngine(
            particleCount: 400,
            txPowerAt1m: active.calibratedTxPowerAt1m,
            pathLossExponent: 2.6,
            rfSigma: 4.5
        )
        handoffMachine = HybridTrackingStateMachine()
        guidanceState = .awaitingSignal
        latestSmoothedRSSI = nil
        trackingMode = .bleCalibrationWalk(walkedMeters: 0, requiredMeters: 1.5, smoothedRSSI: -95.0)
        isLocatingActive = true

        arPoseProvider.startWorldTracking(resetAnchors: true)
        startBLEPipeline()
        startGPSPipeline()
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

    // MARK: - Per-Tracker GPS Import (> 25 m)

    @discardableResult
    public func importSharedCoordinate(_ rawText: String, for trackerID: UUID? = nil) -> Bool {
        guard let targetID = trackerID ?? selectedTracker?.id else { return false }
        guard let parsed = CoordinateShareParser.parse(rawText) else {
            importErrorMessage = "Aucune coordonnée GPS valide détectée. Collez un lien Apple Plans, Google Maps ou une paire latitude, longitude."
            return false
        }
        importErrorMessage = nil
        catalog.setTargetCoordinate(parsed, for: targetID)
        Self.saveCatalog(catalog)

        if isLocatingActive, selectedTracker?.id == targetID, let userCoord = userCoordinate {
            trackingMode = handoffMachine.updateLocation(
                userCoordinate: userCoord,
                targetCoordinate: parsed,
                userTrueHeading: userHeadingDegrees,
                now: ProcessInfo.processInfo.systemUptime
            )
        }
        return true
    }

    public func clearImportedCoordinate(for trackerID: UUID? = nil) {
        guard let targetID = trackerID ?? selectedTracker?.id else { return }
        catalog.setTargetCoordinate(nil, for: targetID)
        Self.saveCatalog(catalog)
    }

    /// Opens Apple's native Find My app (`findmy://`) to trigger the final 80 dB acoustic ring.
    public func openAppleFindMyApp() {
        guard let url = URL(string: "findmy://") else { return }
        UIApplication.shared.open(url)
    }

    /// Runs a synthetic indoor L-walk converging down to < 1.0 m so the full UI can be verified without walking.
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

            let demoTarget = simd_float3(2.3, -0.1, -2.2)
            let steps = SyntheticWalkSimulator.generateLWalk(
                origin: .zero,
                target: demoTarget,
                firstLegMeters: 2.1,
                secondLegMeters: 1.9,
                stepSizeMeters: 0.08,
                gaussianSigmaDBm: 2.8,
                seed: 0x2026_ABCD
            )

            for step in steps {
                if Task.isCancelled { break }
                let state = await self.engine.ingest(
                    sample: step.sample,
                    cameraTransform: step.cameraTransform
                )
                let smoothed = await self.engine.currentSmoothedRSSI() ?? step.sample.rssi
                self.applyDomainUpdate(guidance: state, smoothedRSSI: smoothed, timestamp: step.sample.timestamp)
                try? await Task.sleep(nanoseconds: 140_000_000)
            }
            self.isSimulationRunning = false
        }
    }

    private func stopSimulation() {
        simulationTask?.cancel()
        simulationTask = nil
        isSimulationRunning = false
    }

    private func startBLEPipeline() {
        bleTask?.cancel()
        guard let activeTracker = selectedTracker else { return }
        let excludedIDs = catalog.excludedPeripheralIDs(except: activeTracker.id)

        bleTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let stream = self.bleScanner.sampleStream(
                matching: activeTracker,
                excludedPeripheralIDs: excludedIDs
            )
            for await tracked in stream {
                if Task.isCancelled { break }
                // Persist MAC/payload rotation updates seamlessly
                if tracked.updatedFingerprint != self.selectedTracker {
                    self.catalog.addOrUpdate(tracked.updatedFingerprint, selectImmediately: false)
                    Self.saveCatalog(self.catalog)
                }

                let cameraTransform = await self.arPoseProvider.poseStore.read()
                let nextGuidance = await self.engine.ingest(
                    sample: tracked.sample,
                    cameraTransform: cameraTransform
                )
                let smoothed = await self.engine.currentSmoothedRSSI() ?? tracked.sample.rssi
                self.applyDomainUpdate(
                    guidance: nextGuidance,
                    smoothedRSSI: smoothed,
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
                if let coord = snapshot.coordinate {
                    self.userCoordinate = coord
                    if let target = self.targetCoordinate {
                        self.trackingMode = self.handoffMachine.updateLocation(
                            userCoordinate: coord,
                            targetCoordinate: target,
                            userTrueHeading: snapshot.headingDegrees,
                            now: snapshot.timestamp
                        )
                    }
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

        let fallbackGPS: (user: GeoCoordinate, target: GeoCoordinate, heading: Double)?
        if let user = userCoordinate, let target = targetCoordinate {
            fallbackGPS = (user, target, userHeadingDegrees)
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

    private static func loadSavedCatalog() -> TrackerCatalog {
        if let data = UserDefaults.standard.data(forKey: catalogStorageKey),
           let decoded = try? JSONDecoder().decode(TrackerCatalog.self, from: data) {
            return decoded
        }
        // Migrate legacy v1 tracker only if it was genuinely enrolled on hardware
        if let legacyData = UserDefaults.standard.data(forKey: legacyFingerprintStorageKey),
           let legacy = try? JSONDecoder().decode(TrackerFingerprint.self, from: legacyData),
           legacy.activeSessionPeripheralID != nil {
            let migrated = TrackerCatalog(trackers: [legacy], selectedTrackerID: legacy.id)
            saveCatalog(migrated)
            return migrated
        }
        return TrackerCatalog()
    }

    private static func saveCatalog(_ catalog: TrackerCatalog) {
        guard let data = try? JSONEncoder().encode(catalog) else { return }
        UserDefaults.standard.set(data, forKey: catalogStorageKey)
    }
}
