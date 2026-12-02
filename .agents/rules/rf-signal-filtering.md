---
trigger: model_decision
description: "Règles de filtrage du signal radio RSSI BLE, rejet des sentinelles, modèle Log-Distance indoor et garde-fou Calibration Walk (< 1,5 m) avant affichage de la flèche AR."
---

# Règles de Filtrage RF & Gestion de l'Incertitude Spatiale

1. **Rejet systématique des mesures RSSI invalides** :
   - Rejeter immédiatement en amont tout échantillon présentant une valeur sentinelle ou physiquement incohérente : `rssi == 127`, `rssi >= 0` ou `rssi < -105` dBm.

2. **Lissage préalable obligatoire (`KalmanFilter1D`)** :
   - Interdiction absolue de convertir un RSSI brut directement en distance métrique.
   - Appliquer systématiquement un filtrage passe-bas / Kalman 1D à bruit de processus dynamique indexé sur le pas caméra (`dynamicQ = baseProcessNoise + Double(cameraStepMeters) * 2.0`) afin d'absorber le bruit multipath à l'arrêt sans introduire de traînée lors de la marche.

3. **Modèle d'atténuation radio Log-Distance Indoor** :
   - Relation directe : `expectedRSSI = txPowerAt1m - 10.0 * pathLossExponent * log10(max(d, 0.20))`
   - Relation inverse analytique : `d = pow(10.0, (txPowerAt1m - smoothedRSSI) / (10.0 * pathLossExponent))`
   - Constantes nominales par défaut (tracker BLE type UGREEN FineTrack en intérieur) : `txPowerAt1m = -59.0` dBm, `pathLossExponent = 2.6` (ajustable entre `2.4` et `3.0`), dispersion radio `rfSigma = 4.5` dBm.

4. **Garde-fou obligatoire d'incertitude (`Calibration Walk`)** :
   - Un point unique de mesure RSSI définit une sphère sans direction. Tant que l'envergure maximale de déplacement caméra est `< 1.5 m` OU que l'indice de confiance spatiale est `< 0.45`, l'état retourné doit rester `.calibratingWalk(walkedMeters:requiredMeters:)`.
   - L'interface utilisateur doit masquer toute flèche directionnelle 3D durant cette phase et afficher un anneau de progression explicite : *"Marchez de quelques pas pour trianguler"*.
