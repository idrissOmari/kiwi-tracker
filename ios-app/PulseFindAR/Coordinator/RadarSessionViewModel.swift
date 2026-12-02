import Foundation
import Observation
import SpatialRadarCore
import UIKit
import simd

/// Main UI coordinator bridging hardware sensor streams to the isolated `TrilaterationEngine` actor.
@Observable
@MainActor
public final class RadarSessionViewModel {
    private static let fingerprintStorageKey = "com.kiwi.tracker.enrolledFingerprint"
    private static let targetCoordStorageKey = "com.kiwi.tracker.targetCoordinate"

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

    public private(set) var enrolledFingerprint: TrackerFingerprint
    public private(set) var targetCoordinate: GeoCoordinate?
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

    public var isCloseRangeFindMyReady: Bool {
        guard case let .tracking(_, _, distanceMeters, confidence) = guidanceState else {
            return false
        }
        return HapticPulseProfile(distanceMeters: distanceMeters, confidence: confidence).isCloseRangeFindMyReady
    }

    public init() {
        let savedFingerprint = Self.loadSavedFingerprint() ?? .ugreenFineTrackDefault()
        self.enrolledFingerprint = savedFingerprint
        self.targetCoordinate = Self.loadSavedCoordinate()
        self.engine = TrilaterationEngine(
            particleCount: 400,
            txPowerAt1m: savedFingerprint.calibratedTxPowerAt1m,
            pathLossExponent: 2.6,
            rfSigma: 4.5
        )
    }

    public func startLiveTracking() {
        stopSimulation()
        arPoseProvider.startWorldTracking()
        startBLEPipeline()
        startGPSPipeline()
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

    public func startProximityEnrollment(label: String) {
        bleTask?.cancel()
        bleTask = nil
        enrollmentTask?.cancel()
        enrollmentStatus = .waitingForCloseProximity(strongestRSSI: nil)

        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "UGREEN FineTrack"
            : label.trimmingCharacters(in: .whitespacesAndNewlines)

        enrollmentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let stream = self.bleScanner.enrollmentStream(trackerLabel: cleanLabel)
            for await status in stream {
                if Task.isCancelled { break }
                self.enrollmentStatus = status
                if case let .enrolled(newFingerprint) = status {
                    self.applyEnrolledFingerprint(newFingerprint)
                    break
                }
            }
        }
    }

    public func cancelProximityEnrollment() {
        enrollmentTask?.cancel()
        enrollmentTask = nil
        startBLEPipeline()
    }

    @discardableResult
    public func importSharedCoordinate(_ rawText: String) -> Bool {
        guard let parsed = CoordinateShareParser.parse(rawText) else {
            importErrorMessage = "Aucune coordonnée GPS valide détectée. Collez un lien Apple Plans, Google Maps ou une paire latitude, longitude."
            return false
        }
        importErrorMessage = nil
        targetCoordinate = parsed
        Self.saveCoordinate(parsed)
        if let userCoord = userCoordinate {
            trackingMode = handoffMachine.updateLocation(
                userCoordinate: userCoord,
                targetCoordinate: parsed,
                userTrueHeading: userHeadingDegrees,
                now: ProcessInfo.processInfo.systemUptime
            )
        }
        return true
    }

    public func clearImportedCoordinate() {
        targetCoordinate = nil
        UserDefaults.standard.removeObject(forKey: Self.targetCoordStorageKey)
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
            startLiveTracking()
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

    private func applyEnrolledFingerprint(_ fingerprint: TrackerFingerprint) {
        enrolledFingerprint = fingerprint
        Self.saveFingerprint(fingerprint)
        engine = TrilaterationEngine(
            particleCount: 400,
            txPowerAt1m: fingerprint.calibratedTxPowerAt1m,
            pathLossExponent: 2.6,
            rfSigma: 4.5
        )
        startBLEPipeline()
    }

    private func startBLEPipeline() {
        bleTask?.cancel()
        let fingerprint = enrolledFingerprint
        bleTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let stream = self.bleScanner.sampleStream(matching: fingerprint)
            for await sample in stream {
                if Task.isCancelled { break }
                let cameraTransform = await self.arPoseProvider.poseStore.read()
                let nextGuidance = await self.engine.ingest(
                    sample: sample,
                    cameraTransform: cameraTransform
                )
                let smoothed = await self.engine.currentSmoothedRSSI() ?? sample.rssi
                self.applyDomainUpdate(
                    guidance: nextGuidance,
                    smoothedRSSI: smoothed,
                    timestamp: sample.timestamp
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

    private static func loadSavedFingerprint() -> TrackerFingerprint? {
        guard let data = UserDefaults.standard.data(forKey: fingerprintStorageKey) else { return nil }
        return try? JSONDecoder().decode(TrackerFingerprint.self, from: data)
    }

    private static func saveFingerprint(_ fingerprint: TrackerFingerprint) {
        guard let data = try? JSONEncoder().encode(fingerprint) else { return }
        UserDefaults.standard.set(data, forKey: fingerprintStorageKey)
    }

    private static func loadSavedCoordinate() -> GeoCoordinate? {
        guard let data = UserDefaults.standard.data(forKey: targetCoordStorageKey) else { return nil }
        return try? JSONDecoder().decode(GeoCoordinate.self, from: data)
    }

    private static func saveCoordinate(_ coordinate: GeoCoordinate) {
        guard let data = try? JSONEncoder().encode(coordinate) else { return }
        UserDefaults.standard.set(data, forKey: targetCoordStorageKey)
    }
}
