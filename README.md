# Kiwi Tracker — PulseFind AR

Application iOS de localisation spatiale hybride (**GPS + Bluetooth Low Energy + Réalité Augmentée 3D**) conçue pour retrouver précisément les trackers compatibles réseau *Apple Find My* dépourvus de puce UWB (type **UGREEN FineTrack**), accompagnée de son module optionnel de synchronisation cloud.

## Architecture du Monorepo (Skill-First)

- **`AGENTS.md` & `GEMINI.md`** : Constitution du dépôt et directives d'orchestration Antigravity.
- **`.agents/rules/`** : Garde-fous contextuels (Swift 6 Strict Concurrency, filtrage RF/Kalman, gouvernance microservices OpenAPI 3.1 / RFC 9457).
- **`.agents/skills/`** : 5 Skills chargés à la demande par trigger sémantique accompagnés de leurs scripts de validation CLI.
- **`ios-app/`** :
  - `Packages/SpatialRadarCore` : Domaine mathématique pur Swift 6 (`KalmanFilter1D`, `TrilaterationEngine` Monte-Carlo 3D à 400 particules, `TrackingMode`, parseur BLE `0x004C`), testable sur macOS sans simulateur AR.
  - `PulseFindAR` (`PulseFindAR.xcodeproj`) : Application SwiftUI + `ARKit` / `RealityKit` (`AnchorEntity(.camera)`) + `CoreBluetooth` + `CoreLocation` + `CoreHaptics`.
- **`cloud-sync/`** :
  - `contracts/tracker-api.yaml` : Spécification Contract-First **OpenAPI 3.1.0** (erreurs **RFC 9457**, OIDC/JWT, `Idempotency-Key`, OpenTelemetry `traceparent`).
  - `backend-quarkus/` : API **Java 25 / Quarkus** (`quarkus-rest-jackson`, Panache PostgreSQL Dev Services, SmallRye JWT, OpenTelemetry, `@QuarkusTest`).
  - `frontend-angular/` : Banc d'étalonnage RF et suivi de positions **Angular 21** 100 % Standalone Zoneless **Signals** + **Vitest**.

## Commandes de Validation Rapide

```bash
# 1. Simulations Monte-Carlo & tests Swift 6 du domaine iOS
bash .agents/skills/arkit-rssi-trilateration/scripts/run-trilateration-sim.sh
bash .agents/skills/ios-simulation-and-tests/scripts/verify-swift-package.sh

# 2. Audit complet OpenAPI 3.1 + @QuarkusTest + Vitest + Build Angular AOT
bash .agents/skills/fullstack-sync-contract/scripts/verify-cloud-sync.sh
```
