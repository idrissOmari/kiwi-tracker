import Foundation
import simd

/// 3D Sequential Monte-Carlo (Particle Filter) engine estimating a BLE emitter's world position
/// by fusing smoothed RSSI measurements with 6DoF ARKit camera poses.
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

        static let minimumAnchorSpacingMeters: Float = 0.25
        static let maxTrajectoryAnchors: Int = 40

        static let effectiveSampleRatioThreshold: Double = 0.5
        static let minimumParticleLikelihood: Double = 1e-12
        static let horizontalResampleJitterMeters: ClosedRange<Float> = -0.08...0.08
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
        seededRNG = initialSeed.map { SplitMix64(seed: $0) }
    }

    public func currentSmoothedRSSI() -> Double? {
        kalman.currentEstimate
    }

    public func ingest(
        sample: RSSISample,
        cameraTransform: simd_float4x4
    ) -> RadarGuidanceState {
        guard sample.isValidSignal else {
            return .awaitingSignal
        }

        let cameraPosition = Self.extractPosition(from: cameraTransform)
        if particles.isEmpty {
            seedParticles(around: cameraPosition)
        }

        let cameraStepMeters = recordCameraMovement(to: cameraPosition)
        let smoothedRSSI = kalman.update(measurement: sample.rssi, cameraStepMeters: cameraStepMeters)

        updateParticleWeights(smoothedRSSI: smoothedRSSI, cameraPosition: cameraPosition)
        resampleIfNeeded()

        let (centroid, spreadMeters) = computeCentroidAndSpread()
        let walkedBaseline = maxTrajectorySpan()
        let confidence = Self.normalizedConfidence(forSpread: spreadMeters)

        guard walkedBaseline >= Constants.requiredBaselineMeters,
              confidence >= Constants.minimumConfidenceForLock else {
            return .calibratingWalk(
                walkedMeters: min(walkedBaseline, Constants.requiredBaselineMeters),
                requiredMeters: Constants.requiredBaselineMeters
            )
        }

        return .tracking(
            directionInCameraSpace: Self.projectDirectionIntoCameraSpace(
                worldTarget: centroid,
                cameraTransform: cameraTransform
            ),
            worldEstimate: centroid,
            distanceMeters: simd_distance(cameraPosition, centroid),
            confidence: confidence
        )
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

    private func seedParticles(around origin: simd_float3) {
        let uniformWeight = 1.0 / Double(particleCount)
        particles = (0..<particleCount).map { _ in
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
            seedParticles(around: cameraPosition)
            return
        }

        for index in particles.indices {
            particles[index].weight /= totalWeight
        }
    }

    /// Low-variance systematic resampling triggered when effective sample size drops below 50%.
    private func resampleIfNeeded() {
        let weightSquaresSum = particles.reduce(0.0) { $0 + ($1.weight * $1.weight) }
        let effectiveSampleSize = 1.0 / max(weightSquaresSum, Constants.minimumParticleLikelihood)
        guard effectiveSampleSize < Double(particleCount) * Constants.effectiveSampleRatioThreshold else {
            return
        }

        var resampled: [Particle] = []
        resampled.reserveCapacity(particleCount)

        let step = 1.0 / Double(particleCount)
        let start = randomDouble(in: 0..<step)
        var cumulativeWeight = particles[0].weight
        var sourceIndex = 0

        for slot in 0..<particleCount {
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
            resampled.append(
                Particle(
                    position: particles[sourceIndex].position + jitter,
                    weight: step
                )
            )
        }

        particles = resampled
    }

    private func computeCentroidAndSpread() -> (centroid: simd_float3, spreadMeters: Float) {
        let centroid = particles.reduce(simd_float3.zero) { partial, particle in
            partial + particle.position * Float(particle.weight)
        }
        let weightedVariance = particles.reduce(Float.zero) { partial, particle in
            partial + simd_distance_squared(particle.position, centroid) * Float(particle.weight)
        }
        return (centroid, sqrt(weightedVariance))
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
