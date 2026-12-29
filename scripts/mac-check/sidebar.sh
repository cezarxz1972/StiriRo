#!/bin/zsh
# Pictures of the sidebar in Dark and Light Mode: at rest, with the accent selection and with the
# grey one (keyboard in the search field). CI only: it changes the Mac's appearance and takes over the mouse.
#
#   scripts/mac-check/sidebar.sh <app bundle> <report folder> [label]
set -uo pipefail
[[ -n "${CI:-}" ]] || { echo "Runs only in CI: it would change your Mac's appearance."; exit 2; }
APP=${1:?app}; REPORT=${2:?report folder}; LABEL=${3:-bara}
mkdir -p "$REPORT"; REPORT=${REPORT:A}
PROCESS=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$APP/Contents/Info.plist")
UI="$REPORT/../ui"
swiftc -O "${0:A:h}/ui.swift" -o "$UI" || exit 1
ui() { "$UI" "$PID" "$@" }
shot() { sleep 1.5; screencapture -x -R0,30,420,670 "$REPORT/$LABEL-$mode-$1.png" }

FAILED=0
for mode in dark light; do
  pkill -9 -x "$PROCESS"; sleep 1
  if [[ $mode == dark ]]; then defaults write -g AppleInterfaceStyle Dark; else defaults delete -g AppleInterfaceStyle 2>/dev/null; fi
  "$APP/Contents/MacOS/$PROCESS" >/dev/null 2>&1 &
  PID=$!
  sleep 15
  ui place 0 30 1020 670; sleep 1
  ui press "Briefing"; shot 1-briefing
  ui click 10 31; shot 2-clic
  ui press "Căutare online"; shot 3-cautare
  ui press "Astăzi"; ui key 40 cmd; shot 4-fara-tastatura
  ui scroll-at 10 60; shot 5-categorii
  ui press "Sport"; shot 6-categorie-aleasa
  kill -0 "$PID" || { echo "❌ $PROCESS was gone in $mode"; FAILED=1 }
  kill -9 "$PID"
done
defaults delete -g AppleInterfaceStyle 2>/dev/null
exit $FAILED
