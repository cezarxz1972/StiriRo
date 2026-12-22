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

LOG=$(mktemp)
open --stdout "$LOG" --stderr "$LOG" "$APP"
for second in $(seq 25); do
  sleep 1
  pgrep -x "$NAME" > /dev/null || { [[ $second -lt 5 ]] || break; }
done
screencapture -x "$2" || true
SYSTEM="macOS $(sw_vers -productVersion) ($(uname -m))"
if ! PID=$(pgrep -x "$NAME"); then
  echo "::error::$NAME was gone after $second s on $SYSTEM"
  tail -40 "$LOG"
  sleep 5
  head -c 12000 ~/Library/Logs/DiagnosticReports/"$NAME"*.ips 2>/dev/null || echo "No crash report"
  log show --last 2m --style compact --predicate "eventMessage CONTAINS '$NAME' OR eventMessage CONTAINS 'ro.stiri.app'" \
    | grep -iE "exit|terminat|kill|crash|quit|denied|jetsam" | tail -30 || true
  exit 1
fi
echo "✓ $NAME runs on $SYSTEM, $(( $(ps -o rss= -p "$PID") / 1024 )) MB resident"
osascript -e "quit app \"$NAME\"" || kill "$PID"
