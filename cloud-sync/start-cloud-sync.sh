#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
BACKEND_DIR="${ROOT_DIR}/backend-quarkus"
FRONTEND_DIR="${ROOT_DIR}/frontend-angular"

export PATH="/opt/homebrew/bin:/usr/local/bin:${PATH}"
export NG_CLI_ANALYTICS=false

if [ -x /usr/libexec/java_home ]; then
  if JDK25="$(/usr/libexec/java_home -v 25 2>/dev/null)"; then
    export JAVA_HOME="$JDK25"
  fi
fi

KEY_TMP_DIR="$(mktemp -d)"
BACKEND_PID=""
FRONTEND_PID=""

cleanup() {
  echo ""
  echo "🛑 Arrêt de PulseFind Cloud Sync..."
  if [[ -n "${FRONTEND_PID}" ]] && kill -0 "${FRONTEND_PID}" 2>/dev/null; then
    kill "${FRONTEND_PID}" 2>/dev/null || true
  fi
  if [[ -n "${BACKEND_PID}" ]] && kill -0 "${BACKEND_PID}" 2>/dev/null; then
    kill "${BACKEND_PID}" 2>/dev/null || true
  fi
  rm -rf "${KEY_TMP_DIR}"
  echo "✅ Services arrêtés."
}
trap cleanup EXIT INT TERM

# 1. Génération d'une paire RSA-2048 éphémère en /tmp pour signer un JWT de test local
openssl genrsa -out "${KEY_TMP_DIR}/private.pem" 2048 2>/dev/null
openssl rsa -in "${KEY_TMP_DIR}/private.pem" -pubout -out "${KEY_TMP_DIR}/public.pem" 2>/dev/null

export MP_JWT_VERIFY_PUBLICKEY="$(cat "${KEY_TMP_DIR}/public.pem")"

DEV_JWT="$(python3 - "${KEY_TMP_DIR}/private.pem" <<'PY'
import base64, json, subprocess, sys, time

def b64u(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")

now = int(time.time())
header = b64u(json.dumps({"alg": "RS256", "typ": "JWT"}, separators=(",", ":")).encode())
payload = b64u(json.dumps({
    "iss": "https://auth.pulsefind.kiwi",
    "sub": "kiwi-local-dev",
    "upn": "kiwi-local-dev",
    "groups": ["tracker:read", "tracker:write"],
    "iat": now,
    "exp": now + 7200,
}, separators=(",", ":")).encode())

signing_input = f"{header}.{payload}".encode("ascii")
sig = subprocess.check_output(
    ["openssl", "dgst", "-sha256", "-sign", sys.argv[1]],
    input=signing_input,
)
print(f"{header}.{payload}.{b64u(sig)}")
PY
)"

echo "=================================================================="
echo "🚀 PulseFind AR — Cloud Sync Local (DB locale + Quarkus + Angular)"
echo "=================================================================="
echo "💾 Base locale persistante : ${BACKEND_DIR}/data/pulsefind-local"
echo "🌐 Dashboard Angular       : http://localhost:4200"
echo "📘 Swagger UI (OpenAPI 3.1): http://localhost:8080/q/swagger-ui"
echo ""
echo "🔑 Jeton OIDC JWT de développement (valable 2h, à coller dans l'UI pour les mutations) :"
echo "${DEV_JWT}"
echo "=================================================================="

# 2. Démarrage du backend Quarkus avec base locale persistante (sans Docker)
(
  cd "${BACKEND_DIR}"
  exec ./mvnw quarkus:dev -Dquarkus.analytics.disabled=true
) &
BACKEND_PID=$!

echo "⏳ Attente de l'API Quarkus sur http://localhost:8080..."
for _ in {1..45}; do
  if curl -sf "http://localhost:8080/api/v1/calibration-profiles" >/dev/null 2>&1; then
    break
  fi
  sleep 2
done

# 3. Démarrage du dashboard Angular 21
(
  cd "${FRONTEND_DIR}"
  exec npm start
) &
FRONTEND_PID=$!

echo "✅ Cloud Sync prêt sur http://localhost:4200 (Ctrl+C pour arrêter)"
wait "${BACKEND_PID}" "${FRONTEND_PID}"
