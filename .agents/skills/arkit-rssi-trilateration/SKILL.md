---
name: arkit-rssi-trilateration
description: >
  Implémente la fusion de capteurs 3D entre ARKit (pose caméra 6DoF) et CoreBluetooth (RSSI),
  le filtrage de Kalman 1D adaptatif, le filtre particulaire 3D de localisation radio indoor,
  l'orientation de la flèche directionnelle RealityKit et le retour haptique CoreHaptics.
  Activer dès que la tâche touche au calcul de distance/direction BLE, au radar AR ou au lissage RSSI.
---

# Skill : Trilatération 3D ARKit + BLE par Filtre Particulaire

## 1. Contraintes Physiques & Principes Directeurs

1. **Absence d'angle d'arrivée (AoA)** : Un seul point de mesure RSSI forme une sphère d'incertitude autour de l'iPhone. La direction ne peut émerger qu'en corrélant la variation du RSSI avec le déplacement 3D de l'utilisateur mesuré par `ARKit`.
2. **Garde-fou de marche initiale (`Calibration Walk`)** : Tant que l'envergure maximale de la trajectoire parcourue est inférieure à `1.5 m` ou que l'indice de confiance spatial est sous `0.45`, l'UI NE DOIT PAS afficher de flèche directionnelle trompeuse. Elle affiche un anneau de progression invitant l'utilisateur à marcher quelques pas.
3. **Découplage temps réel (Swift 6 Strict Concurrency)** :
   - `ARKit` tourne à 60 FPS, `CoreBluetooth` publie entre 1 et 10 Hz.
   - Tout le calcul matriciel et probabiliste s'exécute dans un `actor TrilaterationEngine` isolé du `@MainActor`. Échantillonner la pose caméra au maximum à 15 Hz vers l'acteur.

---

## 2. Pipeline Mathématique

### A. Filtrage de Kalman 1D à bruit de processus dynamique
Le RSSI brut subit des sauts de ±5 dBm même immobile, mais varie légitimement quand l'utilisateur avance :
- Ignorer les valeurs sentinelles invalides (`rssi == 127` ou `rssi < -105` ou `rssi >= 0`).
- Adapter le bruit de processus `Q` au déplacement caméra `deltaMeters` depuis la dernière mesure :
  `dynamicQ = baseQ + Double(deltaMeters) * 2.0` (évite tout retard de lissage quand l'utilisateur marche vite vers le tracker).

### B. Modèle d'atténuation Log-Distance & Filtre Particulaire 3D
1. **Initialisation** : Générer `N = 400` particules `Particle3D(position: simd_float3, weight: Double)` réparties uniformément dans une coquille sphérique autour de la position caméra initiale (rayon `0.4 m` à `15.0 m`, hauteur relative `-1.5 m` à `+2.0 m` pour couvrir sol et étagères).
2. **Prédiction RSSI par particule** :
   - Distance caméra-particule : `d = max(simd_distance(p.position, cameraPos), 0.20)`
   - Modèle radio indoor : `expectedRSSI = txPowerAt1m - 10.0 * pathLossExponent * log10(Double(d))`
   - Valeurs par défaut UGREEN BLE : `txPowerAt1m = -59.0` dBm, `pathLossExponent = 2.6` (intérieur résidentiel standard), écart-type radio `rfSigma = 4.5` dBm.
3. **Mise à jour Bayésienne des poids** :
   - `error = filteredRSSI - expectedRSSI`
   - `p.weight *= exp(-(error * error) / (2.0 * rfSigma * rfSigma))`
   - Normaliser les poids pour que `sum(weights) == 1.0`.
4. **Rééchantillonnage systématique à faible variance (Low-Variance Resampling)** :
   - Calculer la taille d'échantillon effective : `nEff = 1.0 / sum(w * w)`.
   - Si `nEff < Double(N) * 0.5`, rééchantillonner les particules et appliquer un léger bruit gaussien spatial (`jitter = 0.08 m`) pour préserver la diversité du nuage et suivre un éventuel glissement d'odométrie AR.

---

## 3. Implémentation Swift 6 de Référence (`SpatialRadarCore`)

Respecter strictement ces signatures dans le package domaine (`ios-app/Packages/SpatialRadarCore`) afin de permettre les tests unitaires hors simulateur AR :

```swift
import Foundation
import simd

public struct RSSISample: Sendable, Equatable {
    public let rssi: Double
    public let timestamp: TimeInterval

    public init(rssi: Double, timestamp: TimeInterval) {
        self.rssi = rssi
        self.timestamp = timestamp
    }
}

public enum RadarGuidanceState: Sendable, Equatable {
    case awaitingSignal
    case calibratingWalk(walkedMeters: Float, requiredMeters: Float)
    case tracking(
        directionInCameraSpace: simd_float3,
        worldEstimate: simd_float3,
        distanceMeters: Float,
        confidence: Float
    )
}

public struct KalmanFilter1D: Sendable {
    private var estimate: Double?
    private var errorCovariance: Double = 4.0
    public let baseProcessNoise: Double
    public let measurementNoise: Double

    public init(baseProcessNoise: Double = 0.15, measurementNoise: Double = 6.0) {
        self.baseProcessNoise = baseProcessNoise
        self.measurementNoise = measurementNoise
    }

    public mutating func update(measurement: Double, cameraStepMeters: Float) -> Double {
        guard let currentEstimate = estimate else {
            estimate = measurement
            return measurement
        }
        let dynamicQ = baseProcessNoise + Double(cameraStepMeters) * 2.0
        let predictedCovariance = errorCovariance + dynamicQ
        let kalmanGain = predictedCovariance / (predictedCovariance + measurementNoise)
        let newEstimate = currentEstimate + kalmanGain * (measurement - currentEstimate)

        estimate = newEstimate
        errorCovariance = (1.0 - kalmanGain) * predictedCovariance
        return newEstimate
    }
}

public actor TrilaterationEngine {
    private struct Particle: Sendable {
        var position: simd_float3
        var weight: Double
    }

    private let particleCount: Int
    private let txPowerAt1m: Double
    private let pathLossExponent: Double
    private let rfSigma: Double
    private let requiredBaselineMeters: Float = 1.5

    private var particles: [Particle] = []
    private var kalman = KalmanFilter1D()
    private var anchorPoints: [simd_float3] = []
    private var lastCameraPosition: simd_float3?

    public init(
        particleCount: Int = 400,
        txPowerAt1m: Double = -59.0,
        pathLossExponent: Double = 2.6,
        rfSigma: Double = 4.5
    ) {
        self.particleCount = particleCount
        self.txPowerAt1m = txPowerAt1m
        self.pathLossExponent = pathLossExponent
        self.rfSigma = rfSigma
    }

    public func ingest(
        sample: RSSISample,
        cameraTransform: simd_float4x4
    ) -> RadarGuidanceState {
        guard sample.rssi < 0, sample.rssi >= -105, sample.rssi != 127 else {
            return .awaitingSignal
        }

        let cameraPos = simd_float3(
            cameraTransform.columns.3.x,
            cameraTransform.columns.3.y,
            cameraTransform.columns.3.z
        )

        if particles.isEmpty {
            seedParticles(around: cameraPos)
        }

        let stepMeters = lastCameraPosition.map { simd_distance($0, cameraPos) } ?? 0
        lastCameraPosition = cameraPos
        recordTrajectoryAnchor(cameraPos)

        let smoothedRSSI = kalman.update(measurement: sample.rssi, cameraStepMeters: stepMeters)
        updateWeights(smoothedRSSI: smoothedRSSI, cameraPos: cameraPos)
        resampleIfNeeded()

        let (centroid, spreadMeters) = computeCentroidAndSpread()
        let walkedBaseline = maxTrajectorySpan()
        // Confiance normalisée entre dispersion large (> 4.5 m -> 0) et resserrée (< 0.8 m -> 1)
        let confidence = simd_clamp(1.0 - ((spreadMeters - 0.8) / 3.7), 0.0, 1.0)

        guard walkedBaseline >= requiredBaselineMeters, confidence >= 0.45 else {
            return .calibratingWalk(
                walkedMeters: min(walkedBaseline, requiredBaselineMeters),
                requiredMeters: requiredBaselineMeters
            )
        }

        let worldToCamera = simd_inverse(cameraTransform)
        let localTarget4 = worldToCamera * simd_float4(centroid, 1.0)
        let localVec = simd_float3(localTarget4.x, localTarget4.y, localTarget4.z)
        let distance = simd_distance(cameraPos, centroid)
        let direction = simd_length(localVec) > 0.001
            ? simd_normalize(localVec)
            : simd_float3(0, 0, -1)

        return .tracking(
            directionInCameraSpace: direction,
            worldEstimate: centroid,
            distanceMeters: distance,
            confidence: confidence
        )
    }

    private func seedParticles(around origin: simd_float3) {
        particles = (0..<particleCount).map { _ in
            let radius = Float.random(in: 0.4...14.0)
            let theta = Float.random(in: 0...(2.0 * .pi))
            let dy = Float.random(in: -1.4...1.8)
            let pos = origin + simd_float3(radius * cos(theta), dy, radius * sin(theta))
            return Particle(position: pos, weight: 1.0 / Double(particleCount))
        }
    }

    private func recordTrajectoryAnchor(_ pos: simd_float3) {
        if let last = anchorPoints.last, simd_distance(last, pos) < 0.25 { return }
        anchorPoints.append(pos)
        if anchorPoints.count > 40 { anchorPoints.removeFirst() }
    }

    private func maxTrajectorySpan() -> Float {
        guard anchorPoints.count > 1 else { return 0 }
        var maxSpan: Float = 0
        for i in 0..<anchorPoints.count {
            for j in (i + 1)..<anchorPoints.count {
                maxSpan = max(maxSpan, simd_distance(anchorPoints[i], anchorPoints[j]))
            }
        }
        return maxSpan
    }

    private func updateWeights(smoothedRSSI: Double, cameraPos: simd_float3) {
        var weightSum = 0.0
        let variance2 = 2.0 * rfSigma * rfSigma

        for i in particles.indices {
            let d = max(simd_distance(particles[i].position, cameraPos), 0.20)
            let expected = txPowerAt1m - 10.0 * pathLossExponent * log10(Double(d))
            let error = smoothedRSSI - expected
            let likelihood = exp(-(error * error) / variance2)
            particles[i].weight *= max(likelihood, 1e-12)
            weightSum += particles[i].weight
        }

        guard weightSum > 0 else {
            seedParticles(around: cameraPos)
            return
        }
        for i in particles.indices {
            particles[i].weight /= weightSum
        }
    }

    private func resampleIfNeeded() {
        let sumSq = particles.reduce(0.0) { $0 + ($1.weight * $1.weight) }
        let nEff = 1.0 / max(sumSq, 1e-12)
        guard nEff < Double(particleCount) * 0.5 else { return }

        var resampled: [Particle] = []
        resampled.reserveCapacity(particleCount)
        let step = 1.0 / Double(particleCount)
        let start = Double.random(in: 0..<step)
        var cumulative = particles[0].weight
        var index = 0
        let uniformWeight = 1.0 / Double(particleCount)

        for m in 0..<particleCount {
            let u = start + Double(m) * step
            while u > cumulative && index < (particleCount - 1) {
                index += 1
                cumulative += particles[index].weight
            }
            let jitter = simd_float3(
                Float.random(in: -0.08...0.08),
                Float.random(in: -0.05...0.05),
                Float.random(in: -0.08...0.08)
            )
            resampled.append(Particle(position: particles[index].position + jitter, weight: uniformWeight))
        }
        particles = resampled
    }

    private func computeCentroidAndSpread() -> (simd_float3, Float) {
        var centroid = simd_float3.zero
        for p in particles {
            centroid += p.position * Float(p.weight)
        }
        var variance: Float = 0
        for p in particles {
            let diff = simd_distance_squared(p.position, centroid)
            variance += diff * Float(p.weight)
        }
        return (centroid, sqrt(variance))
    }
}
```

---

## 4. Intégration RealityKit (Flèche 3D) & CoreHaptics

1. **Ancrage caméra (`AnchorEntity(.camera)`)** :
   - Attacher l'entité flèche 3D à un `AnchorEntity(.camera)` placé à `simd_float3(0, -0.08, -0.45)` (45 cm devant l'objectif, légèrement en bas du champ de vision comme dans *Localiser*).
   - Dans l'espace caméra ARKit, l'axe de visée avant est `(0, 0, -1)`. Orienter la flèche avec un slerp doux à chaque frame :
     ```swift
     let targetRotation = simd_quatf(from: simd_float3(0, 0, -1), to: directionInCameraSpace)
     arrowEntity.transform.rotation = simd_slerp(arrowEntity.transform.rotation, targetRotation, 0.20)
     ```
2. **Retour Haptique "Chaud / Froid" (`CHHapticEngine`)** :
   - Moduler l'intervalle entre pulsations selon `distanceMeters` : `interval = clamp(Double(distanceMeters) * 0.18, 0.12, 1.2)` seconde.
   - En dessous de `1.2 m` avec `confidence >= 0.65`, basculer l'interface en vert émeraude et proposer en bouton primaire l'ouverture directe de l'app *Localiser* (`findmy://`) pour déclencher la sonnerie finale de 80 dB.

---

## 5. Validation Automatisée Obligatoire

Avant de brancher l'interface SwiftUI/ARKit, exécuter systématiquement le script de vérification mathématique :
`bash .agents/skills/arkit-rssi-trilateration/scripts/run-trilateration-sim.sh`

Le test de convergence doit simuler une marche en "L" de 4 mètres autour d'une cible virtuelle placée à `(3.5, 0.0, -2.8)` avec un bruit gaussien de `±3.5 dBm` et vérifier que l'erreur finale est inférieure à `1.8 m`.
