import Foundation
import simd
import Testing
@testable import SpatialRadarCore

@Suite("TrilaterationEngine & KalmanFilter1D Monte-Carlo Validation")
struct TrilaterationEngineTests {

    @Test("Rejects invalid BLE sentinel RSSI values (127, >= 0, < -105 dBm)")
    func rejectsInvalidRSSISentinels() async {
        let engine = TrilaterationEngine(randomSeed: 101)
        let transform = SyntheticWalkSimulator.makeCameraTransform(position: .zero)

        let sentinel127 = await engine.ingest(sample: RSSISample(rssi: 127, timestamp: 1.0), cameraTransform: transform)
        let zeroRSSI = await engine.ingest(sample: RSSISample(rssi: 0, timestamp: 1.1), cameraTransform: transform)
        let positiveRSSI = await engine.ingest(sample: RSSISample(rssi: 4, timestamp: 1.2), cameraTransform: transform)
        let tooWeakRSSI = await engine.ingest(sample: RSSISample(rssi: -108, timestamp: 1.3), cameraTransform: transform)

        #expect(sentinel127 == .awaitingSignal)
        #expect(zeroRSSI == .awaitingSignal)
        #expect(positiveRSSI == .awaitingSignal)
        #expect(tooWeakRSSI == .awaitingSignal)
    }

    @Test("Enforces Calibration Walk guard-rail (< 1.5 m walked never emits directional arrow)")
    func enforcesCalibrationWalkGuardRail() async {
        let engine = TrilaterationEngine(randomSeed: 202)
        let target = simd_float3(2.5, 0.0, -2.0)

        // Walk only 1.1 meters along +X (< 1.5 m required baseline)
        for stepIndex in 0...11 {
            let x = Float(stepIndex) * 0.10
            let pos = simd_float3(x, 0, 0)
            let expectedRSSI = LogDistanceRadioModel.expectedRSSI(distanceMeters: simd_distance(pos, target))
            let state = await engine.ingest(
                sample: RSSISample(rssi: expectedRSSI, timestamp: Double(stepIndex) * 0.2),
                cameraTransform: SyntheticWalkSimulator.makeCameraTransform(position: pos)
            )
            switch state {
            case let .calibratingWalk(walkedMeters, requiredMeters):
                #expect(requiredMeters == 1.5)
                #expect(walkedMeters < 1.5)
            default:
                Issue.record("Expected .calibratingWalk while baseline < 1.5m, got \(state)")
            }
        }
    }

    @Test("KalmanFilter1D adapts process noise to fast walking steps")
    func kalmanDynamicProcessNoiseTracksFastApproach() {
        var stationaryFilter = KalmanFilter1D()
        var walkingFilter = KalmanFilter1D()

        _ = stationaryFilter.update(measurement: -75.0, cameraStepMeters: 0)
        _ = walkingFilter.update(measurement: -75.0, cameraStepMeters: 0)

        // Sudden legitimate jump to -58 dBm while stepping 0.8 m closer
        let stationaryOut = stationaryFilter.update(measurement: -58.0, cameraStepMeters: 0.0)
        let walkingOut = walkingFilter.update(measurement: -58.0, cameraStepMeters: 0.8)

        #expect(walkingOut > stationaryOut)
        #expect(abs(walkingOut - (-58.0)) < abs(stationaryOut - (-58.0)))
    }

    @Test("Converges within < 1.8m on 4m L-walk around virtual target (3.5, 0.0, -2.8) under ±3.5 dBm Gaussian noise")
    func convergesOnMandatoryFourMeterLWalk() async {
        let target = simd_float3(3.5, 0.0, -2.8)
        let engine = TrilaterationEngine(
            particleCount: 400,
            txPowerAt1m: -59.0,
            pathLossExponent: 2.6,
            rfSigma: 4.5,
            randomSeed: 0x51A7_1A10
        )

        let trajectory = SyntheticWalkSimulator.generateLWalk(
            origin: .zero,
            target: target,
            firstLegMeters: 2.0,
            secondLegMeters: 2.0,
            stepSizeMeters: 0.05,
            gaussianSigmaDBm: 3.5,
            seed: 0xBEEF_2026
        )

        var finalState: RadarGuidanceState = .awaitingSignal
        for step in trajectory {
            finalState = await engine.ingest(sample: step.sample, cameraTransform: step.cameraTransform)
        }

        guard case let .tracking(directionInCameraSpace, worldEstimate, distanceMeters, confidence) = finalState else {
            Issue.record("Expected .tracking at the end of 4m L-walk, got \(finalState)")
            return
        }

        let finalErrorMeters = simd_distance(worldEstimate, target)
        #expect(finalErrorMeters < 1.8, "Expected 3D estimation error < 1.8m, got \(finalErrorMeters)m")
        #expect(confidence >= 0.45)
        #expect(distanceMeters > 0.2)
        #expect(abs(simd_length(directionInCameraSpace) - 1.0) < 0.01)
    }

    @Test("Converges within < 1.5m on circular walk with ±4.0 dBm noise and multipath dips, projecting valid camera-space arrow")
    func convergesOnCircularMultipathWalkAndProjectsCameraArrow() async {
        let target = simd_float3(0.6, 0.1, -0.4)
        let engine = TrilaterationEngine(
            particleCount: 400,
            txPowerAt1m: -59.0,
            pathLossExponent: 2.6,
            rfSigma: 4.5,
            randomSeed: 0xA11C_E999
        )

        let trajectory = SyntheticWalkSimulator.generateCircularWalk(
            orbitCenter: .zero,
            radiusMeters: 3.0,
            arcRadians: 1.7 * .pi,
            sampleCount: 75,
            target: target,
            gaussianSigmaDBm: 4.0,
            includeMultipathDips: true,
            seed: 0x7777_8888
        )

        var finalState: RadarGuidanceState = .awaitingSignal
        for step in trajectory {
            finalState = await engine.ingest(sample: step.sample, cameraTransform: step.cameraTransform)
        }

        guard case let .tracking(directionInCameraSpace, worldEstimate, _, confidence) = finalState,
              let lastStep = trajectory.last else {
            Issue.record("Expected .tracking at the end of circular walk, got \(finalState)")
            return
        }

        let estimationError = simd_distance(worldEstimate, target)
        #expect(estimationError < 1.5, "Expected circular walk error < 1.5m, got \(estimationError)m")
        #expect(confidence >= 0.45)

        // Verify camera-space direction aligns with true vector to target
        let worldToCam = simd_inverse(lastStep.cameraTransform)
        let trueLocal4 = worldToCam * simd_float4(target, 1.0)
        let trueDirectionInCam = simd_normalize(simd_float3(trueLocal4.x, trueLocal4.y, trueLocal4.z))
        let cosineSimilarity = simd_dot(directionInCameraSpace, trueDirectionInCam)
        #expect(cosineSimilarity > 0.85, "Arrow direction cosine similarity too low: \(cosineSimilarity)")
    }

    @Test("HapticPulseProfile clamps interval and flags close-range Find My ring trigger")
    func hapticPulseProfileMatchesSpecification() {
        let farProfile = HapticPulseProfile(distanceMeters: 10.0, confidence: 0.55)
        #expect(farProfile.intervalSeconds == 1.2)
        #expect(!farProfile.isCloseRangeFindMyReady)

        let closeProfile = HapticPulseProfile(distanceMeters: 0.5, confidence: 0.80)
        #expect(closeProfile.intervalSeconds == 0.12)
        #expect(closeProfile.isCloseRangeFindMyReady)
    }
}
