#!/bin/zsh
# Install the FanGuard helper by hand, for an unsigned build.
#
# macOS only lets a signed app register a root helper (SMAppService). This script does the
# same job without any signature: it copies the helper to a root-owned location and loads
# it as a plain launchd daemon. Nothing is signed and nothing is sent to Apple.
#
# The helper accepts connections from exactly one binary: the /Applications/FanGuard.app
# build that is installed when this script runs. Run it again after every rebuild.
#
#   sudo ./install-helper.sh
set -euo pipefail

LABEL=app.fanguard.helper
APP=/Applications/FanGuard.app
SRC="$APP/Contents/Library/LaunchServices/$LABEL"
DST="/Library/PrivilegedHelperTools/$LABEL"
PLIST="/Library/LaunchDaemons/$LABEL.plist"

if [[ $EUID -ne 0 ]]; then
  echo "Run with sudo: sudo $0" >&2
  exit 1
fi
if [[ ! -x "$SRC" || ! -x "$APP/Contents/MacOS/FanGuard" ]]; then
  echo "FanGuard is not in /Applications. Run ./build.sh first." >&2
  exit 1
fi

# Stop a previous copy (it restores automatic fan control on SIGTERM) and wait for it to go.
launchctl bootout "system/$LABEL" 2>/dev/null || true
for _ in {1..50}; do
  launchctl print "system/$LABEL" >/dev/null 2>&1 || break
  sleep 0.1
done

# Fresh copy, never an in-place overwrite, owned by root so only root can replace it.
mkdir -p /Library/PrivilegedHelperTools
rm -f "$DST"
cp "$SRC" "$DST"
chown root:wheel "$DST"
chmod 755 "$DST"

HASH=$("$DST" --cdhash-of "$APP/Contents/MacOS/FanGuard")
if [[ ! "$HASH" =~ '^[0-9a-f]{40}$' ]]; then
  echo "Could not read the app's code hash." >&2
  rm -f "$DST"
  exit 1
fi

cat > "$PLIST" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$DST</string>
		<string>--client-cdhash</string>
		<string>$HASH</string>
	</array>
	<key>MachServices</key>
	<dict>
		<key>$LABEL</key>
		<true/>
	</dict>
</dict>
</plist>
PLIST_EOF
chown root:wheel "$PLIST"
chmod 644 "$PLIST"

launchctl bootstrap system "$PLIST"
echo "Helper installed. It accepts only the FanGuard build with code hash $HASH."
echo "Remove it with: sudo ./uninstall-helper.sh"
