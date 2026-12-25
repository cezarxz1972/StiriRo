#!/bin/zsh
# What the app costs while it is not being used: processor, wakeups and memory with the window in
# front, with another app in front, and minimised; then the same with the title archive off.
# CI only, like run.sh, and on fresh data.
#
#   scripts/mac-check/background.sh <report folder>
set -uo pipefail
cd "${0:A:h}/../.."
[[ -n "${CI:-}" ]] || { echo "Runs only in CI: it would use your own NewsRo data."; exit 2; }
REPORT=${1:?report folder}
APPS=("$PWD"/*.app(N))
(( $#APPS == 1 )) || { echo "Expected one .app in $PWD, found $#APPS"; exit 1 }
APP=$APPS[1]
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist" }
PROCESS=$(plist CFBundleExecutable)
BUNDLE_ID=$(plist CFBundleIdentifier)
mkdir -p "$REPORT"
SUMMARY="$REPORT/background.md"
TITLES="$HOME/Library/Application Support/StiriRO/titles.sqlite"
FAILED=0
say() { echo "$1" | tee -a "$SUMMARY" }
UI="$REPORT/../ui"
[[ -x "$UI" ]] || swiftc -O scripts/mac-check/ui.swift -o "$UI" || exit 1

centiseconds() { ps -o cputime= -p "$PID" | awk -F'[:.]' '{ print ($1 * 60 + $2) * 100 + $3 }' }
stories() { sqlite3 "$TITLES" "SELECT count(*) FROM stories" 2>/dev/null || echo 0 }
# measure <text> <file> <most % allowed, or empty>
measure() {
  local before=$(centiseconds) had=$(stories)
  sample "$PID" 20 -file "$REPORT/sample-$2.txt" >/dev/null 2>&1 &
  top -l 2 -s 55 -pid "$PID" -stats pid,cpu,idlew,power,mem > "$REPORT/top-$2.txt" 2>&1
  wait
  local after=$(centiseconds) now=$(stories)
  footprint -p "$PID" > "$REPORT/footprint-$2.txt" 2>&1
  local cpu=$(( (after - before) / 56.0 ))
  local memory=$(grep -m1 -Eo 'phys_footprint: .*' "$REPORT/footprint-$2.txt" | cut -d' ' -f2-)
  local peak=$(grep -m1 -Eo 'phys_footprint_peak: .*' "$REPORT/footprint-$2.txt" | cut -d' ' -f2-)
  local mark="-"
  if [[ -n "$3" ]]; then
    if (( cpu <= $3 )); then mark="- ✅"; else mark="- ❌"; FAILED=1; fi
  fi
  say "$mark $1: $(printf %.1f $cpu)% procesor, $memory (vârf $peak), +$(( now - had )) titluri; pid/cpu/treziri/energie/mem: $(tail -1 "$REPORT/top-$2.txt")"
}
round() { # round <name> <text>
  say "### $2"
  rm -rf "$HOME/Library/Application Support/StiriRO"
  open "$APP"; sleep 5
  PID=$(pgrep -x "$PROCESS" | head -1)
  [[ -n "$PID" ]] || { say "- ❌ aplicația nu pornește"; FAILED=1; return }
  sleep 55
  measure "în față, nefolosită" "$1-fata" ""
  open -a Finder; sleep 15
  measure "altă aplicație în față" "$1-fundal" 3
  screencapture -x "$REPORT/$1-fundal.png"
  "$UI" "$PID" key 46 cmd; sleep 1; open -a Finder; sleep 15
  measure "minimizată" "$1-minimizata" 3
  kill "$PID"; sleep 3
}

say "## Consum în fundal, $(git rev-parse --short HEAD)"
defaults delete "$BUNDLE_ID" titleArchiveOn 2>/dev/null
round titluri "cu arhiva de titluri"
defaults write "$BUNDLE_ID" titleArchiveOn -bool false
round fara "fără arhiva de titluri"
defaults delete "$BUNDLE_ID" titleArchiveOn
cat "$SUMMARY" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
exit $FAILED
