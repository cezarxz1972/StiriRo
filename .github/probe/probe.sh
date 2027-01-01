OUT=$1; mkdir -p "$OUT"
swift .github/probe/c.swift | tee "$OUT/colors.txt"
scripts/package.sh || exit 1
(sleep 1; defaults write -g NSTableViewDefaultSizeMode -int 2)
defaults write com.apple.universalaccess reduceMotion -bool false; defaults write com.apple.Accessibility ReduceMotionEnabled -int 0
swift -e "import AppKit; print(\"reduce motion\", NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)" | tee "$OUT/motion.txt"
scripts/mac-check/sidebar.sh *.app "$OUT"
defaults write -g NSTableViewDefaultSizeMode -int 3
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true'
"$OUT"/../marked/NewsRo.app/Contents/MacOS/* >/dev/null 2>&1 & PID=$!
sleep 12; U="$OUT/../ui"
"$U" $PID place 0 30 1020 700; sleep 2; screencapture -x "$OUT/large.png"
screencapture -x -v -V 8 "$OUT/anim.mov" & sleep 2; "$U" $PID press "Bibliotecă"; sleep 1.5; "$U" $PID press "Bibliotecă"; wait %2
"$U" $PID dump > "$OUT/dump.txt" 2>&1
kill -9 $PID
exit 0
# run 2
