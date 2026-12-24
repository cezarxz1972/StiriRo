#!/bin/zsh
R=$RUNNER_TEMP/r; mkdir -p $R
APPS=(*.app(N)); APP=$PWD/$APPS[1]; NAME=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$APP/Contents/Info.plist")
swiftc -O scripts/mac-check/ui.swift -o $R/ui || exit 1
open "$APP"; sleep 25; PID=$(pgrep -x "$NAME" | head -1)
ui() { $R/ui $PID "$@" }
shot() { screencapture -x $R/$1.png; ui dump > $R/$1.txt 2>&1 }
ui press "Căutare online"; sleep 2; shot 1-gol
ui write "guvern"; sleep 6; shot 3-local
ui press "Arată mai multe"; sleep 2; ui scroll 400; sleep 2; shot 4-online
kill -0 $PID && echo ALIVE; footprint -p $PID | grep phys_footprint: | head -1
for f in $R/*.txt; do echo "::group::${f:t}"; grep -vE "AXGroup \[\]|AXUnknown \[\]" $f | head -260; echo "::endgroup::"; done
for i in $R/*.png; do sips -s format jpeg -s formatOptions 45 -Z 1100 $i --out ${i:r}.jpg >/dev/null 2>&1; echo "::group::${i:t:r}.jpg"; base64 -b 1000 -i ${i:r}.jpg; echo "::endgroup::"; done
