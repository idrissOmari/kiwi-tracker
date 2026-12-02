# Kiwi Tracker — PulseFind AR

Application iOS de localisation spatiale hybride (**GPS + Bluetooth Low Energy + Réalité Augmentée 3D**) conçue pour retrouver précisément les trackers compatibles réseau *Apple Find My* dépourvus de puce UWB (type **UGREEN FineTrack**).

## Architecture Monorepo (Skill-First)

- **`AGENTS.md` & `GEMINI.md`** : Constitution du dépôt et directives d'orchestration Antigravity.
- **`.agents/rules/`** : Garde-fous contextuels (Swift 6 Strict Concurrency, filtrage RF/Kalman, gouvernance microservices OpenAPI 3.1 / RFC 9457).
- **`.agents/skills/`** : Briques d'expertise chargées à la demande par trigger sémantique accompagnées de leurs scripts de validation CLI.
- **`ios-app/`** *(Phase 2)* :
  - `Packages/SpatialRadarCore` : Domaine mathématique pur Swift 6 (`KalmanFilter1D`, `TrilaterationEngine` Monte-Carlo 3D, `TrackingMode`, parseur BLE `0x004C`), testable sur macOS sans simulateur AR.
  - `PulseFindAR` : Application SwiftUI + `ARKit` / `RealityKit` + `CoreBluetooth` + `CoreLocation` + `CoreHaptics`.
- **`cloud-sync/`** *(Phase 3 — Optionnel)* : Contrat `OpenAPI 3.1`, backend réactif **Java / Quarkus** et dashboard **Angular Standalone Signals + Vitest**.
