---
name: ios-simulation-and-tests
description: >
  Fournit l'infrastructure de tests unitaires Swift Testing (@Test, #expect), le générateur
  déterministe de trajectoires 3D synthétiques (marche en L et en cercle) avec bruit radio multipath
  indoor, et le script CLI de validation complète du package SpatialRadarCore.
  Activer dès qu'il faut écrire, exécuter ou déboguer des tests unitaires ou des simulations radio iOS.
---

# Skill : Simulation Multipath 3D & Tests Unitaires Swift Testing

## 1. Standards de Test (`Swift Testing` — Swift 6)

1. Utiliser exclusivement le framework moderne `import Testing` (`@Suite`, `@Test`, `#expect`, `#require`) dans `ios-app/Packages/SpatialRadarCore/Tests/SpatialRadarCoreTests/`.
2. **Déterminisme absolu en CI / CLI** :
   - Pour les tests de Monte-Carlo et de bruit radio gaussien, injecter un générateur pseudo-aléatoire à graine fixe (`SplitMix64` + transformation de Box-Muller) afin d'éliminer toute instabilité aléatoire (*flakiness*) d'une exécution à l'autre.

---

## 2. Générateur de Trajectoires 3D & Canal Radio Synthétique (`SyntheticWalkSimulator`)

Simuler sur macOS le couple `(ARFrame.camera.transform, RSSISample)` sans matériel AR ni Bluetooth :

1. **Modèle direct + bruit multipath indoor** :
   - Distance vraie : `trueDist = max(simd_distance(cameraPos, targetPos), 0.20)`
   - Signal théorique : `idealRSSI = txPowerAt1m - 10.0 * pathLossExponent * log10(Double(trueDist))`
   - Bruit réaliste : additionner un bruit gaussien `N(0, sigma)` (`sigma = 3.5` à `4.0` dBm) et, pour les scénarios sévères, une atténuation multipath ponctuelle (`-5.5 dBm` tous les 10 échantillons simulant un obstacle ou le corps humain).
2. ** Construction de `cameraTransform` (`simd_float4x4`)** :
   - Matrice identité translatée à `cameraPos` en `columns.3`, combinée à une matrice de rotation yaw autour de l'axe `Y` pour vérifier la projection `worldToCamera` vers `directionInCameraSpace`.

---

## 3. Suites de Tests Obligatoires

### A. `TrilaterationEngineTests`
- **Filtrage des sentinelles** : vérifier que `rssi == 127`, `rssi == 0` et `rssi == -110` retournent immédiatement `.awaitingSignal`.
- **Garde-fou `Calibration Walk`** : vérifier qu'un utilisateur immobile ou ayant marché `1.1 m` (`< 1.5 m`) reçoit exclusivement `.calibratingWalk`, même avec un signal fort.
- **Convergence sur marche en "L" (Validation obligatoire)** :
  - Cible virtuelle placée à `(3.5, 0.0, -2.8)`.
  - Marche en "L" de `4.0 m` au total (ex. `2.0 m` sur l'axe `X` puis `2.0 m` sur l'axe `-Z`, échantillonnée tous les `0.10 m` avec bruit gaussien `±3.5 dBm`).
  - Exiger l'état `.tracking` en fin de parcours avec une erreur euclidienne 3D `simd_distance(worldEstimate, target) < 1.8 m`.
- **Convergence haute précision sur marche curviligne / circulaire** :
  - Arc de cercle de rayon `3.0 m` autour d'un émetteur avec bruit gaussien `±4.0 dBm` : vérifier la convergence à `< 1.5 m` de la cible réelle et un produit scalaire `simd_dot(directionInCameraSpace, trueDirectionInCamera) > 0.85`.

### B. `BLEFingerprintTests`
- Décodage d'une trame `Manufacturer Data` Apple Find My (`[0x4C, 0x00, 0x12, 0x19, ...]`), validation de l'enrôlement à proximité immédiate (`> -45 dBm` avec isolation `>= 10 dBm`) et maintien de la session lors d'une rotation simulée de `peripheralID`.

### C. `HybridHandoffTests`
- Exactitude Haversine / cap vrai sur coordonnées connues, parsing des liens Apple Plans / Google Maps / `geo:`, et non-oscillation de `TrackingMode` autour du seuil `-85 dBm`.

---

## 4. Exécution Automatisée

Lancer systématiquement la compilation stricte et l'intégralité des tests du package via :
[verify-swift-package.sh](./scripts/verify-swift-package.sh)
