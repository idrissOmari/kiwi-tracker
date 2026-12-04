#!/usr/bin/env bash
set -euo pipefail

PACKAGE_DIR="ios-app/Packages/SpatialRadarCore"

if [ ! -d "$PACKAGE_DIR" ]; then
  echo "❌ Package $PACKAGE_DIR introuvable. Générer d'abord ios-app/Packages/SpatialRadarCore."
  exit 1
fi

EXTRA_FLAGS=()
CLT_FW="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
CLT_USR_LIB="/Library/Developer/CommandLineTools/Library/Developer/usr/lib"
CLT_PLUGINS="/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
if [ "$(xcode-select -p 2>/dev/null || true)" = "/Library/Developer/CommandLineTools" ] && [ -d "$CLT_FW" ]; then
  EXTRA_FLAGS+=(
    -Xswiftc "-F$CLT_FW"
    -Xswiftc -plugin-path -Xswiftc "$CLT_PLUGINS"
    -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays
    -Xlinker "-F$CLT_FW"
    -Xlinker -rpath -Xlinker "$CLT_FW"
  )
  if [ -d "$CLT_USR_LIB" ]; then
    EXTRA_FLAGS+=(-Xlinker -rpath -Xlinker "$CLT_USR_LIB")
  fi
fi

echo "🔨 Compilation Swift 6 Strict Concurrency ($PACKAGE_DIR)..."
swift build --package-path "$PACKAGE_DIR"

echo "🧪 Exécution de toutes les suites Swift Testing (Trilatération 3D, BLE & GPS Handoff)..."
swift test --package-path "$PACKAGE_DIR" --parallel ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"}

echo "✅ Package SpatialRadarCore intégralement validé."
