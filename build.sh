#!/bin/zsh
# Build FanGuard and install it to /Applications (the only copy that should run —
# SMAppService ties the helper daemon to the app's location).
set -euo pipefail
cd "$(dirname "$0")"

xcodegen generate -q
xcodebuild -project FanGuard.xcodeproj -scheme FanGuard -configuration "${1:-Release}" \
  -derivedDataPath build/DerivedData build -quiet

./check-arch.sh "build/DerivedData/Build/Products/${1:-Release}/FanGuard.app"

osascript -e 'tell application id "app.fanguard" to quit' 2>/dev/null || true
sleep 1
ditto "build/DerivedData/Build/Products/${1:-Release}/FanGuard.app" /Applications/FanGuard.app
open /Applications/FanGuard.app
echo "Installed /Applications/FanGuard.app"
