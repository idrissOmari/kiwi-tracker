#!/usr/bin/env bash
set -euo pipefail

PACKAGE_DIR="ios-app/Packages/SpatialRadarCore"

if [ ! -d "$PACKAGE_DIR" ]; then
  echo "❌ Package $PACKAGE_DIR introuvable. Générer d'abord le Swift Package domaine."
  exit 1
fi

echo "🧭 Exécution des tests unitaires GPS Azimuth, parseur Plans & Handoff BLE..."
swift test --package-path "$PACKAGE_DIR" --filter HybridHandoffTests

echo "✅ Calculs d'azimut et machine à états TrackingMode validés."
