#!/usr/bin/env bash
set -euo pipefail

PACKAGE_DIR="ios-app/Packages/SpatialRadarCore"

if [ ! -d "$PACKAGE_DIR" ]; then
  echo "❌ Package $PACKAGE_DIR introuvable. Générer d'abord ios-app/Packages/SpatialRadarCore."
  exit 1
fi

echo "🔨 Compilation Swift 6 Strict Concurrency ($PACKAGE_DIR)..."
swift build --package-path "$PACKAGE_DIR"

echo "🧪 Exécution de toutes les suites Swift Testing (Trilatération 3D, BLE & GPS Handoff)..."
swift test --package-path "$PACKAGE_DIR" --parallel

echo "✅ Package SpatialRadarCore intégralement validé."
