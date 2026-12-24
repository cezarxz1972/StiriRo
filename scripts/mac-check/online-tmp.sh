#!/bin/zsh
R=$RUNNER_TEMP/r; mkdir -p $R
APPS=(*.app(N)); APP=$PWD/$APPS[1]; NAME=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$APP/Contents/Info.plist")
swiftc -O scripts/mac-check/ui.swift -o $R/ui || exit 1
open "$APP"; sleep 25; PID=$(pgrep -x "$NAME" | head -1)
ui() { $R/ui $PID "$@" }
shot() { screencapture -x $R/$1.png; ui dump > $R/$1.txt 2>&1 }
ui press "Căutare online"; sleep 2; shot 1-gol
ui write "inundatii 2021"; sleep 0.2; screencapture -x $R/2-scrie.png; sleep 6; shot 3-rezultate
ui scroll 40; sleep 1; ui scroll -80; sleep 1
ui press "Toate sursele"; sleep 1; screencapture -x $R/4-meniu.png
ui write "HotNews"; sleep 1; ui key 36; sleep 6; shot 5-sursa
ui key 0 cmd; ui write "zxqvkjwpt qqzzxx"; ui key 36; sleep 6; shot 6-nimic
ui press "Caută fără filtru de sursă"; sleep 6; shot 7-fara-filtru
ui type "Caută articole și subiecte" ""; ui key 0 cmd; ui write "aderare Schengen"; ui key 36; sleep 7; shot 8-schengen
ui click 60 62; sleep 1; screencapture -x $R/9-deschide.png; sleep 12; shot 10-articol
kill -0 $PID && echo ALIVE; footprint -p $PID | grep phys_footprint: | head -1
for f in $R/*.txt; do echo "::group::${f:t}"; grep -vE "AXGroup \[\]|AXUnknown \[\]" $f | head -260; echo "::endgroup::"; done
for i in $R/*.png; do sips -s format jpeg -s formatOptions 45 -Z 1100 $i --out ${i:r}.jpg >/dev/null 2>&1; echo "::group::${i:t:r}.jpg"; base64 -b 1000 -i ${i:r}.jpg; echo "::endgroup::"; done
