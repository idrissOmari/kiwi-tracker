import Foundation
import simd

public struct RSSISample: Sendable, Equatable {
    public let rssi: Double
    public let timestamp: TimeInterval

    public init(rssi: Double, timestamp: TimeInterval) {
        self.rssi = rssi
        self.timestamp = timestamp
    }

    /// Rejects BLE sentinel values (127, >= 0 dBm, or < -105 dBm).
    public var isValidSignal: Bool {
        rssi < 0 && rssi >= -105 && rssi != 127
    }
}

public enum RadarGuidanceState: Sendable, Equatable {
    case awaitingSignal
    case calibratingWalk(walkedMeters: Float, requiredMeters: Float)
    case tracking(
        directionInCameraSpace: simd_float3,
        worldEstimate: simd_float3,
        distanceMeters: Float,
        confidence: Float
    )
}

public enum LogDistanceRadioModel {
    public static let minimumDistanceMeters: Float = 0.20

    public static func expectedRSSI(
        distanceMeters: Float,
        txPowerAt1m: Double = -59.0,
        pathLossExponent: Double = 2.6
    ) -> Double {
        let clampedDistance = Double(max(distanceMeters, minimumDistanceMeters))
        return txPowerAt1m - 10.0 * pathLossExponent * log10(clampedDistance)
    }

    public static func estimatedDistanceMeters(
        smoothedRSSI: Double,
        txPowerAt1m: Double = -59.0,
        pathLossExponent: Double = 2.6
    ) -> Float {
        let exponent = (txPowerAt1m - smoothedRSSI) / (10.0 * max(pathLossExponent, 1.0))
        return max(Float(pow(10.0, exponent)), minimumDistanceMeters)
    }
}

public struct HapticPulseProfile: Sendable, Equatable {
    public let intervalSeconds: Double
    public let intensity: Float
    public let sharpness: Float
    public let isCloseRangeFindMyReady: Bool

    public init(distanceMeters: Float, confidence: Float) {
        let rawInterval = Double(distanceMeters) * 0.18
        self.intervalSeconds = min(max(rawInterval, 0.12), 1.2)
        let normalizedProximity = min(max(1.0 - (distanceMeters / 8.0), 0.20), 1.0)
        self.intensity = normalizedProximity
        self.sharpness = min(max(confidence, 0.25), 0.95)
        self.isCloseRangeFindMyReady = distanceMeters < 1.2 && confidence >= 0.65
    }
}

public struct KalmanFilter1D: Sendable {
    private var estimate: Double?
    private var errorCovariance: Double = 4.0
    public let baseProcessNoise: Double
    public let measurementNoise: Double

    public var currentEstimate: Double? {
        estimate
    }

    public init(baseProcessNoise: Double = 0.15, measurementNoise: Double = 6.0) {
        self.baseProcessNoise = baseProcessNoise
        self.measurementNoise = measurementNoise
    }

    public mutating func update(measurement: Double, cameraStepMeters: Float) -> Double {
        guard let currentEstimate = estimate else {
            estimate = measurement
            return measurement
        }
        let dynamicQ = baseProcessNoise + Double(cameraStepMeters) * 2.0
        let predictedCovariance = errorCovariance + dynamicQ
        let kalmanGain = predictedCovariance / (predictedCovariance + measurementNoise)
        let newEstimate = currentEstimate + kalmanGain * (measurement - currentEstimate)

        estimate = newEstimate
        errorCovariance = (1.0 - kalmanGain) * predictedCovariance
        return newEstimate
    }

    public mutating func reset() {
        estimate = nil
        errorCovariance = 4.0
    }
}

public actor TrilaterationEngine {
    private struct Particle: Sendable {
        var position: simd_float3
        var weight: Double
    }

    private let particleCount: Int
    private let txPowerAt1m: Double
    private let pathLossExponent: Double
    private let rfSigma: Double
    private let requiredBaselineMeters: Float = 1.5
    private let initialSeed: UInt64?

    private var particles: [Particle] = []
    private var kalman = KalmanFilter1D()
    private var anchorPoints: [simd_float3] = []
    private var lastCameraPosition: simd_float3?
    private var seededRNG: SplitMix64?

    public init(
        particleCount: Int = 400,
        txPowerAt1m: Double = -59.0,
        pathLossExponent: Double = 2.6,
        rfSigma: Double = 4.5,
        randomSeed: UInt64? = nil
    ) {
        self.particleCount = max(particleCount, 32)
        self.txPowerAt1m = txPowerAt1m
        self.pathLossExponent = pathLossExponent
        self.rfSigma = rfSigma
        self.initialSeed = randomSeed
        self.seededRNG = randomSeed.map { SplitMix64(seed: $0) }
    }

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

        let cameraPos = simd_float3(
            cameraTransform.columns.3.x,
            cameraTransform.columns.3.y,
            cameraTransform.columns.3.z
        )

        if particles.isEmpty {
            seedParticles(around: cameraPos)
        }

        let stepMeters = lastCameraPosition.map { simd_distance($0, cameraPos) } ?? 0
        lastCameraPosition = cameraPos
        recordTrajectoryAnchor(cameraPos)

        let smoothedRSSI = kalman.update(measurement: sample.rssi, cameraStepMeters: stepMeters)
        updateWeights(smoothedRSSI: smoothedRSSI, cameraPos: cameraPos)
        resampleIfNeeded()

        let (centroid, spreadMeters) = computeCentroidAndSpread()
        let walkedBaseline = maxTrajectorySpan()
        // Confiance normalisée entre dispersion large (> 4.5 m -> 0) et resserrée (< 0.8 m -> 1)
        let confidence = simd_clamp(1.0 - ((spreadMeters - 0.8) / 3.7), 0.0, 1.0)

        guard walkedBaseline >= requiredBaselineMeters, confidence >= 0.45 else {
            return .calibratingWalk(
                walkedMeters: min(walkedBaseline, requiredBaselineMeters),
                requiredMeters: requiredBaselineMeters
            )
        }

        let worldToCamera = simd_inverse(cameraTransform)
        let localTarget4 = worldToCamera * simd_float4(centroid, 1.0)
        let localVec = simd_float3(localTarget4.x, localTarget4.y, localTarget4.z)
        let distance = simd_distance(cameraPos, centroid)
        let direction = simd_length(localVec) > 0.001
            ? simd_normalize(localVec)
            : simd_float3(0, 0, -1)

        return .tracking(
            directionInCameraSpace: direction,
            worldEstimate: centroid,
            distanceMeters: distance,
            confidence: confidence
        )
    }

    private func randomFloat(in range: ClosedRange<Float>) -> Float {
        if var rng = seededRNG {
            let value = Float.random(in: range, using: &rng)
            seededRNG = rng
            return value
        }
        return Float.random(in: range)
    }

    private func randomDouble(in range: Range<Double>) -> Double {
        if var rng = seededRNG {
            let value = Double.random(in: range, using: &rng)
            seededRNG = rng
            return value
        }
        return Double.random(in: range)
    }

    private func seedParticles(around origin: simd_float3) {
        particles = (0..<particleCount).map { _ in
            let radius = randomFloat(in: 0.4...14.0)
            let theta = randomFloat(in: 0...(2.0 * .pi))
            let dy = randomFloat(in: -1.4...1.8)
            let pos = origin + simd_float3(radius * cos(theta), dy, radius * sin(theta))
            return Particle(position: pos, weight: 1.0 / Double(particleCount))
        }
    }

    private func recordTrajectoryAnchor(_ pos: simd_float3) {
        if let last = anchorPoints.last, simd_distance(last, pos) < 0.25 { return }
        anchorPoints.append(pos)
        if anchorPoints.count > 40 { anchorPoints.removeFirst() }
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

    private func updateWeights(smoothedRSSI: Double, cameraPos: simd_float3) {
        var weightSum = 0.0
        let variance2 = 2.0 * rfSigma * rfSigma

        for i in particles.indices {
            let d = max(simd_distance(particles[i].position, cameraPos), 0.20)
            let expected = txPowerAt1m - 10.0 * pathLossExponent * log10(Double(d))
            let error = smoothedRSSI - expected
            let likelihood = exp(-(error * error) / variance2)
            particles[i].weight *= max(likelihood, 1e-12)
            weightSum += particles[i].weight
        }

        guard weightSum > 0 else {
            seedParticles(around: cameraPos)
            return
        }
        for i in particles.indices {
            particles[i].weight /= weightSum
        }
    }

    private func resampleIfNeeded() {
        let sumSq = particles.reduce(0.0) { $0 + ($1.weight * $1.weight) }
        let nEff = 1.0 / max(sumSq, 1e-12)
        guard nEff < Double(particleCount) * 0.5 else { return }

        var resampled: [Particle] = []
        resampled.reserveCapacity(particleCount)
        let step = 1.0 / Double(particleCount)
        let start = randomDouble(in: 0..<step)
        var cumulative = particles[0].weight
        var index = 0
        let uniformWeight = 1.0 / Double(particleCount)

        for m in 0..<particleCount {
            let u = start + Double(m) * step
            while u > cumulative && index < (particleCount - 1) {
                index += 1
                cumulative += particles[index].weight
            }
            let jitter = simd_float3(
                randomFloat(in: -0.08...0.08),
                randomFloat(in: -0.05...0.05),
                randomFloat(in: -0.08...0.08)
            )
            resampled.append(Particle(position: particles[index].position + jitter, weight: uniformWeight))
        }
        particles = resampled
    }

    private func computeCentroidAndSpread() -> (simd_float3, Float) {
        var centroid = simd_float3.zero
        for p in particles {
            centroid += p.position * Float(p.weight)
        }
        var variance: Float = 0
        for p in particles {
            let diff = simd_distance_squared(p.position, centroid)
            variance += diff * Float(p.weight)
        }
        return (centroid, sqrt(variance))
    }
}
