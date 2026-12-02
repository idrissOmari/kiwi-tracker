---
name: ble-findmy-scanner
description: >
  Implémente le scan CoreBluetooth continu, l'identification et l'enrôlement par proximité immédiate
  des trackers compatibles Apple Find My (type UGREEN FineTrack), le décodage Manufacturer Data (0x004C / 0x12),
  la résistance à la rotation d'adresse MAC et l'exposition d'un AsyncStream<RSSISample>.
  Activer dès que la tâche touche au Bluetooth BLE, au filtrage de trames d'annonce ou à l'appairage du tracker.
---

# Skill : Scanner BLE Find My & Empreinte Radio Anti-Rotation MAC

## 1. Contraintes Matérielles des Trackers Find My Tiers (UGREEN FineTrack)

1. **Rotation périodique d'adresse MAC & clé publique** : Pour empêcher le pistage non consenti, un tracker certifié réseau *Apple Find My* fait tourner son adresse BLE aléatoire et sa clé éphémère (typiquement toutes les 15 minutes à quelques heures selon l'état *Separated* / *Nearby*). On ne peut donc pas se fier uniquement à un `CBPeripheral.identifier` figé sur le long terme.
2. **Structure des trames d'annonce BLE** :
   - `kCBAdvDataManufacturerData` : les 2 premiers octets en little-endian codent le Company ID Apple `0x004C` (`[0x4C, 0x00]`), suivis de l'octet de type Find My Offline Finding `0x12` (longueur typique `0x19` en mode séparé ou `0x02` en mode connecté/nearby) ou Continuity proximité (`0x07` / `0x19`).
   - Service UUID Find My Network éventuel dans `kCBAdvDataServiceUUIDs` : `FD44` (Apple Find My Network).

---

## 2. Modèle Domaine Pur Swift 6 (`SpatialRadarCore`)

Isoler tout le décodage binaire et l'heuristique d'enrôlement dans `ios-app/Packages/SpatialRadarCore` sans dépendance `CoreBluetooth` :

```swift
import Foundation

public struct BLEAdvertisementPacket: Sendable, Equatable {
    public let peripheralID: UUID
    public let localName: String?
    public let manufacturerData: Data?
    public let serviceUUIDs: [String]
    public let rssi: Double
    public let timestamp: TimeInterval
}

public struct TrackerFingerprint: Codable, Sendable, Equatable {
    public let label: String
    public let companyID: UInt16          // 0x004C pour écosystème Find My
    public let payloadType: UInt8?        // ex: 0x12 (Offline Finding)
    public let payloadLength: Int?
    public let serviceUUIDs: [String]     // ex: ["FD44"]
    public let calibratedTxPowerAt1m: Double
    public var activeSessionPeripheralID: UUID?
    public var lastSeenTimestamp: TimeInterval?
}
```

### Algorithme d'Enrôlement "Calibration à Proximité Immédiate" (`ProximityEnrollmentEvaluator`)
Lors de l'enregistrement initial, l'utilisateur colle le tracker contre l'iPhone (`< 10 cm`) :
1. Rejeter toute mesure invalide (`rssi == 127`, `rssi >= 0`, `rssi < -105`).
2. Filtrer les candidats présentant `rssi > -45.0` dBm.
3. Exiger au moins **5 trames cohérentes** sur une fenêtre glissante de `2.5 s` provenant du même `peripheralID`, avec une **marge d'isolation `>= 10.0 dBm`** au-dessus du second émetteur BLE le plus fort (évite de verrouiller une montre ou des AirPods posés sur le bureau).
4. Extraire `companyID`, `payloadType`, `payloadLength` et `serviceUUIDs` pour persister le `TrackerFingerprint`.

### Suivi Continu & Résilience à la Rotation MAC (`SessionTrackerMatcher`)
Pendant une session de recherche active :
1. **Verrou primaire** : Tant que `activeSessionPeripheralID` émet depuis moins de `20.0 s`, accepter exclusivement ses trames et mettre à jour `lastSeenTimestamp`.
2. **Continuité post-rotation MAC** : Si le `peripheralID` verrouillé devient silencieux `> 4.0 s` et qu'un nouvel identifiant apparaît avec une signature `TrackerFingerprint` strictement identique (`companyID == 0x004C`, même `payloadType`/`serviceUUIDs`) et un écart RSSI compatible (`abs(newRSSI - lastSmoothedRSSI) <= 12.0 dBm`), transférer automatiquement `activeSessionPeripheralID` vers ce nouvel identifiant sans réinitialiser `TrilaterationEngine`.

---

## 3. Implémentation Capteur iOS (`BLETrackerScanner`)

Dans `ios-app/PulseFindAR/Sensors/BLETrackerScanner.swift` :
- Exécuter `CBCentralManager` sur une file dédiée : `DispatchQueue(label: "com.kiwi.tracker.ble.scanner", qos: .userInitiated)`.
- Démarrer le scan avec `[CBCentralManagerScanOptionAllowDuplicatesKey: true]` pour alimenter le filtre de Kalman entre 2 et 10 Hz.
- Convertir chaque callback valide en `RSSISample(rssi: Double(truncating: RSSI), timestamp: ProcessInfo.processInfo.systemUptime)` et le pousser dans un `AsyncStream<RSSISample>` à politique `.bufferingNewest(32)`.
- Arrêter proprement `stopScan()` sur annulation de tâche (`continuation.onTermination`) ou passage de l'application en arrière-plan.

---

## 4. Validation Automatisée

Exécuter systématiquement les tests du parseur `0x004C` et de l'enrôlement de proximité via :
[verify-ble-scanner.sh](./scripts/verify-ble-scanner.sh)
