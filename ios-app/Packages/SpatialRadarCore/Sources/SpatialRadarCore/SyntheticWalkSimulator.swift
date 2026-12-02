import Foundation
import simd

public struct SyntheticRadarStep: Sendable, Equatable {
    public let sample: RSSISample
    public let cameraTransform: simd_float4x4
    public let cameraPosition: simd_float3
}

/// Generates deterministic 3D ARKit camera trajectories + realistic indoor multipath BLE RSSI measurements.
public enum SyntheticWalkSimulator {
    public static func makeCameraTransform(
        position: simd_float3,
        yawRadians: Float = 0.0
    ) -> simd_float4x4 {
        let c = cos(yawRadians)
        let s = sin(yawRadians)
        // Standard right-handed ARKit camera transform (forward is -Z in camera space)
        return simd_float4x4(
            simd_float4(c, 0, -s, 0),
            simd_float4(0, 1, 0, 0),
            simd_float4(s, 0, c, 0),
            simd_float4(position.x, position.y, position.z, 1)
        )
    }

    /// Generates an L-shaped indoor walk: `firstLegMeters` along +X, then `secondLegMeters` along -Z.
    public static func generateLWalk(
        origin: simd_float3 = .zero,
        target: simd_float3,
        firstLegMeters: Float = 2.0,
        secondLegMeters: Float = 2.0,
        stepSizeMeters: Float = 0.08,
        txPowerAt1m: Double = -59.0,
        pathLossExponent: Double = 2.6,
        gaussianSigmaDBm: Double = 3.5,
        seed: UInt64 = 0x2026_1202
    ) -> [SyntheticRadarStep] {
        var rng = SplitMix64(seed: seed)
        var steps: [SyntheticRadarStep] = []
        var timestamp: TimeInterval = 1_000.0

        let leg1Count = max(Int((firstLegMeters / stepSizeMeters).rounded()), 1)
        let leg2Count = max(Int((secondLegMeters / stepSizeMeters).rounded()), 1)

        for i in 0...leg1Count {
            let x = Float(i) * (firstLegMeters / Float(leg1Count))
            let pos = origin + simd_float3(x, 0, 0)
            steps.append(
                makeStep(
                    at: pos,
                    yawRadians: 0,
                    target: target,
                    timestamp: timestamp,
                    txPowerAt1m: txPowerAt1m,
                    pathLossExponent: pathLossExponent,
                    gaussianSigmaDBm: gaussianSigmaDBm,
                    rng: &rng
                )
            )
            timestamp += 0.15
        }

        let corner = origin + simd_float3(firstLegMeters, 0, 0)
        for j in 1...leg2Count {
            let z = -Float(j) * (secondLegMeters / Float(leg2Count))
            let pos = corner + simd_float3(0, 0, z)
            steps.append(
                makeStep(
                    at: pos,
                    yawRadians: -.pi / 2.0,
                    target: target,
                    timestamp: timestamp,
                    txPowerAt1m: txPowerAt1m,
                    pathLossExponent: pathLossExponent,
                    gaussianSigmaDBm: gaussianSigmaDBm,
                    rng: &rng
                )
            )
            timestamp += 0.15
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
        txPowerAt1m: Double = -59.0,
        pathLossExponent: Double = 2.6,
        gaussianSigmaDBm: Double = 4.0,
        includeMultipathDips: Bool = true,
        seed: UInt64 = 0xCAFE_BABE
    ) -> [SyntheticRadarStep] {
        var rng = SplitMix64(seed: seed)
        var steps: [SyntheticRadarStep] = []
        var timestamp: TimeInterval = 2_000.0

        for idx in 0..<max(sampleCount, 2) {
            let progress = Float(idx) / Float(sampleCount - 1)
            let angle = progress * arcRadians
            // Subtle natural vertical bobbing during human walking
            let yOffset = 0.08 * sin(progress * 4.0 * .pi)
            let pos = orbitCenter + simd_float3(
                radiusMeters * cos(angle),
                yOffset,
                radiusMeters * sin(angle)
            )
            let multipathPenalty = (includeMultipathDips && idx > 0 && idx.isMultiple(of: 12)) ? -5.0 : 0.0
            steps.append(
                makeStep(
                    at: pos,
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
            timestamp += 0.15
        }
        return steps
    }

    private static func makeStep(
        at cameraPos: simd_float3,
        yawRadians: Float,
        target: simd_float3,
        timestamp: TimeInterval,
        txPowerAt1m: Double,
        pathLossExponent: Double,
        gaussianSigmaDBm: Double,
        extraBiasDBm: Double = 0.0,
        rng: inout SplitMix64
    ) -> SyntheticRadarStep {
        let trueDistance = max(simd_distance(cameraPos, target), 0.20)
        let idealRSSI = LogDistanceRadioModel.expectedRSSI(
            distanceMeters: trueDistance,
            txPowerAt1m: txPowerAt1m,
            pathLossExponent: pathLossExponent
        )
        let noise = gaussianSigmaDBm > 0 ? rng.nextGaussian(standardDeviation: gaussianSigmaDBm) : 0.0
        let noisyRSSI = min(max(idealRSSI + noise + extraBiasDBm, -104.0), -20.0)
        return SyntheticRadarStep(
            sample: RSSISample(rssi: noisyRSSI, timestamp: timestamp),
            cameraTransform: makeCameraTransform(position: cameraPos, yawRadians: yawRadians),
            cameraPosition: cameraPos
        )
    }
}
