import Foundation

// MARK: - Geographic Coordinate & Tracking Mode

public struct GeoCoordinate: Codable, Sendable, Equatable {
    private static let validLatitudeRange: ClosedRange<Double> = -90.0...90.0
    private static let validLongitudeRange: ClosedRange<Double> = -180.0...180.0

    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public var isValid: Bool {
        latitude.isFinite &&
        longitude.isFinite &&
        Self.validLatitudeRange.contains(latitude) &&
        Self.validLongitudeRange.contains(longitude)
    }
}

public enum TrackingMode: Sendable, Equatable {
    case gpsMacroGuidance(
        distanceMeters: Double,
        bearingDegrees: Double,
        relativeAzimuthDegrees: Double
    )
    case bleCalibrationWalk(
        walkedMeters: Float,
        requiredMeters: Float,
        smoothedRSSI: Double
    )
    case arPrecisionLock(
        guidance: RadarGuidanceState
    )
}

// MARK: - Spherical Geodesic & Azimuth Math

public enum GeoAzimuthCalculator {
    public static let earthRadiusMeters: Double = 6_371_000.0

    public static func distanceMeters(from origin: GeoCoordinate, to destination: GeoCoordinate) -> Double {
        let lat1 = origin.latitude.degreesToRadians
        let lat2 = destination.latitude.degreesToRadians
        let deltaLat = (destination.latitude - origin.latitude).degreesToRadians
        let deltaLon = (destination.longitude - origin.longitude).degreesToRadians

        let halfLatSine = sin(deltaLat / 2.0)
        let halfLonSine = sin(deltaLon / 2.0)
        let haversine =
            (halfLatSine * halfLatSine) +
            cos(lat1) * cos(lat2) * (halfLonSine * halfLonSine)

        let centralAngle = 2.0 * atan2(sqrt(max(haversine, 0.0)), sqrt(max(1.0 - haversine, 0.0)))
        return earthRadiusMeters * centralAngle
    }

    public static func forwardAzimuthDegrees(from origin: GeoCoordinate, to destination: GeoCoordinate) -> Double {
        let lat1 = origin.latitude.degreesToRadians
        let lat2 = destination.latitude.degreesToRadians
        let deltaLon = (destination.longitude - origin.longitude).degreesToRadians

        let y = sin(deltaLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(deltaLon)
        let bearingDegrees = atan2(y, x).radiansToDegrees
        return fmod(bearingDegrees + 360.0, 360.0)
    }

    /// Signed relative angle in `[-180, +180]` degrees (positive = turn right, negative = turn left).
    public static func relativeAzimuthDegrees(targetBearing: Double, userTrueHeading: Double) -> Double {
        let normalized = fmod(targetBearing - userTrueHeading + 540.0, 360.0) - 180.0
        return normalized == -180.0 ? 180.0 : normalized
    }
}

private extension Double {
    var degreesToRadians: Double { self * .pi / 180.0 }
    var radiansToDegrees: Double { self * 180.0 / .pi }
}

// MARK: - Map Link & Coordinate Share Parser

public enum CoordinateShareParser {
    private static let supportedMapQueryKeys = ["ll", "q", "sll", "center", "daddr", "destination"]
    private static let coordinatePairPattern = #"(-?\d{1,2}(?:\.\d+)?)\s*,\s*(-?\d{1,3}(?:\.\d+)?)"#
    private static let coordinatePairRegex = try? NSRegularExpression(pattern: coordinatePairPattern)

    /// Parses coordinates shared from Apple Find My / Apple Maps, Google Maps, `geo:` URIs, or raw `"lat, lon"` text.
    public static func parse(_ rawInput: String) -> GeoCoordinate? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let geoCoordinate = parseGeoURI(trimmed) {
            return geoCoordinate
        }
        if let urlCoordinate = parseMapURL(trimmed) {
            return urlCoordinate
        }
        return extractFirstCoordinatePair(from: trimmed)
    }

    private static func parseGeoURI(_ input: String) -> GeoCoordinate? {
        guard input.lowercased().hasPrefix("geo:") else { return nil }
        let withoutScheme = String(input.dropFirst("geo:".count))
        let withoutQuery = withoutScheme.split(separator: "?", maxSplits: 1).first.map(String.init) ?? withoutScheme
        let coordinateSegment = withoutQuery.split(separator: ";", maxSplits: 1).first.map(String.init) ?? withoutQuery
        return parseLatLonPair(coordinateSegment)
    }

    private static func parseMapURL(_ input: String) -> GeoCoordinate? {
        guard let components = URLComponents(string: input) else { return nil }

        if let queryItems = components.queryItems {
            for key in supportedMapQueryKeys {
                if let rawValue = queryItems.first(where: { $0.name.lowercased() == key })?.value,
                   let coordinate = extractFirstCoordinatePair(from: rawValue) {
                    return coordinate
                }
            }
        }

        // Google Maps path format: /maps/place/.../@48.8566,2.3522,17z
        if let atMarker = components.path.range(of: "@") {
            let suffix = components.path[atMarker.upperBound...]
            let parts = suffix.split(separator: ",")
            if parts.count >= 2,
               let coordinate = parseLatLonPair("\(parts[0]),\(parts[1])") {
                return coordinate
            }
        }

        return nil
    }

    private static func parseLatLonPair(_ pair: String) -> GeoCoordinate? {
        let parts = pair.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2,
              let latitude = Double(parts[0]),
              let longitude = Double(parts[1]) else {
            return nil
        }
        let coordinate = GeoCoordinate(latitude: latitude, longitude: longitude)
        return coordinate.isValid ? coordinate : nil
    }

    private static func extractFirstCoordinatePair(from text: String) -> GeoCoordinate? {
        guard let regex = coordinatePairRegex else { return nil }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)

        guard let match = regex.firstMatch(in: text, range: fullRange),
              match.numberOfRanges == 3,
              let latRange = Range(match.range(at: 1), in: text),
              let lonRange = Range(match.range(at: 2), in: text),
              let latitude = Double(text[latRange]),
              let longitude = Double(text[lonRange]) else {
            return nil
        }

        let coordinate = GeoCoordinate(latitude: latitude, longitude: longitude)
        return coordinate.isValid ? coordinate : nil
    }
}

// MARK: - Hybrid GPS -> BLE -> AR Handoff State Machine

/// State machine coordinating seamless handoff from outdoor GPS (`> 25 m`) to BLE calibration walk and AR 3D precision lock.
public struct HybridTrackingStateMachine: Sendable {
    public typealias GPSFallbackContext = (user: GeoCoordinate, target: GeoCoordinate, heading: Double)

    public let handoffRSSIThresholdDBm: Double = -85.0
    public let requiredHandoffSamples: Int = 3
    public let handoffWindowSeconds: TimeInterval = 3.0
    public let bleLossTimeoutSeconds: TimeInterval = 8.0
    public let weakFallbackRSSIDBm: Double = -95.0
    public let consecutiveWeakFallbackCount: Int = 5

    private var candidateHandoffTimestamps: [TimeInterval] = []
    private var lastValidBLETimestamp: TimeInterval?
    private var consecutiveWeakSamples: Int = 0
    private var lastSmoothedRSSI: Double = -100.0
    private var isInBLESession: Bool = false

    public private(set) var currentMode: TrackingMode = .gpsMacroGuidance(
        distanceMeters: 0,
        bearingDegrees: 0,
        relativeAzimuthDegrees: 0
    )

    public init() {}

    public mutating func updateLocation(
        userCoordinate: GeoCoordinate,
        targetCoordinate: GeoCoordinate,
        userTrueHeading: Double,
        now: TimeInterval
    ) -> TrackingMode {
        if hasBLESessionTimedOut(at: now) {
            dropToGPSMode()
        }

        guard !isInBLESession else { return currentMode }

        let distance = GeoAzimuthCalculator.distanceMeters(from: userCoordinate, to: targetCoordinate)
        let bearing = GeoAzimuthCalculator.forwardAzimuthDegrees(from: userCoordinate, to: targetCoordinate)
        let relativeAzimuth = GeoAzimuthCalculator.relativeAzimuthDegrees(
            targetBearing: bearing,
            userTrueHeading: userTrueHeading
        )

        currentMode = .gpsMacroGuidance(
            distanceMeters: distance,
            bearingDegrees: bearing,
            relativeAzimuthDegrees: relativeAzimuth
        )
        return currentMode
    }

    public mutating func ingestBLERadarUpdate(
        smoothedRSSI: Double,
        guidance: RadarGuidanceState,
        timestamp: TimeInterval,
        fallbackGPS: GPSFallbackContext? = nil
    ) -> TrackingMode {
        guard guidance != .awaitingSignal else { return currentMode }

        lastValidBLETimestamp = timestamp
        lastSmoothedRSSI = smoothedRSSI

        if !isInBLESession {
            guard tryAcquireBLELock(smoothedRSSI: smoothedRSSI, timestamp: timestamp) else {
                return currentMode
            }
        } else if shouldFallbackToGPSForSustainedWeakSignal(smoothedRSSI: smoothedRSSI) {
            dropToGPSMode()
            guard let gps = fallbackGPS else { return currentMode }
            return updateLocation(
                userCoordinate: gps.user,
                targetCoordinate: gps.target,
                userTrueHeading: gps.heading,
                now: timestamp
            )
        }

        currentMode = Self.mode(for: guidance, smoothedRSSI: smoothedRSSI, fallback: currentMode)
        return currentMode
    }

    // MARK: - Transition Helpers

    private func hasBLESessionTimedOut(at now: TimeInterval) -> Bool {
        guard isInBLESession, let lastBLE = lastValidBLETimestamp else { return false }
        return (now - lastBLE) > bleLossTimeoutSeconds
    }

    private mutating func tryAcquireBLELock(smoothedRSSI: Double, timestamp: TimeInterval) -> Bool {
        guard smoothedRSSI > handoffRSSIThresholdDBm else { return false }

        candidateHandoffTimestamps.append(timestamp)
        let windowCutoff = timestamp - handoffWindowSeconds
        candidateHandoffTimestamps.removeAll { $0 < windowCutoff }

        guard candidateHandoffTimestamps.count >= requiredHandoffSamples else {
            return false
        }

        isInBLESession = true
        consecutiveWeakSamples = 0
        return true
    }

    private mutating func shouldFallbackToGPSForSustainedWeakSignal(smoothedRSSI: Double) -> Bool {
        guard smoothedRSSI < weakFallbackRSSIDBm else {
            consecutiveWeakSamples = 0
            return false
        }
        consecutiveWeakSamples += 1
        return consecutiveWeakSamples >= consecutiveWeakFallbackCount
    }

    private static func mode(
        for guidance: RadarGuidanceState,
        smoothedRSSI: Double,
        fallback: TrackingMode
    ) -> TrackingMode {
        switch guidance {
        case .awaitingSignal:
            return fallback
        case let .calibratingWalk(walkedMeters, requiredMeters):
            return .bleCalibrationWalk(
                walkedMeters: walkedMeters,
                requiredMeters: requiredMeters,
                smoothedRSSI: smoothedRSSI
            )
        case .tracking:
            return .arPrecisionLock(guidance: guidance)
        }
    }

    private mutating func dropToGPSMode() {
        isInBLESession = false
        candidateHandoffTimestamps.removeAll(keepingCapacity: true)
        consecutiveWeakSamples = 0
    }
}
