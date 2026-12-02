import Foundation

/// Deterministic 64-bit pseudo-random generator (SplitMix64) for reproducible Monte-Carlo simulations.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Generates a zero-mean unit-variance Gaussian sample via Box-Muller transform.
    public mutating func nextGaussian(mean: Double = 0.0, standardDeviation: Double = 1.0) -> Double {
        let u1 = max(Double.random(in: Double.ulpOfOne..<1.0, using: &self), 1e-12)
        let u2 = Double.random(in: 0.0..<1.0, using: &self)
        let z0 = (-2.0 * log(u1)).squareRoot() * cos(2.0 * .pi * u2)
        return mean + z0 * standardDeviation
    }
}
