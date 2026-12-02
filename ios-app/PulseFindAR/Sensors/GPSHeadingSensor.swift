import CoreLocation
import Foundation
import SpatialRadarCore

public struct GeoHeadingSnapshot: Sendable, Equatable {
    public let coordinate: GeoCoordinate?
    public let headingDegrees: Double
    public let timestamp: TimeInterval
}

/// Wraps `CLLocationManager` to provide outdoor GPS location and true compass heading (> 25 m macro mode).
@MainActor
public final class GPSHeadingSensor: NSObject {
    private let manager = CLLocationManager()
    private var latestCoordinate: GeoCoordinate?
    private var latestHeadingDegrees: Double = 0.0
    private var continuation: AsyncStream<GeoHeadingSnapshot>.Continuation?

    public override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 1.0
        manager.headingFilter = 2.0
    }

    public func updates() -> AsyncStream<GeoHeadingSnapshot> {
        AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            self.continuation?.finish()
            self.continuation = continuation
            self.startUpdates()

            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.stopUpdates()
                }
            }
        }
    }

    public func startUpdates() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() {
            manager.startUpdatingHeading()
        }
    }

    public func stopUpdates() {
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
        continuation = nil
    }

    private func emitSnapshot() {
        let snapshot = GeoHeadingSnapshot(
            coordinate: latestCoordinate,
            headingDegrees: latestHeadingDegrees,
            timestamp: ProcessInfo.processInfo.systemUptime
        )
        continuation?.yield(snapshot)
    }
}

extension GPSHeadingSensor: CLLocationManagerDelegate {
    nonisolated public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self else { return }
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                self.manager.startUpdatingLocation()
                if CLLocationManager.headingAvailable() {
                    self.manager.startUpdatingHeading()
                }
            }
        }
    }

    nonisolated public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        let coord = GeoCoordinate(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.latestCoordinate = coord
            self.emitSnapshot()
        }
    }

    nonisolated public func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let resolvedHeading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.latestHeadingDegrees = resolvedHeading
            self.emitSnapshot()
        }
    }
}
