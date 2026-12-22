#!/bin/bash
# Installs an older copy of the app from <feed>/mac.dmg, with a feed on this machine and
# automatic installation on. The copy must find the update, download it, check its signature
# and be replaced when it quits.
# Usage: scripts/check-update.sh <feed folder> <expected version>
set -euo pipefail
FEED=$1
EXPECTED=$2
MOUNT=$(mktemp -d)

hdiutil attach -quiet -nobrowse -readonly -mountpoint "$MOUNT" "$FEED/mac.dmg"
APP="/Applications/$(basename "$MOUNT"/*.app)"
rm -rf "$APP"
ditto "$MOUNT"/*.app "$APP"
hdiutil detach -quiet "$MOUNT"

PLIST="$APP/Contents/Info.plist"
NAME=$(plutil -extract CFBundleExecutable raw "$PLIST")
plutil -replace CFBundleVersion -string 1 "$PLIST"
plutil -replace CFBundleShortVersionString -string 0.0.1 "$PLIST"
plutil -replace SUFeedURL -string http://127.0.0.1:8099/appcast.xml "$PLIST"
plutil -insert SUEnableAutomaticChecks -bool YES "$PLIST"
plutil -insert SUAutomaticallyUpdate -bool YES "$PLIST"
plutil -insert NSAppTransportSecurity -json '{"NSAllowsArbitraryLoads": true}' "$PLIST"
codesign --force --sign - "$APP"

# The signature covers the DMG, not the address, so only the address changes here.
sed -i '' -E 's#url="https://[^"]*/mac\.dmg"#url="http://127.0.0.1:8099/mac.dmg"#' "$FEED/appcast.xml"
python3 -m http.server 8099 --bind 127.0.0.1 --directory "$FEED" &
trap "kill $!" EXIT
sleep 1

version() { plutil -extract CFBundleShortVersionString raw "$PLIST" 2>/dev/null || true; }

open "$APP"
# Sparkle starts its installer once the update is downloaded and its signature is good.
for _ in $(seq 60); do
  sleep 2
  pgrep -x Autoupdate > /dev/null && break
done
sleep 10
osascript -e "quit app \"$NAME\"" || pkill -x "$NAME" || true
for _ in $(seq 30); do
  sleep 2
  [[ "$(version)" == "$EXPECTED" ]] && break
done

echo "0.0.1 → $(version)"
if [[ "$(version)" != "$EXPECTED" ]]; then
  log show --last 5m --style compact --predicate "process == '$NAME' OR process == 'Autoupdate'" | grep -iE "sparkle|update|appcast|signature" | tail -40 || true
  exit 1
fi
codesign --verify --deep --strict "$APP"
