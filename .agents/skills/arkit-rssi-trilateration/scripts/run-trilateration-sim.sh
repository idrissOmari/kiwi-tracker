#!/usr/bin/env bash
set -euo pipefail

PACKAGE_DIR="ios-app/Packages/SpatialRadarCore"

if [ ! -d "$PACKAGE_DIR" ]; then
  echo "❌ Package $PACKAGE_DIR introuvable. Générer d'abord le Swift Package domaine."
  exit 1
fi

echo "🔍 Compilation et exécution des simulations Monte-Carlo (Swift 6)..."
swift test --package-path "$PACKAGE_DIR" --filter TrilaterationEngineTests

echo "✅ Convergence du filtre particulaire validée."
