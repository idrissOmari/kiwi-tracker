#!/usr/bin/env bash
set -euo pipefail

PACKAGE_DIR="ios-app/Packages/SpatialRadarCore"

if [ ! -d "$PACKAGE_DIR" ]; then
  echo "❌ Package $PACKAGE_DIR introuvable. Générer d'abord le Swift Package domaine."
  exit 1
fi

echo "📡 Exécution des tests unitaires BLE Find My (0x004C, enrôlement proximité & rotation MAC)..."
swift test --package-path "$PACKAGE_DIR" --filter BLEFingerprintTests

echo "✅ Décodage BLE et résilience rotation MAC validés."
