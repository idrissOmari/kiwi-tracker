import Foundation
import simd

// MARK: - BLE RSSI Validation

/// Shared validation rules for raw Bluetooth Low Energy RSSI readings.
public enum BLESignalValidator {
    public static let minimumValidRSSIDBm: Double = -105.0
    public static let coreBluetoothUnavailableSentinel: Double = 127.0

    /// Rejects CoreBluetooth sentinel values (`127`), non-negative values (`>= 0 dBm`),
    /// and noise-floor outliers (`< -105 dBm`).
    public static func isValid(rssi: Double) -> Bool {
        rssi < 0 && rssi >= minimumValidRSSIDBm && rssi != coreBluetoothUnavailableSentinel
    }
}

// MARK: - Radar Samples & Guidance State

public struct RSSISample: Sendable, Equatable {
    public let rssi: Double
    public let timestamp: TimeInterval

    public init(rssi: Double, timestamp: TimeInterval) {
        self.rssi = rssi
        self.timestamp = timestamp
    }

    /// Rejects BLE sentinel values (`127`, `>= 0 dBm`, or `< -105 dBm`).
    public var isValidSignal: Bool {
        BLESignalValidator.isValid(rssi: rssi)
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

// MARK: - Radio Propagation Model

public enum LogDistanceRadioModel {
    public static let minimumDistanceMeters: Float = 0.20
    public static let defaultTxPowerAt1m: Double = -59.0
    public static let defaultPathLossExponent: Double = 2.6

    /// Converts CoreBluetooth `kCBAdvDataTxPowerLevel` (0m antenna output, e.g. `-10 dBm` on UGREEN Finder Pro)
    /// into expected 1-meter reference RSSI (`txPower - 49 dB` at 2.4 GHz -> `-59 dBm`).
    public static func calibratedTxPowerAt1m(fromAdvertisedTxPower advertisedTxPower: Int?) -> Double {
        guard let advertisedTxPower else { return defaultTxPowerAt1m }
        let derived = Double(advertisedTxPower) - 49.0
        return derived.clamped(to: -68.0...(-48.0))
    }

    public static func expectedRSSI(
        distanceMeters: Float,
        txPowerAt1m: Double = defaultTxPowerAt1m,
        pathLossExponent: Double = defaultPathLossExponent
    ) -> Double {
        let clampedDistance = Double(max(distanceMeters, minimumDistanceMeters))
        return txPowerAt1m - 10.0 * pathLossExponent * log10(clampedDistance)
    }

    public static func estimatedDistanceMeters(
        smoothedRSSI: Double,
        txPowerAt1m: Double = defaultTxPowerAt1m,
        pathLossExponent: Double = defaultPathLossExponent
    ) -> Float {
        let safeExponentDenominator = 10.0 * max(pathLossExponent, 1.0)
        let exponent = (txPowerAt1m - smoothedRSSI) / safeExponentDenominator
        return max(Float(pow(10.0, exponent)), minimumDistanceMeters)
    }
}

// MARK: - Distance-Gated Arrow vs Close-Range (< 1 m) Presentation Policy

public enum ProximityDistanceTrend: String, Sendable, Equatable {
    case decreasing
    case stable
    case increasing
}

/// Enforces the UX rule:
/// - Directional arrow is ONLY shown when distance `> 1.0 m` (and calibrated).
/// - Once `<= 1.0 m` (with `1.15 m` exit hysteresis), the arrow is hidden and only live shrinking/growing distance is shown.
public enum ProximityGuidanceStage: Sendable, Equatable {
    case awaitingSignal
    case calibratingForArrow(
        walkedMeters: Float,
        requiredMeters: Float,
        liveDistanceMeters: Float,
        trend: ProximityDistanceTrend
    )
    case directionalArrow(
        directionInCameraSpace: simd_float3,
        distanceMeters: Float,
        confidence: Float,
        trend: ProximityDistanceTrend
    )
    case closeRangeDistanceOnly(
        distanceMeters: Float,
        trend: ProximityDistanceTrend
    )
}

public struct ProximityGuidancePolicy: Sendable {
    public let hideArrowBelowMeters: Float
    public let restoreArrowAboveMeters: Float

    private var isInCloseRangeMode: Bool = false
    private var smoothedDistanceBaseline: Float?

    public init(
        hideArrowBelowMeters: Float = 1.0,
        restoreArrowAboveMeters: Float = 1.15
    ) {
        self.hideArrowBelowMeters = hideArrowBelowMeters
        self.restoreArrowAboveMeters = max(restoreArrowAboveMeters, hideArrowBelowMeters)
    }

    public mutating func reset() {
        isInCloseRangeMode = false
        smoothedDistanceBaseline = nil
    }

    public mutating func evaluate(
        guidanceState: RadarGuidanceState,
        liveRadioDistanceMeters: Float?,
        rssiTrendDBm: Double
    ) -> ProximityGuidanceStage {
        guard let currentDistance = Self.resolveDistance(from: guidanceState, fallbackLiveDistance: liveRadioDistanceMeters) else {
            return .awaitingSignal
        }

        let trend = computeDistanceTrend(currentDistance: currentDistance, rssiTrendDBm: rssiTrendDBm)

        if isInCloseRangeMode {
            if currentDistance > restoreArrowAboveMeters {
                isInCloseRangeMode = false
            }
        } else if currentDistance <= hideArrowBelowMeters {
            isInCloseRangeMode = true
        }

        // Rule: at <= 1.0 m, never show the arrow — show only distance & whether it is shrinking or growing
        if isInCloseRangeMode {
            return .closeRangeDistanceOnly(distanceMeters: currentDistance, trend: trend)
        }

        switch guidanceState {
        case .awaitingSignal:
            return .awaitingSignal
        case let .calibratingWalk(walkedMeters, requiredMeters):
            return .calibratingForArrow(
                walkedMeters: walkedMeters,
                requiredMeters: requiredMeters,
                liveDistanceMeters: currentDistance,
                trend: trend
            )
        case let .tracking(directionInCameraSpace, _, distanceMeters, confidence):
            return .directionalArrow(
                directionInCameraSpace: directionInCameraSpace,
                distanceMeters: distanceMeters,
                confidence: confidence,
                trend: trend
            )
        }
    }

    private static func resolveDistance(
        from guidanceState: RadarGuidanceState,
        fallbackLiveDistance: Float?
    ) -> Float? {
        if case let .tracking(_, _, distanceMeters, _) = guidanceState {
            return distanceMeters
        }
        return fallbackLiveDistance
    }

    private mutating func computeDistanceTrend(
        currentDistance: Float,
        rssiTrendDBm: Double
    ) -> ProximityDistanceTrend {
        let distanceDelta: Float
        if let baseline = smoothedDistanceBaseline {
            distanceDelta = currentDistance - baseline
            smoothedDistanceBaseline = baseline * 0.30 + currentDistance * 0.70
        } else {
            distanceDelta = 0
            smoothedDistanceBaseline = currentDistance
        }

        // Immediate live radio trend takes priority on sharp reversals
        if rssiTrendDBm >= 1.0 {
            return .decreasing
        }
        if rssiTrendDBm <= -1.0 {
            return .increasing
        }

        if distanceDelta < -0.03 {
            return .decreasing
        } else if distanceDelta > 0.03 {
            return .increasing
        } else {
            return .stable
        }
    }
}

// MARK: - Tactile Feedback Profile

public struct HapticPulseProfile: Sendable, Equatable {
    private enum Constants {
        static let secondsPerMeter: Double = 0.18
        static let intervalRangeSeconds: ClosedRange<Double> = 0.12...1.2
        static let maxProximityHorizonMeters: Float = 8.0
        static let intensityRange: ClosedRange<Float> = 0.20...1.0
        static let sharpnessRange: ClosedRange<Float> = 0.25...0.95
        static let closeRangeDistanceThresholdMeters: Float = 1.2
        static let closeRangeConfidenceThreshold: Float = 0.65
    }

    public let intervalSeconds: Double
    public let intensity: Float
    public let sharpness: Float
    public let isCloseRangeFindMyReady: Bool

    public init(distanceMeters: Float, confidence: Float) {
        let rawInterval = Double(distanceMeters) * Constants.secondsPerMeter
        self.intervalSeconds = rawInterval.clamped(to: Constants.intervalRangeSeconds)

        let normalizedProximity = 1.0 - (distanceMeters / Constants.maxProximityHorizonMeters)
        self.intensity = normalizedProximity.clamped(to: Constants.intensityRange)
        self.sharpness = confidence.clamped(to: Constants.sharpnessRange)

        self.isCloseRangeFindMyReady =
            distanceMeters < Constants.closeRangeDistanceThresholdMeters &&
            confidence >= Constants.closeRangeConfidenceThreshold
    }
}

// MARK: - 1D Motion-Adaptive Kalman Filter

public struct KalmanFilter1D: Sendable {
    private static let initialErrorCovariance: Double = 4.0
    private static let motionNoiseGainPerMeter: Double = 2.0

    private var estimate: Double?
    private var errorCovariance: Double = Self.initialErrorCovariance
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
        guard let previousEstimate = estimate else {
            estimate = measurement
            return measurement
        }

        let motionProcessNoise = baseProcessNoise + Double(cameraStepMeters) * Self.motionNoiseGainPerMeter
        let predictedCovariance = errorCovariance + motionProcessNoise
        let kalmanGain = predictedCovariance / (predictedCovariance + measurementNoise)
        let updatedEstimate = previousEstimate + kalmanGain * (measurement - previousEstimate)

        estimate = updatedEstimate
        errorCovariance = (1.0 - kalmanGain) * predictedCovariance
        return updatedEstimate
    }

    public mutating func reset() {
        estimate = nil
        errorCovariance = Self.initialErrorCovariance
    }
}

// MARK: - Comparable Clamping Helper

extension Comparable {
    func clamped(to limits: ClosedRange<Self>) -> Self {
        min(max(self, limits.lowerBound), limits.upperBound)
    }
}
