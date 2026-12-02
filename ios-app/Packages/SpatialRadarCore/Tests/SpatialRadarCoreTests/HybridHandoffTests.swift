import Foundation
import simd
import Testing
@testable import SpatialRadarCore

@Suite("Hybrid GPS Azimuth, Share Link Parser & BLE Handoff State Machine")
struct HybridHandoffTests {

    @Test("Computes accurate Haversine distance and true forward azimuth")
    func computesHaversineAndForwardAzimuth() {
        // Due north ~111.195 m (0.001 degree latitude)
        let start = GeoCoordinate(latitude: 48.8566, longitude: 2.3522)
        let dueNorth = GeoCoordinate(latitude: 48.8576, longitude: 2.3522)

        let distance = GeoAzimuthCalculator.distanceMeters(from: start, to: dueNorth)
        let bearing = GeoAzimuthCalculator.forwardAzimuthDegrees(from: start, to: dueNorth)
        let relativeTurnLeft = GeoAzimuthCalculator.relativeAzimuthDegrees(targetBearing: bearing, userTrueHeading: 45.0)

        #expect(abs(distance - 111.2) < 1.5)
        #expect(bearing < 0.5 || bearing > 359.5)
        #expect(abs(relativeTurnLeft - (-45.0)) < 0.5)
    }

    @Test("Parses Apple Maps, Google Maps, geo: URI, and raw decimal coordinates")
    func parsesSharedMapCoordinates() {
        let appleMaps = CoordinateShareParser.parse("https://maps.apple.com/?ll=48.8584,2.2945&q=FineTrack")
        let googleMaps = CoordinateShareParser.parse("https://www.google.com/maps/place/Tracker/@45.7640,4.8357,17z")
        let geoURI = CoordinateShareParser.parse("geo:43.6047,1.4442?z=18")
        let rawText = CoordinateShareParser.parse("Dernière position Localiser : 48.8566, 2.3522")
        let invalidOutOfBounds = CoordinateShareParser.parse("95.1234, 200.5678")

        #expect(appleMaps == GeoCoordinate(latitude: 48.8584, longitude: 2.2945))
        #expect(googleMaps == GeoCoordinate(latitude: 45.7640, longitude: 4.8357))
        #expect(geoURI == GeoCoordinate(latitude: 43.6047, longitude: 1.4442))
        #expect(rawText == GeoCoordinate(latitude: 48.8566, longitude: 2.3522))
        #expect(invalidOutOfBounds == nil)
    }

    @Test("Transitions GPS -> BLE Calibration Walk -> AR Precision Lock and resists oscillation via hysteresis")
    func stateMachineTransitionsWithAntiOscillationHysteresis() {
        var machine = HybridTrackingStateMachine()
        let userCoord = GeoCoordinate(latitude: 48.8566, longitude: 2.3522)
        let targetCoord = GeoCoordinate(latitude: 48.8570, longitude: 2.3522)

        let initialMode = machine.updateLocation(
            userCoordinate: userCoord,
            targetCoordinate: targetCoord,
            userTrueHeading: 0.0,
            now: 100.0
        )
        if case let .gpsMacroGuidance(distanceMeters, _, _) = initialMode {
            #expect(distanceMeters > 35.0)
        } else {
            Issue.record("Expected .gpsMacroGuidance initially")
        }

        let calibratingState = RadarGuidanceState.calibratingWalk(walkedMeters: 0.6, requiredMeters: 1.5)

        // 3 samples > -85 dBm within 3.0s trigger handoff to BLE Calibration Walk
        _ = machine.ingestBLERadarUpdate(smoothedRSSI: -81.0, guidance: calibratingState, timestamp: 101.0)
        _ = machine.ingestBLERadarUpdate(smoothedRSSI: -80.0, guidance: calibratingState, timestamp: 101.8)
        let handoffMode = machine.ingestBLERadarUpdate(smoothedRSSI: -79.0, guidance: calibratingState, timestamp: 102.4)

        #expect(handoffMode == .bleCalibrationWalk(walkedMeters: 0.6, requiredMeters: 1.5, smoothedRSSI: -79.0))

        // Brief body-shadow dip to -89 dBm must NOT bounce back to GPS mode (hysteresis protects session)
        let shadowedMode = machine.ingestBLERadarUpdate(smoothedRSSI: -89.0, guidance: calibratingState, timestamp: 103.0)
        #expect(shadowedMode == .bleCalibrationWalk(walkedMeters: 0.6, requiredMeters: 1.5, smoothedRSSI: -89.0))

        // Once TrilaterationEngine reaches .tracking, upgrades to .arPrecisionLock
        let lockedGuidance = RadarGuidanceState.tracking(
            directionInCameraSpace: simd_float3(0, 0, -1),
            worldEstimate: simd_float3(1.2, 0, -1.8),
            distanceMeters: 2.1,
            confidence: 0.72
        )
        let arMode = machine.ingestBLERadarUpdate(smoothedRSSI: -68.0, guidance: lockedGuidance, timestamp: 105.0)
        #expect(arMode == .arPrecisionLock(guidance: lockedGuidance))

        // Complete radio loss > 8.0s cleanly falls back to GPS Macro Guidance
        let fallbackMode = machine.updateLocation(
            userCoordinate: userCoord,
            targetCoordinate: targetCoord,
            userTrueHeading: 10.0,
            now: 114.5
        )
        if case .gpsMacroGuidance = fallbackMode {
            // Expected fallback after > 8.0s BLE silence
        } else {
            Issue.record("Expected fallback to .gpsMacroGuidance after > 8.0s BLE silence, got \(fallbackMode)")
        }
    }
}
