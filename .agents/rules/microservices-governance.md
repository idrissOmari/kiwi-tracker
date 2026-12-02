---
trigger: glob
globs: "cloud-sync/**/*"
description: "Gouvernance Contract-First OpenAPI 3.1, erreurs normalisées RFC 9457, sécurité OIDC/JWT + Idempotency-Key et corrélation OpenTelemetry pour cloud-sync."
---

# Règles de Gouvernance Microservices (`cloud-sync/`)

1. **Approche Contract-First stricte (`OpenAPI 3.1.0`)** :
   - Le fichier `cloud-sync/contracts/tracker-api.yaml` est l'unique source de vérité contractuelle.
   - Toute création ou modification d'API doit être spécifiée et validée dans `tracker-api.yaml` avant tout développement dans `backend-quarkus/` ou `frontend-angular/`.

2. **Format d'erreur normalisé RFC 9457 (Problem Details for HTTP APIs)** :
   - Toute réponse d'erreur (`4xx` et `5xx`) renvoie impérativement `Content-Type: application/problem+json` avec la structure standard `type`, `title`, `status`, `detail`, `instance` et l'extension `traceId`.
   - Aucune exception interne Java, requête SQL ou stacktrace ne doit fuiter dans la charge utile HTTP.

3. **Sécurité OIDC/JWT & Idempotence des mutations** :
   - Toutes les routes de mutation (`POST`, `PUT`, `PATCH`, `DELETE`) exigent un jeton **OIDC/JWT** valide (`Authorization: Bearer <token>`) vérifié côté Quarkus (`quarkus-smallrye-jwt`).
   - Les requêtes `POST` et `PUT` synchronisant des positions ou profils d'étalonnage exigent l'en-tête `Idempotency-Key` (UUID v4) afin de garantir l'idempotence lors des reprises réseau mobiles.

4. **Observabilité & Corrélation distribuée (`OpenTelemetry`)** :
   - Propager systématiquement le contexte W3C Trace Context (`traceparent`, `tracestate`) entre le client Angular/iOS et le backend Quarkus (`quarkus-opentelemetry`).
   - Enrichir automatiquement les journaux structurés avec `traceId` et `spanId`.
