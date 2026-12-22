#!/bin/bash
# Makes an older copy of the app in <feed>/mac.dmg and lets it update itself from that folder,
# served on this machine, with Sparkle's own command-line updater.
# Usage: scripts/check-update.sh <feed folder> <expected version>
set -euo pipefail
FEED=$1
EXPECTED=$2
WORK=$(mktemp -d)
MOUNT="$WORK/mount"
mkdir -p "$MOUNT" "$WORK/sparkle"

hdiutil attach -quiet -nobrowse -readonly -mountpoint "$MOUNT" "$FEED/mac.dmg"
APP="$WORK/$(basename "$MOUNT"/*.app)"
ditto "$MOUNT"/*.app "$APP"
hdiutil detach -quiet "$MOUNT"
plutil -replace CFBundleVersion -string 1 "$APP/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string 0.0.1 "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"

# The signature covers the DMG, not the address, so only the address changes here.
sed -i '' -E 's#url="https://[^"]*/mac\.dmg"#url="http://127.0.0.1:8099/mac.dmg"#' "$FEED/appcast.xml"

SPARKLE=$(python3 -c 'import json; print(next(p["state"]["version"] for p in json.load(open("Package.resolved"))["pins"] if p["identity"] == "sparkle"))')
curl -fsSL "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE/Sparkle-$SPARKLE.tar.xz" | tar -xJ -C "$WORK/sparkle"

python3 -m http.server 8099 --bind 127.0.0.1 --directory "$FEED" &
trap "kill $!" EXIT
sleep 1
"$WORK/sparkle/sparkle.app/Contents/MacOS/sparkle" --check-immediately --verbose \
  --feed-url http://127.0.0.1:8099/appcast.xml "$APP"

NOW=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
echo "0.0.1 → $NOW"
codesign --verify --deep --strict "$APP"
[[ "$NOW" == "$EXPECTED" ]]
