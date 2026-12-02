---
name: fullstack-sync-contract
description: >
  Orchestre la génération et l'évolution Contract-First du module optionnel cloud-sync/ :
  spécification OpenAPI 3.1 (RFC 9457, OIDC/JWT, OpenTelemetry), API réactive Java/Quarkus
  avec Dev Services PostgreSQL et Quarkus Dev MCP, et dashboard Angular 100 % Standalone Signals + Vitest.
  Activer UNIQUEMENT lorsque l'utilisateur demande explicitement d'initialiser ou modifier cloud-sync/.
---

# Skill : Synchronisation Cloud Contract-First (OpenAPI 3.1 + Quarkus + Angular Signals)

> **Précondition d'activation** : Ce Skill correspond à la **Phase 3 (Optionnelle)**. Ne jamais scaffolder `cloud-sync/` sans confirmation explicite de l'utilisateur.

## Workflow Séquentiel Obligatoire en 4 Étapes

### Étape 1 — Contrat OpenAPI 3.1 (`cloud-sync/contracts/tracker-api.yaml`)
1. Rédiger ou mettre à jour la spécification en `openapi: 3.1.0` avant toute ligne de code backend ou frontend.
2. Couvrir les opérations métier :
   - `GET /api/v1/trackers` & `POST /api/v1/trackers` : inventaire des trackers enregistrés et signatures `TrackerFingerprint`.
   - `PUT /api/v1/trackers/{trackerId}/last-sighting` : synchronisation de la dernière position connue (`latitude`, `longitude`, `altitude`, `confidence`, `recordedAt`) avec en-tête obligatoire `Idempotency-Key` (UUID).
   - `GET /api/v1/calibration-profiles` & `PUT /api/v1/calibration-profiles/{modelCode}` : partage des profils radio (`txPowerAt1m`, `pathLossExponent`, `rfSigma`).
3. Imposer dans `components` :
   - Schéma `ProblemDetails` conforme **RFC 9457** (`application/problem+json` : `type`, `title`, `status`, `detail`, `instance`, `traceId`) référencé sur `400`, `401`, `403`, `404`, `409`, `422` et `500`.
   - `securitySchemes.BearerAuth` (HTTP Bearer JWT OIDC) sur toutes les mutations.
   - Paramètre d'en-tête optionnel `traceparent` (W3C OpenTelemetry).

### Étape 2 — Backend Réactif Quarkus (`cloud-sync/backend-quarkus/`)
1. **Stack & Audit `pom.xml`** :
   - Quarkus 3.x (`quarkus-rest-jackson`, `quarkus-hibernate-reactive-panache`, `quarkus-reactive-pg-client`, `quarkus-smallrye-jwt`, `quarkus-opentelemetry`, `quarkus-hibernate-validator`, `quarkus-smallrye-openapi`).
   - Vérifier l'absence de dépendances bloquantes conflictuelles (ne pas mélanger `quarkus-rest` réactif et ancien `resteasy` classique).
2. **Implémentation & Dev MCP** :
   - Mapper global `@ServerExceptionMapper` convertissant toute erreur métier ou de validation en réponse **RFC 9457** (`application/problem+json`) enrichie du `traceId` OpenTelemetry courant.
   - Stockage de déduplication des clés `Idempotency-Key` pour garantir un rejeu idempotent des `POST`/`PUT`.
   - Compatible pilotage live via `mvn quarkus:dev` et **Quarkus Dev MCP** (Dev Services PostgreSQL auto-provisionné sans configuration manuelle).
3. **Tests isolés `@QuarkusTest`** :
   - Couvrir systématiquement : création/mise à jour nominale, rejet `401` sans JWT, rejeu idempotent (`Idempotency-Key` identique) et conformité du JSON RFC 9457 sur payload invalide.

### Étape 3 — Dashboard Angular Standalone Signals (`cloud-sync/frontend-angular/`)
1. **Architecture 100 % Moderne (Zéro `NgModule`)** :
   - Composants tous `standalone: true` avec `ChangeDetectionStrategy.OnPush` et bootstrap zoneless (`provideZonelessChangeDetection()`).
   - Gestion d'état exclusivement déclarative via `signal()`, `computed()`, `linkedSignal()` et `input()` / `output()`.
2. **Client HTTP Typé & Intercepteurs Fonctionnels** :
   - Générer ou synchroniser strictement les interfaces TypeScript et services d'accès depuis `contracts/tracker-api.yaml`.
   - `HttpInterceptorFn` injectant `Authorization: Bearer`, un `Idempotency-Key` (`crypto.randomUUID()`) sur les mutations et l'en-tête `traceparent`.
3. **Tests Unitaires Vitest** :
   - Tester chaque store Signal, l'intercepteur d'idempotence/RFC 9457 et les vues principales (carte de dernière position & éditeur de profil radio `TxPower`) avec **Vitest** (`npx vitest run`).

### Étape 4 — Audit de Non-Régression Contrat
Exécuter systématiquement le script d'audit complet pour vérifier l'alignement contrat / Quarkus / Angular :
[verify-cloud-sync.sh](./scripts/verify-cloud-sync.sh)
