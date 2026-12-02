---
trigger: glob
globs: "ios-app/**/*.swift, ios-app/**/*.plist, **/Package.swift"
description: "Règles Swift 6 Strict Concurrency, isolation actor/MainActor, découplage ARKit 60 FPS / CoreBluetooth et permissions Info.plist."
---

# Règles Swift 6 Concurrency & Capteurs Matériels

1. **Swift 6 Strict Concurrency obligatoire (`swift-tools-version: 6.0`)** :
   - Toutes les structures de données traversant les frontières de concurrence (`RSSISample`, `RadarGuidanceState`, `BLEAdvertisementPacket`, `TrackerFingerprint`, `TrackingMode`) doivent être `Sendable` et `Equatable`.
   - Interdiction d'utiliser `@unchecked Sendable` dans le domaine `SpatialRadarCore`.

2. **Séparation stricte `actor` vs `@MainActor`** :
   - Le traitement du signal radio, le filtre de Kalman et le filtre particulaire 3D s'exécutent exclusivement dans un `actor` dédié (`TrilaterationEngine`).
   - `@MainActor` est réservé uniquement aux vues SwiftUI, aux coordinateurs d'état UI (`@Observable @MainActor`) et à la mise à jour visuelle de l'entité `RealityKit`.

3. **Découplage fréquentiel ARKit (60 FPS) / CoreBluetooth (1 à 10 Hz)** :
   - Ne jamais bloquer `ARSessionDelegate.session(_:didUpdate:)` ni y allouer de collections lourdes.
   - Échantillonner (throttler) la matrice `frame.camera.transform` (`simd_float4x4`) à **15 Hz maximum** avant transmission asynchrone au domaine.
   - Instancier `CBCentralManager` sur une `DispatchQueue` dédiée (`qos: .userInitiated`) avec `CBCentralManagerScanOptionAllowDuplicatesKey: true` et exposer les mesures via un `AsyncStream<RSSISample>`.

4. **Pureté du package `SpatialRadarCore`** :
   - Aucun `import SwiftUI`, `import UIKit`, `import ARKit` ou `import RealityKit` n'est autorisé dans `ios-app/Packages/SpatialRadarCore` afin de garantir l'exécution native de `swift test` sur macOS.

5. **Déclarations `Info.plist` obligatoires** :
   - `NSBluetoothAlwaysUsageDescription` : scan continu des balises BLE de proximité pour estimer la distance au tracker.
   - `NSCameraUsageDescription` : suivi odométrique 6DoF ARKit et affichage de la flèche de guidage 3D en réalité augmentée.
   - `NSLocationWhenInUseUsageDescription` : guidage boussole et azimut GPS vers la dernière position connue à longue distance (> 25 m).
