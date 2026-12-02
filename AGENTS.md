# Constitution du Dépôt — Kiwi Tracker (PulseFind AR)

Ce monorepo implémente **PulseFind AR**, un localisateur spatial hybride (GPS + BLE + ARKit 3D) pour trackers Bluetooth tiers compatibles Apple Find My sans puce UWB (type UGREEN FineTrack).

## 1. Structure Cible du Monorepo

```text
kiwi-tracker/
├── AGENTS.md                         # Constitution universelle (< 90 lignes)
├── GEMINI.md                         # Directives d'orchestration Antigravity
├── .agents/
│   ├── rules/                        # Règles ciblées (Swift 6, filtrage RF, OpenAPI/RFC 9457)
│   └── skills/                       # Skills chargés à la demande + scripts de vérification
├── ios-app/                          # Module prioritaire (Phase 2)
│   ├── Packages/SpatialRadarCore/    # Swift Package pur (Swift 6, Foundation + simd uniquement)
│   └── PulseFindAR/                  # App iOS (SwiftUI, ARKit/RealityKit, CoreBluetooth, Haptics)
└── cloud-sync/                       # Module optionnel (Phase 3 sur confirmation explicite)
    ├── contracts/tracker-api.yaml    # Contrat OpenAPI 3.1 (Source de vérité)
    ├── backend-quarkus/              # API réactive Java/Quarkus + Dev Services PostgreSQL
    └── frontend-angular/             # Dashboard Angular 100 % Standalone Signals + Vitest
```

## 2. Séparation Stricte des Responsabilités (`ios-app/`)

1. **Domaine Mathématique & Spatial (`Packages/SpatialRadarCore`)** :
   - Zéro dépendance `SwiftUI`, `UIKit`, `ARKit`, `RealityKit` ou `CoreBluetooth`.
   - Contient `RSSISample`, `KalmanFilter1D`, `actor TrilaterationEngine`, `TrackingMode`, le calcul géodésique et l'analyse de signatures BLE.
   - Doit compiler et passer `swift test` directement sur macOS en ligne de commande.
2. **Capteurs Matériels (`PulseFindAR/Sensors`)** :
   - `CoreBluetooth` sur file dédiée publiant des `AsyncStream<RSSISample>`.
   - `ARKit` (`ARWorldTrackingConfiguration`) échantillonnant la pose caméra 6DoF à <= 15 Hz vers le domaine.
   - `CoreLocation` (`CLLocationManager`) pour l'azimut longue distance (> 25 m) et `CoreHaptics` pour le retour impulsionnel.
3. **Interface Utilisateur & Rendu 3D (`PulseFindAR/UI`, `@MainActor`)** :
   - Vues SwiftUI et entité flèche `RealityKit` (`AnchorEntity(.camera)`) strictement passives vis-à-vis des calculs mathématiques.
   - Respect absolu du garde-fou `Calibration Walk` : aucune flèche directionnelle affichée sous `1.5 m` de marche ou confiance `< 0.45`.

## 3. Discipline de Validation & Tests Systématiques

- **Interdiction de livraison monolithique non testée** : chaque brique générée doit être validée immédiatement par ses tests unitaires avant de passer à la couche suivante.
- Exécuter obligatoirement les scripts outillés des Skills concernés :
  - `bash .agents/skills/arkit-rssi-trilateration/scripts/run-trilateration-sim.sh`
  - `bash .agents/skills/ios-simulation-and-tests/scripts/verify-swift-package.sh`
- Aucun code backend ou frontend dans `cloud-sync/` ne peut être écrit avant validation du contrat `contracts/tracker-api.yaml`.

## 4. Conventions Git & Qualité

- Branche principale : `main`. Commits atomiques au format **Conventional Commits** (`feat(radar):`, `feat(ble):`, `test(core):`, `chore(agents):`, `docs:`).
- Ne jamais commiter de secrets, certificats, clés API, dossiers `.build/`, `DerivedData/`, `target/` ou `node_modules/`.
- Tout commit sur `main` doit compiler sans warning de concurrence Swift 6 (`StrictConcurrency`) et maintenir 100 % des tests unitaires au vert.
