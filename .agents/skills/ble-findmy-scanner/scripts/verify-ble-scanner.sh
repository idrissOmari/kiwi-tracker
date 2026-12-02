#!/usr/bin/env bash
set -euo pipefail

PACKAGE_DIR="ios-app/Packages/SpatialRadarCore"

if [ ! -d "$PACKAGE_DIR" ]; then
  echo "❌ Package $PACKAGE_DIR introuvable. Générer d'abord le Swift Package domaine."
  exit 1
fi

EXTRA_FLAGS=()
CLT_FW="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
CLT_PLUGINS="/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
if [ "$(xcode-select -p 2>/dev/null || true)" = "/Library/Developer/CommandLineTools" ] && [ -d "$CLT_FW" ]; then
  EXTRA_FLAGS+=(
    -Xswiftc "-F$CLT_FW"
    -Xswiftc -plugin-path -Xswiftc "$CLT_PLUGINS"
    -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays
    -Xlinker "-F$CLT_FW"
    -Xlinker -rpath -Xlinker "$CLT_FW"
  )
fi

echo "📡 Exécution des tests unitaires BLE Find My (0x004C, enrôlement proximité & rotation MAC)..."
swift test --package-path "$PACKAGE_DIR" --filter BLEFingerprintTests "${EXTRA_FLAGS[@]}"

echo "✅ Décodage BLE et résilience rotation MAC validés."
