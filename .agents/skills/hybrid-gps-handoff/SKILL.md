---
name: hybrid-gps-handoff
description: >
  Implémente le guidage extérieur longue distance (> 25 m), l'importation de coordonnées GPS
  depuis Plans/Localiser, le calcul d'azimut géodésique (CLLocationManager + cap vrai) et la
  machine à états TrackingMode gérant la bascule automatique GPS vers BLE puis radar AR.
  Activer dès que la tâche touche à la géolocalisation, à la boussole ou au handoff GPS/BLE.
---

# Skill : Guidage Hybride GPS Macro & Handoff Automatique vers BLE/AR

## 1. Principe Opérationnel

Les trackers compatibles *Apple Find My* remontent leur dernière position GPS via le réseau collaboratif Apple (consultable dans *Localiser* et partageable vers *Plans*), mais ne disposent pas d'API publique Apple pour lire ce point directement. L'approche hybride combine donc :
1. **Importation rapide des coordonnées** partagées depuis *Localiser* / *Plans* (URL Apple Maps, Google Maps, URI `geo:` ou presse-papiers).
2. **Guidage macro boussole + caméra (`> 25 m`)** jusqu'à entrer dans la bulle radio Bluetooth du tracker.
3. **Bascule automatique sans couture (`Handoff`)** dès que le scanner BLE capte un signal stable (`> -85 dBm`).

---

## 2. Machine à États `TrackingMode` (`SpatialRadarCore`)

Implémenter la machine à états déterministe avec hystérésis dans `ios-app/Packages/SpatialRadarCore` :

```swift
import Foundation

public struct GeoCoordinate: Codable, Sendable, Equatable {
    public let latitude: Double
    public let longitude: Double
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
```

### Règles de Transition & Hystérésis Anti-Oscillation
1. **`gpsMacroGuidance` -> `bleCalibrationWalk`** :
   - Déclenchée automatiquement dès réception d'au moins **3 échantillons BLE valides en moins de `3.0 s`** avec `smoothedRSSI > -85.0 dBm` (même si la distance GPS estimée affiche encore 28 m à cause de l'imprécision GPS indoor).
2. **`bleCalibrationWalk` -> `arPrecisionLock`** :
   - Déclenchée dès que `TrilaterationEngine.ingest(...)` retourne `.tracking(...)` (`walkedMeters >= 1.5 m` et `confidence >= 0.45`).
3. **Repli `bleCalibrationWalk` / `arPrecisionLock` -> `gpsMacroGuidance`** :
   - Appliquer une **hystérésis stricte** : ne revenir en mode GPS que si aucune trame BLE n'est reçue pendant `> 8.0 s` OU si `smoothedRSSI < -95.0 dBm` sur 5 mesures consécutives (évite tout clignotement d'interface lors d'un masquage corporel bref).

---

## 3. Calculs Géodésiques & Importation d'URL (`SpatialRadarCore`)

1. **Distance Haversine & Cap Vrai (`GeoAzimuthCalculator`)** :
   - Rayon terrestre moyen `R = 6_371_000.0` m.
   - Cap initial (*Forward Azimuth*) en degrés `[0°, 360°[` :
     `theta = atan2(sin(dLon) * cos(lat2), cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon))`
   - Azimut relatif signé `[-180°, +180°]` pour orienter l'indicateur tête haute :
     `relative = fmod((bearing - userTrueHeading + 540.0), 360.0) - 180.0`.
   - Côté `CLLocationManager`, privilégier `CLHeading.trueHeading` si `>= 0`, sinon replier sur `CLHeading.magneticHeading`.
2. **Parseur de liens partagés (`CoordinateShareParser`)** :
   - Supporter les permaliens Apple Plans (`https://maps.apple.com/?ll=48.8566,2.3522` ou `?q=48.8566,2.3522`), Google Maps (`@48.8566,2.3522`), URI standard `geo:48.8566,2.3522` et chaînes brutes `"48.8566, 2.3522"`.
   - Valider systématiquement les bornes géographiques (`latitude` dans `[-90, 90]`, `longitude` dans `[-180, 180]`).

---

## 4. Validation Automatisée

Vérifier les formules géodésiques, le parseur d'URL et l'hystérésis de transition via :
[verify-gps-handoff.sh](./scripts/verify-gps-handoff.sh)
