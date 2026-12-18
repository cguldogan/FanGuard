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
rm -rf /Applications/FanGuard.app   # replace, never overwrite in place
ditto "build/DerivedData/Build/Products/${1:-Release}/FanGuard.app" /Applications/FanGuard.app
open /Applications/FanGuard.app
echo "Installed /Applications/FanGuard.app"
if [[ -e /Library/LaunchDaemons/app.fanguard.helper.plist ]]; then
  echo "A hand-installed helper is present. It only accepts the build it was installed for:"
  echo "  sudo ./install-helper.sh"
fi
