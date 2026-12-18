#!/bin/zsh
# Remove a helper installed with install-helper.sh. Stopping it hands the fans back to macOS.
#
#   sudo ./uninstall-helper.sh
set -euo pipefail

LABEL=app.fanguard.helper

if [[ $EUID -ne 0 ]]; then
  echo "Run with sudo: sudo $0" >&2
  exit 1
fi

launchctl bootout "system/$LABEL" 2>/dev/null || true
rm -f "/Library/LaunchDaemons/$LABEL.plist" "/Library/PrivilegedHelperTools/$LABEL"
echo "Helper removed."
