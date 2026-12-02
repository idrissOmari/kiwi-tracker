# Directives Spécifiques Antigravity — Approche Skill-First

Ce workspace applique le paradigme **Skill-First & Progressive Disclosure** pour préserver le budget de contexte et garantir une rigueur mathématique et architecturale constante entre sessions.

## 1. Chargement Dynamique par Trigger Sémantique

- **Ne jamais dupliquer** les formules mathématiques, constantes radio, machines à états ou gabarits d'architecture dans le prompt courant ou dans les vues UI.
- Avant toute tâche d'implémentation ou de modification, identifier et lire (`read_file`) uniquement le(s) `SKILL.md` correspondant au domaine touché :

| Domaine de la tâche | Skill à charger à la demande | Script de validation associé |
| :--- | :--- | :--- |
| Scan BLE, signature Find My `0x004C`, rotation MAC | `.agents/skills/ble-findmy-scanner/SKILL.md` | `scripts/verify-ble-scanner.sh` |
| Kalman 1D, filtre particulaire 3D, flèche AR, haptique | `.agents/skills/arkit-rssi-trilateration/SKILL.md` | `scripts/run-trilateration-sim.sh` |
| Azimut GPS (> 25 m), import Plans/Localiser, handoff BLE | `.agents/skills/hybrid-gps-handoff/SKILL.md` | `scripts/verify-gps-handoff.sh` |
| Trajectoires 3D synthétiques, bruit multipath, Swift Testing | `.agents/skills/ios-simulation-and-tests/SKILL.md` | `scripts/verify-swift-package.sh` |
| OpenAPI 3.1, Quarkus réactif, Angular Signals *(Phase 3)* | `.agents/skills/fullstack-sync-contract/SKILL.md` | `scripts/verify-cloud-sync.sh` |

## 2. Application des Règles Ciblées (`.agents/rules/`)

Les garde-fous transverses sont isolés dans `.agents/rules/` et s'activent selon le contexte fichier ou sémantique :
- `swift-concurrency-and-sensors.md` : isolation `actor` vs `@MainActor`, throttling ARKit 60 FPS -> 15 Hz, clés `Info.plist`.
- `rf-signal-filtering.md` : rejet des sentinelles RSSI (`127`, `>= 0`, `< -105`), modèle Log-Distance indoor et anneau `Calibration Walk`.
- `microservices-governance.md` : Contract-First OpenAPI 3.1, erreurs RFC 9457, OIDC/JWT + `Idempotency-Key`, `traceparent` OpenTelemetry.

## 3. Utilisation des Serveurs MCP & Outils Actifs

- Utiliser prioritairement les serveurs MCP connectés dans Antigravity lorsqu'ils couvrent la tâche courante (ex. **Quarkus Dev MCP** avec `mvn quarkus:dev` pour inspecter l'état live, les endpoints et les Dev Services PostgreSQL lorsque `cloud-sync/` est activé).
- Toujours exécuter les scripts embarqués dans `.agents/skills/*/scripts/` via le terminal pour prouver la convergence mathématique sur macOS avant de câbler l'interface graphique.

## 4. Séquencement Strict par Phases Validées

1. **Phase 1** : Socle agentique (`AGENTS.md`, `GEMINI.md`, `.agents/rules/`, `.agents/skills/`). Pause pour validation utilisateur.
2. **Phase 2** : Package domaine `ios-app/Packages/SpatialRadarCore` + tests Monte-Carlo validés par CLI, puis application iOS `ios-app/PulseFindAR`.
3. **Phase 3 (Optionnelle)** : Ne jamais générer `cloud-sync/` tant que l'utilisateur n'en a pas donné l'instruction explicite.
