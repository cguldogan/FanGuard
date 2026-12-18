#!/bin/zsh
# Fail unless the app and its root helper are arm64 only. FanGuard selects its fan-control code
# at compile time, so an x86_64 slice would contain the wrong (Intel) SMC paths.
# Usage: ./check-arch.sh path/to/FanGuard.app
set -euo pipefail
APP="${1:?usage: check-arch.sh path/to/FanGuard.app}"
for bin in "$APP/Contents/MacOS/FanGuard" \
           "$APP/Contents/Library/LaunchServices/app.fanguard.helper"; do
  archs=$(lipo -archs "$bin")
  if [[ "$archs" != "arm64" ]]; then
    echo "ERROR: $bin is [$archs], expected [arm64]. Refusing to continue." >&2
    exit 1
  fi
done
echo "architecture OK: arm64"
