import Foundation

public struct GeoCoordinate: Codable, Sendable, Equatable {
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public var isValid: Bool {
        latitude.isFinite && longitude.isFinite &&
        (-90.0...90.0).contains(latitude) &&
        (-180.0...180.0).contains(longitude)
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

public enum GeoAzimuthCalculator {
    public static let earthRadiusMeters: Double = 6_371_000.0

    public static func distanceMeters(from origin: GeoCoordinate, to destination: GeoCoordinate) -> Double {
        let lat1 = origin.latitude * .pi / 180.0
        let lat2 = destination.latitude * .pi / 180.0
        let dLat = (destination.latitude - origin.latitude) * .pi / 180.0
        let dLon = (destination.longitude - origin.longitude) * .pi / 180.0

        let a = sin(dLat / 2.0) * sin(dLat / 2.0) +
                cos(lat1) * cos(lat2) * sin(dLon / 2.0) * sin(dLon / 2.0)
        let c = 2.0 * atan2(sqrt(max(a, 0.0)), sqrt(max(1.0 - a, 0.0)))
        return earthRadiusMeters * c
    }

    public static func forwardAzimuthDegrees(from origin: GeoCoordinate, to destination: GeoCoordinate) -> Double {
        let lat1 = origin.latitude * .pi / 180.0
        let lat2 = destination.latitude * .pi / 180.0
        let dLon = (destination.longitude - origin.longitude) * .pi / 180.0

        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let radians = atan2(y, x)
        let degrees = radians * 180.0 / .pi
        return fmod(degrees + 360.0, 360.0)
    }

    /// Signed relative angle in [-180, +180] degrees (positive = turn right, negative = turn left).
    public static func relativeAzimuthDegrees(targetBearing: Double, userTrueHeading: Double) -> Double {
        let normalized = fmod(targetBearing - userTrueHeading + 540.0, 360.0) - 180.0
        return normalized == -180.0 ? 180.0 : normalized
    }
}

public enum CoordinateShareParser {
    /// Parses coordinates shared from Apple Find My / Apple Maps, Google Maps, `geo:` URIs, or raw `"lat, lon"` text.
    public static func parse(_ rawInput: String) -> GeoCoordinate? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Standard geo:lat,lon(?q=...) URI
        if trimmed.lowercased().hasPrefix("geo:") {
            let afterScheme = String(trimmed.dropFirst(4))
            let coordPart = afterScheme.split(separator: "?", maxSplits: 1).first.map(String.init) ?? afterScheme
            let withoutParams = coordPart.split(separator: ";", maxSplits: 1).first.map(String.init) ?? coordPart
            if let coord = parseLatLonPair(withoutParams) {
                return coord
            }
        }

        // 2. URL query parameters (Apple Maps ?ll=lat,lon, ?q=lat,lon, ?sll=lat,lon, ?center=lat,lon)
        if let components = URLComponents(string: trimmed) {
            let candidateKeys = ["ll", "q", "sll", "center", "daddr", "destination"]
            if let queryItems = components.queryItems {
                for key in candidateKeys {
                    if let value = queryItems.first(where: { $0.name.lowercased() == key })?.value,
                       let coord = extractFirstCoordinatePair(from: value) {
                        return coord
                    }
                }
            }
            // Google Maps path style: /maps/place/.../@48.8566,2.3522,17z
            if let atRange = components.path.range(of: "@") {
                let tail = String(components.path[atRange.upperBound...])
                let parts = tail.split(separator: ",")
                if parts.count >= 2,
                   let coord = parseLatLonPair("\(parts[0]),\(parts[1])") {
                    return coord
                }
            }
        }

        // 3. Fallback regex extraction on arbitrary pasted share text or raw "48.8566, 2.3522"
        return extractFirstCoordinatePair(from: trimmed)
    }

    private static func parseLatLonPair(_ pair: String) -> GeoCoordinate? {
        let parts = pair.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2,
              let lat = Double(parts[0]),
              let lon = Double(parts[1]) else {
            return nil
        }
        let coordinate = GeoCoordinate(latitude: lat, longitude: lon)
        return coordinate.isValid ? coordinate : nil
    }

    private static func extractFirstCoordinatePair(from text: String) -> GeoCoordinate? {
        let pattern = #"(-?\d{1,2}(?:\.\d+)?)\s*,\s*(-?\d{1,3}(?:\.\d+)?)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              match.numberOfRanges == 3,
              let latRange = Range(match.range(at: 1), in: text),
              let lonRange = Range(match.range(at: 2), in: text),
              let lat = Double(text[latRange]),
              let lon = Double(text[lonRange]) else {
            return nil
        }
        let coordinate = GeoCoordinate(latitude: lat, longitude: lon)
        return coordinate.isValid ? coordinate : nil
    }
}

/// State machine coordinating seamless handoff from outdoor GPS (> 25m) to BLE calibration walk and AR 3D precision lock.
public struct HybridTrackingStateMachine: Sendable {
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
        if isInBLESession,
           let lastBLE = lastValidBLETimestamp,
           (now - lastBLE) > bleLossTimeoutSeconds {
            dropToGPSMode()
        }

        if !isInBLESession {
            let distance = GeoAzimuthCalculator.distanceMeters(from: userCoordinate, to: targetCoordinate)
            let bearing = GeoAzimuthCalculator.forwardAzimuthDegrees(from: userCoordinate, to: targetCoordinate)
            let relative = GeoAzimuthCalculator.relativeAzimuthDegrees(
                targetBearing: bearing,
                userTrueHeading: userTrueHeading
            )
            currentMode = .gpsMacroGuidance(
                distanceMeters: distance,
                bearingDegrees: bearing,
                relativeAzimuthDegrees: relative
            )
        }
        return currentMode
    }

    public mutating func ingestBLERadarUpdate(
        smoothedRSSI: Double,
        guidance: RadarGuidanceState,
        timestamp: TimeInterval,
        fallbackGPS: (user: GeoCoordinate, target: GeoCoordinate, heading: Double)? = nil
    ) -> TrackingMode {
        guard guidance != .awaitingSignal else { return currentMode }

        lastValidBLETimestamp = timestamp
        lastSmoothedRSSI = smoothedRSSI

        if !isInBLESession {
            if smoothedRSSI > handoffRSSIThresholdDBm {
                candidateHandoffTimestamps.append(timestamp)
                let cutoff = timestamp - handoffWindowSeconds
                candidateHandoffTimestamps.removeAll { $0 < cutoff }
                if candidateHandoffTimestamps.count >= requiredHandoffSamples {
                    isInBLESession = true
                    consecutiveWeakSamples = 0
                }
            }
            if !isInBLESession {
                return currentMode
            }
        } else {
            // Anti-oscillation hysteresis while locked onto BLE/AR
            if smoothedRSSI < weakFallbackRSSIDBm {
                consecutiveWeakSamples += 1
                if consecutiveWeakSamples >= consecutiveWeakFallbackCount {
                    dropToGPSMode()
                    if let gps = fallbackGPS {
                        return updateLocation(
                            userCoordinate: gps.user,
                            targetCoordinate: gps.target,
                            userTrueHeading: gps.heading,
                            now: timestamp
                        )
                    }
                    return currentMode
                }
            } else {
                consecutiveWeakSamples = 0
            }
        }

        switch guidance {
        case .awaitingSignal:
            return currentMode
        case let .calibratingWalk(walkedMeters, requiredMeters):
            currentMode = .bleCalibrationWalk(
                walkedMeters: walkedMeters,
                requiredMeters: requiredMeters,
                smoothedRSSI: smoothedRSSI
            )
        case .tracking:
            currentMode = .arPrecisionLock(guidance: guidance)
        }
        return currentMode
    }

    private mutating func dropToGPSMode() {
        isInBLESession = false
        candidateHandoffTimestamps.removeAll(keepingCapacity: true)
        consecutiveWeakSamples = 0
    }
}
