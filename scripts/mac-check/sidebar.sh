#!/bin/zsh
# Pictures of the sidebar in Dark and Light Mode: with the pink selection, with the grey one (a story
# open), folded, and after changes outside the app. The app gets a test icon with a mark of its own. CI only: it changes the Mac's appearance and takes over the mouse.
#
#   scripts/mac-check/sidebar.sh <app bundle> <report folder> [label]
set -uo pipefail
[[ -n "${CI:-}" ]] || { echo "Runs only in CI: it would change your Mac's appearance."; exit 2; }
APP=${1:?app}; REPORT=${2:?report folder}; LABEL=${3:-bara}
mkdir -p "$REPORT"; REPORT=${REPORT:A}
PROCESS=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$APP/Contents/Info.plist")
UI="$REPORT/../ui"
swiftc -O "${0:A:h}/ui.swift" -o "$UI" || exit 1
MARKED="$REPORT/../marked"; rm -rf "$MARKED"; mkdir -p "$MARKED"
ditto "$APP" "$MARKED/NewsRo.app"; APP="$MARKED/NewsRo.app"
swift "${0:A:h}/mark-icon.swift" "$MARKED/mark.iconset" && iconutil -c icns "$MARKED/mark.iconset" -o "$APP/Contents/Resources/AppIcon.icns" \
  && codesign --force --sign - "$APP" || exit 1
ui() { "$UI" "$PID" "$@" }
shot() { sleep 1.5; screencapture -x -R0,30,420,670 "$REPORT/$LABEL-$mode-$1.png" }

# As System Settings does it; writing the preference alone is not picked up.
appearance() { osascript -e "tell application \"System Events\" to tell appearance preferences to set dark mode to $([[ $1 == dark ]] && echo true || echo false)" }
is_mode() { [[ "$(defaults read -g AppleInterfaceStyle 2>/dev/null || echo Light)" == ${(C)mode} ]] }

FAILED=0
for mode in dark light; do
  pkill -9 -x "$PROCESS"; sleep 1
  appearance $mode; sleep 1
  is_mode || { echo "❌ the Mac did not switch to $mode"; FAILED=1 }
  "$APP/Contents/MacOS/$PROCESS" >/dev/null 2>&1 &
  PID=$!
  for second in {1..30}; do ui exists "Istoric" 2>/dev/null && break; sleep 1; done
  ui place 0 30 1020 670; sleep 1
  shot 1-astazi
  ui press "Briefing"; shot 2-briefing
  ui press "Căutare online"; shot 3-cautare-online
  ui press "Astăzi"; ui key 40 cmd; shot 4-cauta
  ui exists "Caută (⌘K)" || { echo "❌ ⌘K did not open the search page"; FAILED=1 }
  ui key 53; shot 4b-dupa-escape
  ui press "Bibliotecă"; shot 5-restrans; ui press "Bibliotecă"; sleep 1
  ui scroll-at 10 60; shot 6-categorii
  ui press "Sport"; shot 6b-categorie-aleasa
  ui scroll-at 10 -200; ui press "Astăzi"; sleep 1
  ui click 45 75; sleep 4; shot 6c-articol-deschis
  ui press "Astăzi"; shot 6d-inapoi-la-astazi
  # The colours must also survive another app in front, a hidden window and a change of appearance.
  osascript -e 'tell application "Finder" to activate'; shot 7-in-spate
  osascript -e "tell application \"System Events\" to set visible of (first process whose unix id is $PID) to false"; sleep 3
  ui press "Briefing"; shot 8-dupa-ascundere
  appearance $([[ $mode == dark ]] && echo light || echo dark); sleep 2; shot 9-invers
  appearance $mode; sleep 1; shot 9-inapoi
  kill -0 "$PID" || { echo "❌ $PROCESS was gone in $mode"; FAILED=1 }
  kill -9 "$PID"
done
appearance light
exit $FAILED
