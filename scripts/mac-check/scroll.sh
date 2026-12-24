#!/bin/zsh
# Measures how smoothly the pages scroll, from a first start with nothing cached. CI only: it wipes
# NewsRo's data and takes over the mouse.
#
#   scripts/mac-check/scroll.sh <app bundle> <report folder> <label> [measure|look|sample]
set -uo pipefail
[[ -n "${CI:-}" ]] || { echo "Runs only in CI: it would use your own NewsRo data."; exit 2; }
APP=${1:?app}; REPORT=${2:?report folder}; LABEL=${3:?label}; MODE=${4:-measure}
HERE=${0:A:h}
mkdir -p "$REPORT"
REPORT=${REPORT:A}
PROCESS=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$APP/Contents/Info.plist")
UI="$REPORT/../ui"; PROBE="$REPORT/../probe.dylib"
[[ -x "$UI" ]] || swiftc -O "$HERE/ui.swift" -o "$UI" || exit 1
[[ -f "$PROBE" ]] || clang -dynamiclib -fobjc-arc -framework AppKit -framework QuartzCore "$HERE/probe.m" -o "$PROBE" || exit 1

pkill -9 -x "$PROCESS"; sleep 1
rm -rf "$HOME/Library/Application Support/StiriRO" "$HOME/Library/Caches/StiriRO"
LOG="$REPORT/$LABEL-$MODE.probe"; MARKS="$REPORT/$LABEL-$MODE.marks"
: > "$MARKS"
SCROLL_PROBE="$LOG" DYLD_INSERT_LIBRARIES="$PROBE" "$APP/Contents/MacOS/$PROCESS" >/dev/null 2>&1 &
PID=$!
ui() { "$UI" "$PID" "$@" }
now() { python3 -c 'import time; print(time.time())' }
shot() { screencapture -x "$REPORT/$LABEL-$1.png" }
glide() { # glide <name> <points per second> <seconds>
  local start=$(now)
  case $MODE in
    look) ui glide $2 $3 & for n in 1 2 3; do sleep 1.3; shot "$1-$n"; done; wait $! ;;
    sample) sample "$PID" $(( ${3#-} )) -file "$REPORT/$LABEL-$1.sample" >/dev/null 2>&1 & ui glide $2 $3; wait $! ;;
    *) ui glide $2 $3 ;;
  esac
  echo "$1 $start $(now)" >> "$MARKS"
}
sleep 40
glide astazi 1500 6; sleep 1
[[ $MODE == measure ]] && { glide astazi-inapoi -1500 6; sleep 1 }
ui click 10.5 31; sleep 3
glide importante 1500 8; sleep 1
[[ $MODE == measure ]] && { glide importante-inapoi -1500 8; sleep 1 }
ui click 12 92; sleep 6
glide latest 1500 8; sleep 1
if [[ $MODE == measure ]]; then
  glide latest-inapoi -1500 8
  shot capat
  # What was put off while scrolling is caught up first; then the app should be quiet.
  for rest in repaus repaus-2 repaus-3; do start=$(now); sleep 25; echo "$rest $start $(now)" >> "$MARKS"; done
fi
kill -0 "$PID" || { echo "app died"; exit 1 }
kill -9 "$PID"
echo "### $LABEL ($MODE)"
python3 "$HERE/scroll.py" "$LOG" "$MARKS"
