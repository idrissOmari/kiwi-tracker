import Foundation
import SpatialRadarCore

/// Persists the user's `TrackerCatalog` in `UserDefaults` and handles one-time v1 fingerprint migration.
struct TrackerCatalogStore {
    private static let catalogStorageKey = "com.kiwi.tracker.catalog.v2"
    private static let legacyFingerprintStorageKey = "com.kiwi.tracker.enrolledFingerprint"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadCatalog() -> TrackerCatalog {
        if let data = defaults.data(forKey: Self.catalogStorageKey),
           let decoded = try? JSONDecoder().decode(TrackerCatalog.self, from: data) {
            return decoded
        }

        if let migrated = migrateLegacyTrackerIfAvailable() {
            return migrated
        }

        return TrackerCatalog()
    }

    func saveCatalog(_ catalog: TrackerCatalog) {
        guard let encoded = try? JSONEncoder().encode(catalog) else { return }
        defaults.set(encoded, forKey: Self.catalogStorageKey)
    }

    /// Migrates a legacy v1 single-tracker record only when it was genuinely enrolled on hardware.
    private func migrateLegacyTrackerIfAvailable() -> TrackerCatalog? {
        guard let legacyData = defaults.data(forKey: Self.legacyFingerprintStorageKey),
              let legacyTracker = try? JSONDecoder().decode(TrackerFingerprint.self, from: legacyData),
              legacyTracker.activeSessionPeripheralID != nil else {
            return nil
        }

        let migratedCatalog = TrackerCatalog(
            trackers: [legacyTracker],
            selectedTrackerID: legacyTracker.id
        )
        saveCatalog(migratedCatalog)
        return migratedCatalog
    }
}
