set -x
OUT=$1; mkdir -p "$OUT"
swift .github/probe/measure.swift | tee "$OUT/measure.txt"
swiftc -O scripts/mac-check/ui.swift -o /tmp/ui
ls -d /System/Applications/News.app; defaults read -g AppleLocale
dark() { osascript -e "tell application \"System Events\" to tell appearance preferences to set dark mode to $1"; sleep 1; }
dark true
open -a News; sleep 15
PID=$(pgrep -x News | head -1); echo "pid $PID"
ui() { /tmp/ui "$PID" "$@" }
screencapture -x "$OUT/a-open.png"
ui dump > "$OUT/news-dump.txt" 2>&1; head -150 "$OUT/news-dump.txt"
for b in "Continue" "Not Now" "Get Started" "Turn On"; do ui press "$b" && sleep 3; done
screencapture -x "$OUT/b-continued.png"
ui place 0 30 1020 700; sleep 2; screencapture -x "$OUT/c-dark.png"
ui dump > "$OUT/news-dump2.txt" 2>&1
screencapture -x -v -V 9 "$OUT/anim.mov" &
sleep 2; ui click 18 42; sleep 2; ui click 18 42; sleep 2; ui click 8 32; wait
dark false; sleep 2; screencapture -x "$OUT/d-light.png"
ls -la "$OUT"
exit 0
