import Foundation
import simd

public struct SyntheticRadarStep: Sendable, Equatable {
    public let sample: RSSISample
    public let cameraTransform: simd_float4x4
    public let cameraPosition: simd_float3
}

/// Generates deterministic 3D ARKit camera trajectories + realistic indoor multipath BLE RSSI measurements.
public enum SyntheticWalkSimulator {
    private enum Constants {
        static let sampleIntervalSeconds: TimeInterval = 0.15
        static let lWalkInitialTimestamp: TimeInterval = 1_000.0
        static let circularWalkInitialTimestamp: TimeInterval = 2_000.0
        static let verticalBobAmplitudeMeters: Float = 0.08
        static let multipathDipIntervalSteps: Int = 12
        static let multipathDipPenaltyDBm: Double = -5.0
        static let realisticRSSIRangeDBm: ClosedRange<Double> = -104.0 ... -20.0
    }

    /// Builds a right-handed ARKit camera transform where forward gaze is `-Z` in camera space.
    public static func makeCameraTransform(
        position: simd_float3,
        yawRadians: Float = 0.0
    ) -> simd_float4x4 {
        let cosine = cos(yawRadians)
        let sine = sin(yawRadians)
        return simd_float4x4(
            simd_float4(cosine, 0, -sine, 0),
            simd_float4(0, 1, 0, 0),
            simd_float4(sine, 0, cosine, 0),
            simd_float4(position.x, position.y, position.z, 1)
        )
    }

    /// Generates an L-shaped indoor walk: `firstLegMeters` along `+X`, then `secondLegMeters` along `-Z`.
    public static func generateLWalk(
        origin: simd_float3 = .zero,
        target: simd_float3,
        firstLegMeters: Float = 2.0,
        secondLegMeters: Float = 2.0,
        stepSizeMeters: Float = 0.08,
        txPowerAt1m: Double = LogDistanceRadioModel.defaultTxPowerAt1m,
        pathLossExponent: Double = LogDistanceRadioModel.defaultPathLossExponent,
        gaussianSigmaDBm: Double = 3.5,
        seed: UInt64 = 0x2026_1202
    ) -> [SyntheticRadarStep] {
        var rng = SplitMix64(seed: seed)
        var steps: [SyntheticRadarStep] = []
        var timestamp = Constants.lWalkInitialTimestamp

        let firstLegStepCount = max(Int((firstLegMeters / stepSizeMeters).rounded()), 1)
        let secondLegStepCount = max(Int((secondLegMeters / stepSizeMeters).rounded()), 1)

        // First leg: walk along +X facing forward (yaw = 0)
        for index in 0...firstLegStepCount {
            let xOffset = Float(index) * (firstLegMeters / Float(firstLegStepCount))
            let position = origin + simd_float3(xOffset, 0, 0)
            steps.append(
                makeStep(
                    at: position,
                    yawRadians: 0,
                    target: target,
                    timestamp: timestamp,
                    txPowerAt1m: txPowerAt1m,
                    pathLossExponent: pathLossExponent,
                    gaussianSigmaDBm: gaussianSigmaDBm,
                    rng: &rng
                )
            )
            timestamp += Constants.sampleIntervalSeconds
        }

        // Second leg: turn 90 degrees and walk along -Z
        let cornerPosition = origin + simd_float3(firstLegMeters, 0, 0)
        for index in 1...secondLegStepCount {
            let zOffset = -Float(index) * (secondLegMeters / Float(secondLegStepCount))
            let position = cornerPosition + simd_float3(0, 0, zOffset)
            steps.append(
                makeStep(
                    at: position,
                    yawRadians: -.pi / 2.0,
                    target: target,
                    timestamp: timestamp,
                    txPowerAt1m: txPowerAt1m,
                    pathLossExponent: pathLossExponent,
                    gaussianSigmaDBm: gaussianSigmaDBm,
                    rng: &rng
                )
            )
            timestamp += Constants.sampleIntervalSeconds
        }

        return steps
    }

    /// Generates a circular arc walk around `orbitCenter` with optional multipath attenuation dips.
    public static func generateCircularWalk(
        orbitCenter: simd_float3 = .zero,
        radiusMeters: Float = 3.0,
        arcRadians: Float = 1.6 * .pi,
        sampleCount: Int = 60,
        target: simd_float3,
        txPowerAt1m: Double = LogDistanceRadioModel.defaultTxPowerAt1m,
        pathLossExponent: Double = LogDistanceRadioModel.defaultPathLossExponent,
        gaussianSigmaDBm: Double = 4.0,
        includeMultipathDips: Bool = true,
        seed: UInt64 = 0xCAFE_BABE
    ) -> [SyntheticRadarStep] {
        var rng = SplitMix64(seed: seed)
        var steps: [SyntheticRadarStep] = []
        var timestamp = Constants.circularWalkInitialTimestamp
        let resolvedSampleCount = max(sampleCount, 2)

        for index in 0..<resolvedSampleCount {
            let progress = Float(index) / Float(sampleCount - 1)
            let angle = progress * arcRadians
            let verticalBobbing = Constants.verticalBobAmplitudeMeters * sin(progress * 4.0 * .pi)
            let position = orbitCenter + simd_float3(
                radiusMeters * cos(angle),
                verticalBobbing,
                radiusMeters * sin(angle)
            )

            let isMultipathDip = includeMultipathDips && index > 0 && index.isMultiple(of: Constants.multipathDipIntervalSteps)
            let multipathPenalty = isMultipathDip ? Constants.multipathDipPenaltyDBm : 0.0

            steps.append(
                makeStep(
                    at: position,
                    yawRadians: -angle,
                    target: target,
                    timestamp: timestamp,
                    txPowerAt1m: txPowerAt1m,
                    pathLossExponent: pathLossExponent,
                    gaussianSigmaDBm: gaussianSigmaDBm,
                    extraBiasDBm: multipathPenalty,
                    rng: &rng
                )
            )
            timestamp += Constants.sampleIntervalSeconds
        }

        return steps
    }

    private static func makeStep(
        at cameraPosition: simd_float3,
        yawRadians: Float,
        target: simd_float3,
        timestamp: TimeInterval,
        txPowerAt1m: Double,
        pathLossExponent: Double,
        gaussianSigmaDBm: Double,
        extraBiasDBm: Double = 0.0,
        rng: inout SplitMix64
    ) -> SyntheticRadarStep {
        let trueDistance = max(simd_distance(cameraPosition, target), LogDistanceRadioModel.minimumDistanceMeters)
        let idealRSSI = LogDistanceRadioModel.expectedRSSI(
            distanceMeters: trueDistance,
            txPowerAt1m: txPowerAt1m,
            pathLossExponent: pathLossExponent
        )
        let gaussianNoise = gaussianSigmaDBm > 0 ? rng.nextGaussian(standardDeviation: gaussianSigmaDBm) : 0.0
        let noisyRSSI = (idealRSSI + gaussianNoise + extraBiasDBm).clamped(to: Constants.realisticRSSIRangeDBm)

        return SyntheticRadarStep(
            sample: RSSISample(rssi: noisyRSSI, timestamp: timestamp),
            cameraTransform: makeCameraTransform(position: cameraPosition, yawRadians: yawRadians),
            cameraPosition: cameraPosition
        )
    }
}
