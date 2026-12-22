#!/bin/bash
# Installs the app from a DMG, starts it, and fails if it is gone or crashed after 25 seconds.
# Usage: scripts/check-app.sh mac.dmg screenshot.png
set -euo pipefail
MOUNT=$(mktemp -d)
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$MOUNT" "$1"
SOURCE=$(ls -d "$MOUNT"/*.app)
APP="/Applications/$(basename "$SOURCE")"
rm -rf "$APP"
ditto "$SOURCE" "$APP"
hdiutil detach -quiet "$MOUNT"
NAME=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")

open "$APP"
sleep 25
screencapture -x "$2" || true
if ! PID=$(pgrep -x "$NAME"); then
  echo "::error::$NAME stopped on macOS $(sw_vers -productVersion) ($(uname -m))"
  sleep 5
  head -c 6000 ~/Library/Logs/DiagnosticReports/*.ips 2>/dev/null || true
  exit 1
fi
echo "✓ $NAME runs on macOS $(sw_vers -productVersion) ($(uname -m)), $(( $(ps -o rss= -p "$PID") / 1024 )) MB resident"
osascript -e "quit app \"$NAME\"" || kill "$PID"
