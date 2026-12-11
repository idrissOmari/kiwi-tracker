import Foundation
import simd

/// 3D Sequential Monte-Carlo (Particle Filter) engine estimating a BLE emitter's world position
/// by fusing live smoothed RSSI measurements with 6DoF ARKit camera poses.
public actor TrilaterationEngine {
    private struct Particle: Sendable {
        var position: simd_float3
        var weight: Double
    }

    private enum Constants {
        static let minimumParticleCount: Int = 32
        static let requiredBaselineMeters: Float = 1.5
        static let minimumConfidenceForLock: Float = 0.45

        /// Spread <= 0.8 m maps to confidence 1.0; spread >= 4.5 m (0.8 + 3.7) maps to confidence 0.0.
        static let tightSpreadMeters: Float = 0.8
        static let spreadConfidenceSpanMeters: Float = 3.7

        static let seedingRadiusRangeMeters: ClosedRange<Float> = 0.4...14.0
        static let seedingVerticalRangeMeters: ClosedRange<Float> = -1.4...1.8

        static let minimumAnchorSpacingMeters: Float = 0.20
        static let maxTrajectoryAnchors: Int = 40

        static let effectiveSampleRatioThreshold: Double = 0.50
        static let explorerParticleFraction: Double = 0.06
        static let movedTargetMismatchThresholdDBm: Double = 8.5
        static let consecutiveMismatchesBeforeRelock: Int = 3
        static let relockInjectionFraction: Double = 0.55

        static let minimumParticleLikelihood: Double = 1e-12
        static let horizontalResampleJitterMeters: ClosedRange<Float> = -0.09...0.09
        static let verticalResampleJitterMeters: ClosedRange<Float> = -0.05...0.05

        static let forwardCameraAxis = simd_float3(0, 0, -1)
        static let minimumDirectionVectorLength: Float = 0.001
    }

    private let particleCount: Int
    private let txPowerAt1m: Double
    private let pathLossExponent: Double
    private let rfSigma: Double
    private let initialSeed: UInt64?

    private var particles: [Particle] = []
    private var kalman = KalmanFilter1D()
    private var anchorPoints: [simd_float3] = []
    private var lastCameraPosition: simd_float3?
    private var lastValidEstimate: (centroid: simd_float3, confidence: Float, liveRadioDistance: Float)?
    private var consecutiveResidualMismatches: Int = 0
    private var slowRSSIBaseline: Double?
    private var latestRSSITrend: Double = 0.0
    private var seededRNG: SplitMix64?

    public init(
        particleCount: Int = 400,
        txPowerAt1m: Double = LogDistanceRadioModel.defaultTxPowerAt1m,
        pathLossExponent: Double = LogDistanceRadioModel.defaultPathLossExponent,
        rfSigma: Double = 4.5,
        randomSeed: UInt64? = nil
    ) {
        self.particleCount = max(particleCount, Constants.minimumParticleCount)
        self.txPowerAt1m = txPowerAt1m
        self.pathLossExponent = pathLossExponent
        self.rfSigma = rfSigma
        self.initialSeed = randomSeed
        self.seededRNG = randomSeed.map { SplitMix64(seed: $0) }
    }

    // MARK: - Public Interface

    public func reset() {
        particles.removeAll(keepingCapacity: true)
        kalman.reset()
        anchorPoints.removeAll(keepingCapacity: true)
        lastCameraPosition = nil
        lastValidEstimate = nil
        consecutiveResidualMismatches = 0
        slowRSSIBaseline = nil
        latestRSSITrend = 0.0
        seededRNG = initialSeed.map { SplitMix64(seed: $0) }
    }

    public func currentSmoothedRSSI() -> Double? {
        kalman.currentEstimate
    }

    public func currentLiveDistanceMeters() -> Float? {
        guard let smoothed = kalman.currentEstimate else { return nil }
        return LogDistanceRadioModel.estimatedDistanceMeters(
            smoothedRSSI: smoothed,
            txPowerAt1m: txPowerAt1m,
            pathLossExponent: pathLossExponent
        )
    }

    /// Positive when the live signal is getting stronger (approaching), negative when getting weaker.
    public func currentRSSITrendDBm() -> Double {
        latestRSSITrend
    }

    /// Reprojects the latest 3D world estimate into the current 6DoF camera frame at 15 Hz
    /// so the compass arrow rotates smoothly in real time even between BLE packets.
    public func reproject(cameraTransform: simd_float4x4) -> RadarGuidanceState {
        let cameraPosition = Self.extractPosition(from: cameraTransform)
        _ = recordCameraMovement(to: cameraPosition)

        guard !particles.isEmpty else {
            return .awaitingSignal
        }

        let walkedBaseline = maxTrajectorySpan()
        guard let estimate = lastValidEstimate,
              walkedBaseline >= Constants.requiredBaselineMeters,
              estimate.confidence >= Constants.minimumConfidenceForLock else {
            return .calibratingWalk(
                walkedMeters: min(walkedBaseline, Constants.requiredBaselineMeters),
                requiredMeters: Constants.requiredBaselineMeters
            )
        }

        let geometricDistance = simd_distance(cameraPosition, estimate.centroid)
        let fusedDistance = Self.fuseDistance(
            geometricDistance: geometricDistance,
            liveRadioDistance: estimate.liveRadioDistance,
            smoothedRSSI: kalman.currentEstimate,
            txPowerAt1m: txPowerAt1m,
            pathLossExponent: pathLossExponent
        )

        return .tracking(
            directionInCameraSpace: Self.projectDirectionIntoCameraSpace(
                worldTarget: estimate.centroid,
                cameraTransform: cameraTransform
            ),
            worldEstimate: estimate.centroid,
            distanceMeters: fusedDistance,
            confidence: estimate.confidence
        )
    }

    public func ingest(
        sample: RSSISample,
        cameraTransform: simd_float4x4
    ) -> RadarGuidanceState {
        guard sample.isValidSignal else {
            return .awaitingSignal
        }

        let cameraPosition = Self.extractPosition(from: cameraTransform)
        let cameraStepMeters = recordCameraMovement(to: cameraPosition)
        let smoothedRSSI = kalman.update(measurement: sample.rssi, cameraStepMeters: cameraStepMeters)
        updateSignalTrend(with: smoothedRSSI)

        let liveRadioDistance = LogDistanceRadioModel.estimatedDistanceMeters(
            smoothedRSSI: smoothedRSSI,
            txPowerAt1m: txPowerAt1m,
            pathLossExponent: pathLossExponent
        )

        if particles.isEmpty {
            seedParticles(around: cameraPosition, hintRadiusMeters: liveRadioDistance)
        }

        updateParticleWeights(smoothedRSSI: smoothedRSSI, cameraPosition: cameraPosition)
        recoverIfTrackerMoved(
            smoothedRSSI: smoothedRSSI,
            liveRadioDistance: liveRadioDistance,
            cameraPosition: cameraPosition
        )
        resampleIfNeeded(around: cameraPosition, liveRadioDistance: liveRadioDistance)

        let (centroid, spreadMeters) = computeDominantCentroidAndSpread(cameraPosition: cameraPosition)
        let walkedBaseline = maxTrajectorySpan()
        let confidence = Self.normalizedConfidence(forSpread: spreadMeters)
        lastValidEstimate = (centroid, confidence, liveRadioDistance)

        guard walkedBaseline >= Constants.requiredBaselineMeters,
              confidence >= Constants.minimumConfidenceForLock else {
            return .calibratingWalk(
                walkedMeters: min(walkedBaseline, Constants.requiredBaselineMeters),
                requiredMeters: Constants.requiredBaselineMeters
            )
        }

        let geometricDistance = simd_distance(cameraPosition, centroid)
        let fusedDistance = Self.fuseDistance(
            geometricDistance: geometricDistance,
            liveRadioDistance: liveRadioDistance,
            smoothedRSSI: smoothedRSSI,
            txPowerAt1m: txPowerAt1m,
            pathLossExponent: pathLossExponent
        )

        return .tracking(
            directionInCameraSpace: Self.projectDirectionIntoCameraSpace(
                worldTarget: centroid,
                cameraTransform: cameraTransform
            ),
            worldEstimate: centroid,
            distanceMeters: fusedDistance,
            confidence: confidence
        )
    }

    // MARK: - Live Signal Adaptation & Anti-Stale-Lock

    private func updateSignalTrend(with smoothedRSSI: Double) {
        if let baseline = slowRSSIBaseline {
            let updatedBaseline = baseline * 0.82 + smoothedRSSI * 0.18
            latestRSSITrend = smoothedRSSI - updatedBaseline
            slowRSSIBaseline = updatedBaseline
        } else {
            slowRSSIBaseline = smoothedRSSI
            latestRSSITrend = 0.0
        }
    }

    private static func fuseDistance(
        geometricDistance: Float,
        liveRadioDistance: Float,
        smoothedRSSI: Double?,
        txPowerAt1m: Double,
        pathLossExponent: Double
    ) -> Float {
        guard let smoothedRSSI else { return geometricDistance }
        let expectedAtGeometry = LogDistanceRadioModel.expectedRSSI(
            distanceMeters: geometricDistance,
            txPowerAt1m: txPowerAt1m,
            pathLossExponent: pathLossExponent
        )
        let mismatch = abs(smoothedRSSI - expectedAtGeometry)
        if mismatch > 6.5 {
            // Live signal strongly disagrees with old geometry (e.g. tracker moved in user's hand) -> trust live signal
            return 0.20 * geometricDistance + 0.80 * liveRadioDistance
        }
        return 0.72 * geometricDistance + 0.28 * liveRadioDistance
    }

    /// Detects when the real emitted RSSI diverges from the current particle centroid (e.g. tracker moved)
    /// and injects fresh particles onto the live RSSI shell around the current camera position.
    private func recoverIfTrackerMoved(
        smoothedRSSI: Double,
        liveRadioDistance: Float,
        cameraPosition: simd_float3
    ) {
        let (currentCentroid, _) = computeDominantCentroidAndSpread(cameraPosition: cameraPosition)
        let currentDist = simd_distance(cameraPosition, currentCentroid)
        let expectedRSSI = LogDistanceRadioModel.expectedRSSI(
            distanceMeters: currentDist,
            txPowerAt1m: txPowerAt1m,
            pathLossExponent: pathLossExponent
        )

        if abs(smoothedRSSI - expectedRSSI) > Constants.movedTargetMismatchThresholdDBm {
            consecutiveResidualMismatches += 1
        } else {
            consecutiveResidualMismatches = 0
        }

        guard consecutiveResidualMismatches >= Constants.consecutiveMismatchesBeforeRelock else {
            return
        }
        consecutiveResidualMismatches = 0

        let injectionCount = max(Int(Double(particleCount) * Constants.relockInjectionFraction), 16)
        let uniformWeight = 1.0 / Double(particleCount)

        for i in 0..<particleCount {
            if i < injectionCount {
                particles[i] = Particle(
                    position: sampleShellPosition(around: cameraPosition, targetRadius: liveRadioDistance),
                    weight: uniformWeight
                )
            } else {
                particles[i].weight = uniformWeight
            }
        }
    }

    // MARK: - Trajectory & Geometry Helpers

    private static func extractPosition(from transform: simd_float4x4) -> simd_float3 {
        simd_float3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
    }

    private static func normalizedConfidence(forSpread spreadMeters: Float) -> Float {
        let normalizedSpread = (spreadMeters - Constants.tightSpreadMeters) / Constants.spreadConfidenceSpanMeters
        return simd_clamp(1.0 - normalizedSpread, 0.0, 1.0)
    }

    private static func projectDirectionIntoCameraSpace(
        worldTarget: simd_float3,
        cameraTransform: simd_float4x4
    ) -> simd_float3 {
        let worldToCamera = simd_inverse(cameraTransform)
        let localTarget = worldToCamera * simd_float4(worldTarget, 1.0)
        let localVector = simd_float3(localTarget.x, localTarget.y, localTarget.z)

        guard simd_length(localVector) > Constants.minimumDirectionVectorLength else {
            return Constants.forwardCameraAxis
        }
        return simd_normalize(localVector)
    }

    private func recordCameraMovement(to position: simd_float3) -> Float {
        let stepMeters = lastCameraPosition.map { simd_distance($0, position) } ?? 0
        lastCameraPosition = position

        if let lastAnchor = anchorPoints.last,
           simd_distance(lastAnchor, position) < Constants.minimumAnchorSpacingMeters {
            return stepMeters
        }

        anchorPoints.append(position)
        if anchorPoints.count > Constants.maxTrajectoryAnchors {
            anchorPoints.removeFirst()
        }
        return stepMeters
    }

    private func maxTrajectorySpan() -> Float {
        guard anchorPoints.count > 1 else { return 0 }
        var maxSpan: Float = 0
        for i in 0..<anchorPoints.count {
            for j in (i + 1)..<anchorPoints.count {
                maxSpan = max(maxSpan, simd_distance(anchorPoints[i], anchorPoints[j]))
            }
        }
        return maxSpan
    }

    // MARK: - Particle Filter Steps

    private func sampleShellPosition(around origin: simd_float3, targetRadius: Float) -> simd_float3 {
        let clampedTarget = min(max(targetRadius, 0.35), 12.0)
        let scale = randomFloat(in: 0.70...1.35)
        let radius = min(max(clampedTarget * scale, 0.25), 14.0)
        let azimuth = randomFloat(in: 0...(2.0 * .pi))
        let verticalOffset = randomFloat(in: -0.9...1.1)
        return origin + simd_float3(radius * cos(azimuth), verticalOffset, radius * sin(azimuth))
    }

    private func seedParticles(around origin: simd_float3, hintRadiusMeters: Float) {
        let uniformWeight = 1.0 / Double(particleCount)
        let guidedCount = Int(Double(particleCount) * 0.65)
        particles = (0..<particleCount).map { index in
            if index < guidedCount {
                return Particle(
                    position: sampleShellPosition(around: origin, targetRadius: hintRadiusMeters),
                    weight: uniformWeight
                )
            }
            let radius = randomFloat(in: Constants.seedingRadiusRangeMeters)
            let azimuth = randomFloat(in: 0...(2.0 * .pi))
            let verticalOffset = randomFloat(in: Constants.seedingVerticalRangeMeters)
            let offset = simd_float3(radius * cos(azimuth), verticalOffset, radius * sin(azimuth))
            return Particle(position: origin + offset, weight: uniformWeight)
        }
    }

    private func updateParticleWeights(smoothedRSSI: Double, cameraPosition: simd_float3) {
        var totalWeight = 0.0
        let gaussianDenominator = 2.0 * rfSigma * rfSigma

        for index in particles.indices {
            let distance = simd_distance(particles[index].position, cameraPosition)
            let expectedRSSI = LogDistanceRadioModel.expectedRSSI(
                distanceMeters: distance,
                txPowerAt1m: txPowerAt1m,
                pathLossExponent: pathLossExponent
            )
            let residual = smoothedRSSI - expectedRSSI
            let likelihood = exp(-(residual * residual) / gaussianDenominator)
            particles[index].weight *= max(likelihood, Constants.minimumParticleLikelihood)
            totalWeight += particles[index].weight
        }

        guard totalWeight > 0 else {
            let fallbackDist = LogDistanceRadioModel.estimatedDistanceMeters(
                smoothedRSSI: smoothedRSSI,
                txPowerAt1m: txPowerAt1m,
                pathLossExponent: pathLossExponent
            )
            seedParticles(around: cameraPosition, hintRadiusMeters: fallbackDist)
            return
        }

        for index in particles.indices {
            particles[index].weight /= totalWeight
        }
    }

    /// Low-variance systematic resampling with 8% live-shell explorer injection to prevent particle collapse.
    private func resampleIfNeeded(around cameraPosition: simd_float3, liveRadioDistance: Float) {
        let weightSquaresSum = particles.reduce(0.0) { $0 + ($1.weight * $1.weight) }
        let effectiveSampleSize = 1.0 / max(weightSquaresSum, Constants.minimumParticleLikelihood)
        guard effectiveSampleSize < Double(particleCount) * Constants.effectiveSampleRatioThreshold else {
            return
        }

        let explorerCount = max(Int(Double(particleCount) * Constants.explorerParticleFraction), 8)
        let resampledCount = max(particleCount - explorerCount, 1)

        var nextParticles: [Particle] = []
        nextParticles.reserveCapacity(particleCount)

        let explorerWeightShare = 0.02
        let mainWeightShare = 1.0 - explorerWeightShare
        let resampledParticleWeight = mainWeightShare / Double(resampledCount)
        let explorerParticleWeight = explorerWeightShare / Double(explorerCount)

        let step = 1.0 / Double(resampledCount)
        let start = randomDouble(in: 0..<step)
        var cumulativeWeight = particles[0].weight
        var sourceIndex = 0

        for slot in 0..<resampledCount {
            let targetWeight = start + Double(slot) * step
            while targetWeight > cumulativeWeight && sourceIndex < (particleCount - 1) {
                sourceIndex += 1
                cumulativeWeight += particles[sourceIndex].weight
            }

            let jitter = simd_float3(
                randomFloat(in: Constants.horizontalResampleJitterMeters),
                randomFloat(in: Constants.verticalResampleJitterMeters),
                randomFloat(in: Constants.horizontalResampleJitterMeters)
            )
            nextParticles.append(
                Particle(
                    position: particles[sourceIndex].position + jitter,
                    weight: resampledParticleWeight
                )
            )
        }

        for _ in 0..<explorerCount {
            nextParticles.append(
                Particle(
                    position: sampleShellPosition(around: cameraPosition, targetRadius: liveRadioDistance),
                    weight: explorerParticleWeight
                )
            )
        }

        particles = nextParticles
    }

    /// Computes global spread for honest confidence gating, while selecting the dominant directional hemisphere
    /// around `cameraPosition` if opposite sides of a shell would otherwise cancel toward the origin.
    private func computeDominantCentroidAndSpread(cameraPosition: simd_float3) -> (centroid: simd_float3, spreadMeters: Float) {
        let globalMean = particles.reduce(simd_float3.zero) { partial, particle in
            partial + particle.position * Float(particle.weight)
        }
        let weightedVariance = particles.reduce(Float.zero) { partial, particle in
            partial + simd_distance_squared(particle.position, globalMean) * Float(particle.weight)
        }
        let spreadMeters = sqrt(weightedVariance)

        // Once the cloud is unimodal (spread < 2.8 m), globalMean is unbiased and exact
        if spreadMeters < 2.8 {
            return (globalMean, spreadMeters)
        }

        // When spread is still wide (symmetric shell), select the dominant hemisphere so opposite sides don't cancel to origin
        guard let peakParticle = particles.max(by: { $0.weight < $1.weight }) else {
            return (globalMean, spreadMeters)
        }
        let peakVec = peakParticle.position - cameraPosition
        guard simd_length(peakVec) > 0.05 else {
            return (globalMean, spreadMeters)
        }
        let peakDir = simd_normalize(peakVec)

        var hemisphereSum = simd_float3.zero
        var hemisphereWeight: Double = 0.0
        for particle in particles {
            let rel = particle.position - cameraPosition
            if simd_dot(rel, peakDir) >= 0 {
                hemisphereSum += particle.position * Float(particle.weight)
                hemisphereWeight += particle.weight
            }
        }

        guard hemisphereWeight > 0.35 else {
            return (globalMean, spreadMeters)
        }
        let dominantCentroid = hemisphereSum / Float(hemisphereWeight)
        return (dominantCentroid, spreadMeters)
    }

    // MARK: - Random Sampling

    private func randomFloat(in range: ClosedRange<Float>) -> Float {
        guard var rng = seededRNG else {
            return Float.random(in: range)
        }
        let value = Float.random(in: range, using: &rng)
        seededRNG = rng
        return value
    }

    private func randomDouble(in range: Range<Double>) -> Double {
        guard var rng = seededRNG else {
            return Double.random(in: range)
        }
        let value = Double.random(in: range, using: &rng)
        seededRNG = rng
        return value
    }
}
