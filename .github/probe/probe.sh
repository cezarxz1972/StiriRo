OUT=$1; mkdir -p "$OUT"
swiftc -O scripts/mac-check/ui.swift -o /tmp/ui
dark() { osascript -e "tell application \"System Events\" to tell appearance preferences to set dark mode to $1"; sleep 1; }
dark true
open -a News; sleep 12
PID=$(pgrep -x News | head -1)
ui() { /tmp/ui "$PID" "$@" }
ui press "Continue"; sleep 5
ui place 0 30 1020 700; sleep 1
for try in 1 2 3; do /tmp/ui "$PID" press "Cancel"; sleep 1; for p in AMSUIPaymentViewService_macOS AuthKitUIService; do q=$(pgrep -x $p | head -1); [[ -n $q ]] && /tmp/ui $q press "Cancel"; done; sleep 2; done
ps ax -o pid,comm | grep -i "viewservice\|uiservice" | head
screencapture -x "$OUT/1.png"
# the Cancel button of the sign-in sheet, then the round close button
cat > /tmp/c.swift <<'S'
import CoreGraphics
import Foundation
let p = CGPoint(x: Double(CommandLine.arguments[1])!, y: Double(CommandLine.arguments[2])!)
for t in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap); usleep(90000) }
S
swiftc /tmp/c.swift -o /tmp/c
/tmp/c 524 637; sleep 3; screencapture -x "$OUT/2.png"
/tmp/c 266 111; sleep 3; screencapture -x "$OUT/3.png"
ui dump > "$OUT/dump.txt" 2>&1
screencapture -x "$OUT/4-dark.png"
screencapture -x -v -V 11 "$OUT/anim.mov" & sleep 2.5
/tmp/c 197 215; sleep 1.6; /tmp/c 197 215; sleep 1.6; /tmp/c 80 172; sleep 1.5; /tmp/c 80 140; wait
/tmp/c 80 108; sleep 3; screencapture -x "$OUT/5-search.png"; ui dump > "$OUT/dump-search.txt" 2>&1
/tmp/c 80 140; sleep 2; /tmp/c 800 400; sleep 5; screencapture -x "$OUT/6-article.png"
osascript -e 'tell application "Finder" to activate'; sleep 2; screencapture -x "$OUT/7-inactive.png"
dark false; ui exists "x"; sleep 2; screencapture -x "$OUT/8-light-article.png"; /tmp/c 80 140; sleep 2; screencapture -x "$OUT/9-light.png"
exit 0
