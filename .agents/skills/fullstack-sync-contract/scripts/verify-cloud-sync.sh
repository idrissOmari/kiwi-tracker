#!/usr/bin/env bash
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
export NG_CLI_ANALYTICS=false

CONTRACT_FILE="cloud-sync/contracts/tracker-api.yaml"
BACKEND_DIR="cloud-sync/backend-quarkus"
FRONTEND_DIR="cloud-sync/frontend-angular"

if [ ! -f "$CONTRACT_FILE" ]; then
  echo "❌ Contrat $CONTRACT_FILE introuvable. Rédiger d'abord la spécification OpenAPI 3.1 (Étape 1)."
  exit 1
fi

echo "📜 Vérification du contrat OpenAPI 3.1 ($CONTRACT_FILE)..."
grep -q "openapi: 3.1" "$CONTRACT_FILE"
grep -q "application/problem+json" "$CONTRACT_FILE"
grep -q "Idempotency-Key" "$CONTRACT_FILE"
grep -q "traceparent" "$CONTRACT_FILE"
echo "✅ En-têtes contractuels OpenAPI 3.1, RFC 9457, Idempotency-Key et OpenTelemetry validés."

if [ -d "$BACKEND_DIR" ]; then
  echo "☕ Exécution des tests d'intégration @QuarkusTest ($BACKEND_DIR)..."
  (cd "$BACKEND_DIR" && ./mvnw test)
fi

if [ -d "$FRONTEND_DIR" ]; then
  echo "🅰️ Exécution des tests unitaires Vitest & build AOT Angular Signals ($FRONTEND_DIR)..."
  (cd "$FRONTEND_DIR" && npx vitest run && npx ng build)
fi

echo "✅ Audit complet de non-régression cloud-sync terminé avec succès."
