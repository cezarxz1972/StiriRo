#!/bin/zsh
# Starts the app bundle (built by scripts/package.sh) on a clean Mac and checks it from the outside:
# it opens and stays up, a smart folder made in its window survives a restart, and its memory use.
# Meant for the GitHub-hosted Mac: it uses the real data folder and takes over mouse and keyboard.
#
#   scripts/mac-check/run.sh <report folder>
set -uo pipefail
cd "${0:A:h}/../.."
[[ -n "${CI:-}" ]] || { echo "Runs only in CI: it would use your own NewsRo data."; exit 2; }
REPORT=${1:?report folder}
# The app's name may change, so it is read from the bundle that package.sh left here.
APPS=("$PWD"/*.app(N))
(( $#APPS == 1 )) || { echo "Expected one .app in $PWD, found $#APPS"; exit 1 }
APP=$APPS[1]
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist" }
PROCESS=$(plist CFBundleExecutable)
BUNDLE_ID=$(plist CFBundleIdentifier)
mkdir -p "$REPORT"
DB="$HOME/Library/Application Support/StiriRO/stiri.sqlite"
FOLDER="Verificare cloud"
SUMMARY="$REPORT/summary.md"
FAILED=0

say() { echo "$1" | tee -a "$SUMMARY" }
pass() { say "- ✅ $1" }
flunk() { say "- ❌ $1"; FAILED=1 }
check() { local text=$1; shift; if "$@"; then pass "$text"; else flunk "$text"; fi }
shot() { screencapture -x "$REPORT/$1.png" || true }
ui() { "$UI" "$PID" "$@" }
running() { kill -0 "$PID" 2>/dev/null }
sql() { sqlite3 "$DB" "$1" 2>/dev/null }
eventually() { # eventually <seconds> <command…>
  local end=$((SECONDS + $1)); shift
  while (( SECONDS < end )); do "$@" >/dev/null 2>&1 && return 0; sleep 1; done
  return 1
}
launch() {
  open "$APP"
  eventually 30 pgrep -x "$PROCESS" || return 1
  PID=$(pgrep -x "$PROCESS" | head -1)
}
# Physical footprint, the "Memory" column of Activity Monitor.
memory() {
  if ! running; then flunk "memorie $1: aplicația nu mai rulează"; return; fi
  footprint -p "$PID" > "$REPORT/footprint-$2.txt" 2>&1
  local now=$(grep -m1 -Eo 'phys_footprint: .*' "$REPORT/footprint-$2.txt" | cut -d' ' -f2-)
  say "- memorie, $1: ${now:-necunoscut}"
}

UI="$REPORT/../ui"
swiftc -O scripts/mac-check/ui.swift -o "$UI" || exit 1

say "## $PROCESS pe $(sw_vers -productVersion), $(git rev-parse --short HEAD)"
rm -rf "$HOME/Library/Application Support/StiriRO"
PID=0
if ! launch; then flunk "aplicația pornește"; exit 1; fi
sleep 25
check "aplicația pornește și rămâne deschisă" running
thrifty() { ps eww -o command= -p "$PID" | grep -q "MallocSpaceEfficient=1" }
check "alocatorul economic este pornit" thrifty
shot 1-pornire
check "fereastra principală se deschide" ui exists "Astăzi"
sleep 35
shot 2-dupa-un-minut
SDK=$(vtool -show-build "$APP/Contents/MacOS/$PROCESS" | awk '$1 == "sdk" { print int($2); exit }')
check "aspectul nou de macOS (SDK $SDK)" test "${SDK:-0}" -ge 26
say "- articole salvate local: $(sql 'SELECT count(*) FROM articles')"
sql "SELECT json_extract(json,'\$.source'), count(*) FROM articles GROUP BY 1" > "$REPORT/articles-by-source.txt"
memory "după un minut" start
ui dump > "$REPORT/ui-start.txt" 2>&1

ui press "Căutare online"; sleep 3
ui press "Arhivă 2008–2017"; sleep 3
shot p1-arhiva
ui press "Conectează indexul mare…"; sleep 2
shot p2-fereastra
ui dump > "$REPORT/ui-p2.txt" 2>&1
ui type "Adresa (libsql://…)" "libsql://nu-exista-newsro.turso.io"; sleep 1
ui type "Cheia" "cheie-de-proba"; sleep 1
ui key 36; sleep 12
shot p3-cheie-gresita
ui dump > "$REPORT/ui-p3.txt" 2>&1
ui key 53; sleep 1
ui type "Caută în presa 2008–2017" "cutremur vrancea 2009-2012"; ui key 36; sleep 14
shot p4-rezultate
ui dump > "$REPORT/ui-p4.txt" 2>&1
check "arhiva găsește știri" grep -qE "Mediafax.*[1-9]" "$REPORT/ui-p4.txt"
check "aplicația rămâne deschisă" running
exit $FAILED

echo "Smart folder…"
ui press-end "Dosar inteligent nou" && eventually 10 ui exists "Salvează dosarul"
sleep 1
# The fields are known to accessibility by their example text.
ui type "ex. Sănătate" "$FOLDER"
ui type "ex. \"Ministerul" "guvern"
sleep 1
shot 3-dosar
ui dump > "$REPORT/ui-folder.txt" 2>&1
ui press "Salvează dosarul"
in_db() { [[ $(sql "SELECT count(*) FROM smart_folders WHERE name = '$FOLDER' AND query = 'guvern'") == 1 ]] }
check "dosarul inteligent se salvează" eventually 10 in_db
sleep 3
shot 4-dosar-salvat
ui press "Anulează" >/dev/null 2>&1   # only there when saving failed; it would block the next steps

echo "Latest…"
ui press "Latest"; sleep 25   # the rows' pages are read meanwhile
shot 4b-latest
ui dump > "$REPORT/ui-latest.txt" 2>&1
check "Latest arată ora publicării" grep -qE "acum ([0-9]+ (sec|min|ore|de ore)|o oră)" "$REPORT/ui-latest.txt"
check "nicio știre din capul listei nu este fără oră" test "$(grep -c "Ora publicării nu este" "$REPORT/ui-latest.txt")" = 0
check "Latest arată și ora actualizării" grep -q "Actualizat [0-9]" "$REPORT/ui-latest.txt"
check "nicio știre Digi24 nu are ora ultimei editări drept oră de publicare" test "$(sql "SELECT count(*) FROM catalog WHERE outlet = 'digi24' AND json_extract(json,'\$.datePrecision') = 'second' AND json_extract(json,'\$.outletUpdatedAt') IS NULL")" = 0

echo "Reading…"
ui press "Astăzi"; sleep 3
for step in 1 2 3; do ui scroll 60; sleep 2; done
shot 5-derulare
memory "după derularea paginii" scroll
ui scroll -400; sleep 1
ui action "Mai multe opțiuni"; sleep 1
shot 5b-meniu-card
ui key 53; sleep 1
ui press "Citește" || ui click 45 75   # the „Breaking acum" story, else the first card
sleep 10
shot 6-articol
memory "cu un articol deschis" article
heap -s -H -guessNonObjects "$PID" 2>&1 | head -80 > "$REPORT/heap-article.txt"
ui dump > "$REPORT/ui-article.txt" 2>&1

echo "Restart…"
kill -0 "$PID" && osascript -e "tell application id \"$BUNDLE_ID\" to quit"
stopped() { ! running }
check "aplicația se închide normal" eventually 20 stopped
running && kill -9 "$PID"
if launch; then
  sleep 40
  check "aplicația repornește" running
  check "dosarul apare și după repornire" ui exists "$FOLDER"
  shot 7-repornire
  memory "după repornire" restart
  sleep 120   # the background page reads that follow a refresh have ended by now
  memory "în repaus, la trei minute după repornire" rest
  vmmap -summary "$PID" > "$REPORT/vmmap-restart.txt" 2>&1
  # What fills the heap, by type and total size.
  heap -s -H -guessNonObjects "$PID" 2>&1 | head -120 > "$REPORT/heap-restart.txt"
else
  flunk "aplicația repornește"
fi

# Reading the window's accessibility tree, as the steps above do, makes SwiftUI build and keep it,
# so the figures that count for a reader without VoiceOver come from a start that never reads it.
quit() { osascript -e "tell application id \"$BUNDLE_ID\" to quit"; eventually 20 stopped || kill -9 "$PID" }
echo "Without accessibility…"
quit
plain() { # plain <name> <text>
  launch || return
  sleep 60
  memory "$2, după un minut" $1-start
  for step in 1 2 3; do ui scroll 60; sleep 2; done
  sleep 6
  memory "$2, după derulare" $1-scroll
  ui scroll -400; sleep 1
  ui click 45 75; sleep 12
  shot 8-articol-$1
  memory "$2, cu un articol deschis" $1-article
  ui scroll 200; sleep 2
  shot 9-sfarsit-articol-$1
  memory "$2, la capătul articolului" $1-article-end
  quit
}
plain plain "fără accesibilitate"

echo "An old day…"
if launch; then
  sleep 20
  ui press "Ediție pe dată"; sleep 2
  shot 20-editie-alegere
  ui type "Data ediției" "11 martie 2011"; ui key 36
  # 11 March 2011, midnight to midnight in Bucharest.
  protv_2011() { sql "SELECT count(*) FROM catalog WHERE outlet = 'protv' AND published >= 1299794400 AND published < 1299880800" }
  has_2011() { (( $(protv_2011) > 40 )) }
  eventually 90 has_2011; sleep 4
  shot 21-editie-2011
  ui dump > "$REPORT/ui-editie-2011.txt" 2>&1
  say "- știri ProTV din 11 martie 2011: $(protv_2011), dintre care din copii salvate (Wayback Machine): $(sql "SELECT count(*) FROM catalog WHERE outlet = 'protv' AND json_extract(json,'\$.archivedCopyURL') IS NOT NULL")"
  if has_2011; then
    pass "Ediție pe dată aduce știrile ProTV din 2011"
  elif grep -q "verificare în browser" "$REPORT/ui-editie-2011.txt"; then
    say "- ⚠️ stirileprotv.ro cere o verificare în browser de la acest Mac din cloud, iar aplicația o spune"
  else
    flunk "Ediție pe dată aduce știrile ProTV din 2011"
  fi
  # Menus are opened with the mouse: the accessibility call would only return once they close.
  ui press-end "Microsite-uri Știrile ProTV"; sleep 1; shot 22-microsite-uri; ui key 53; sleep 1
  ui press-end "Exportă"; sleep 1; shot 23-export; ui key 53; sleep 1
  ui press-end "Mai multe"; sleep 1; shot 24-mai-multe; ui key 53; sleep 1
  ui press "Briefing"; sleep 3
  ui type "Data ediției" "11 martie 2011"; ui key 36; sleep 8
  shot 25-briefing-2011
  ui dump > "$REPORT/ui-briefing-2011.txt" 2>&1
  memory "cu o zi din 2011 în Ediție și Briefing" old-day
  quit
else
  flunk "aplicația pornește pentru o zi veche"
fi

echo "Archive search…"
if launch; then
  sleep 20
  # Outlets that also answer a data centre are enough here: this checks the app, not the outlets.
  search() { ui key 40 cmd; sleep 1; ui key 0 cmd; ui write "$1"; sleep 1; ui key 36 }
  search "paula herlo"; sleep 2
  ui press "Autori"; sleep 45
  shot 15-autori
  ui dump > "$REPORT/ui-search-author.txt" 2>&1
  check "căutarea după autor ajunge la ani trecuți" grep -qE "[0-9]+ (de )?articole · .*20(0[89]|1[0-9]|2[0-5]) – " "$REPORT/ui-search-author.txt"
  ui press "Toate"; sleep 1
  search "klaus iohannis"
  sleep 12
  shot 10-cautare
  ui dump > "$REPORT/ui-search.txt" 2>&1
  check "filtrele căutării apar" eval 'ui exists "Doar video" && ui exists "Cercetare profundă" && ui exists "Oricând" && ui exists "Interval de date…"'
  # The oldest of the five year buttons: a fixed year moves into "Alt an…" when a new year starts.
  year=$(( $(date +%Y) - 4 ))
  ui press "$year"
  sleep 45
  shot 11-cautare-an
  ui dump > "$REPORT/ui-search-year.txt" 2>&1
  check "căutarea pe anul $year găsește doar știri din $year" grep -qE "[0-9]+ (de )?(articole|articol) .*· ([^ ]+ $year – )?[^ ]+ $year\"" "$REPORT/ui-search-year.txt"
  memory "în timpul unei cercetări profunde" search
  ui press "Doar video"; sleep 20
  shot 12-doar-video
  ui press "Doar video"; ui press "Interval de date…"; sleep 2
  shot 13-interval
  check "perioada se alege din calendar" ui exists "O singură zi"
  ui press "Aplică"; sleep 2   # Escape would also end the search
  ui press "Pe surse" || ui press "O sursă nu a răspuns" || ui press " surse nu au răspuns"; sleep 2
  shot 14-pe-surse
  ui click 60 92; sleep 1   # closes the popover
  ui press "Oprește" >/dev/null 2>&1; sleep 5
  ui key 43 cmd; sleep 3
  ui scroll 25; sleep 1
  shot 16-arhiva-de-titluri
  ui dump > "$REPORT/ui-settings.txt" 2>&1
  check "arhiva de titluri apare în Setări" ui exists "Adună titlurile din toți anii"
  ui key 13 cmd; sleep 1
  # Asks Google News, so only in a run a person starts.
  if [[ "${ONLINE:-}" == true ]]; then
    ui press "Căutare online"; sleep 2
    # The sidebar's search field may still hold the keyboard.
    ui type "Caută articole și subiecte" "cutremur vrancea"; ui key 36; sleep 8
    shot 17-online
    ui press "Caută în toți anii, din 2008"; sleep 12
    shot 18-toti-anii
    # Six questions to Google News and one to GDELT with its second try, with their pauses.
    sleep 60
    shot 19-toti-anii-gata
    ui dump > "$REPORT/ui-online.txt" 2>&1
    check "căutarea în toți anii găsește știri" grep -qE "Google News [1-6]/6" "$REPORT/ui-online.txt"
    check "căutarea online nu rămâne agățată" sh -c '! grep -q "Căutare online ·" "$1"' _ "$REPORT/ui-online.txt"
    if grep -q "Încarcă mai vechi" "$REPORT/ui-online.txt"; then
      ui press "Încarcă mai vechi"; sleep 20
      shot 20-intervale-mai-vechi
    fi
    say "- GDELT prin https: $(curl -sS -m 40 -o /dev/null -w '%{http_code} după %{time_total} s (TLS %{time_appconnect} s)' 'https://api.gdeltproject.org/api/v2/doc/doc?query=guvern%20sourcecountry:romania&mode=artlist&format=json&maxrecords=5&timespan=1week' 2>&1)"
  fi
  # Minimised: the reading stops and the app rests.
  search "guvern buget"; sleep 5
  ui key 46 cmd; sleep 25
  local_cpu() { ps -o cputime= -p "$PID" | awk -F'[:.]' '{ print ($1 * 60 + $2) * 100 + $3 }' }
  BEFORE=$(local_cpu); sleep 30; AFTER=$(local_cpu)
  sample "$PID" 5 -file "$REPORT/sample-minimizat.txt" >/dev/null 2>&1
  say "- procesor cu fereastra minimizată în timpul unei căutări: $(( (AFTER - BEFORE) / 30.0 ))% în 30 s"
  check "aplicația se odihnește cu fereastra minimizată" test $(( AFTER - BEFORE )) -lt 150
  quit
else
  flunk "aplicația pornește pentru căutare"
fi

# The headline archive is off until the person turns it on; then it fills by itself.
titles() { sqlite3 "$HOME/Library/Application Support/StiriRO/titles.sqlite" "SELECT count(*) FROM stories${1:-}" 2>/dev/null || echo 0 }
check "arhiva de titluri este oprită din start" test "$(titles)" -eq 0
defaults write "$BUNDLE_ID" titleArchiveOn -bool true
if launch; then
  many_titles() { [[ "$(titles)" -gt 1000 ]] }
  eventually 180 many_titles
  say "- titluri adunate după pornirea arhivei: $(titles), dintre care $(titles " WHERE source = 0") de la Știrile ProTV"
  check "arhiva de titluri se adună" many_titles
  quit
else
  flunk "aplicația pornește cu arhiva de titluri"
fi
defaults delete "$BUNDLE_ID" titleArchiveOn

# Who allocated what is still in use. Recording the call stacks costs memory: no figures from here.
echo "Call stacks…"
MallocStackLogging=lite "$APP/Contents/MacOS/$PROCESS" >/dev/null 2>&1 &
PID=$!
sleep 45
for step in 1 2 3; do ui scroll 60; sleep 2; done
ui scroll -400; sleep 1
ui click 45 75; sleep 12
heap -s -H "$PID" 2>&1 | head -90 > "$REPORT/heap-stacks.txt"
malloc_history "$PID" -callTree 2>/dev/null > "$REPORT/calltree.log"
python3 scripts/mac-check/calltree.py "$REPORT/calltree.log" "$PROCESS" > "$REPORT/stacks.txt" 2>&1
sed -n '/^Call graph/,$p' "$REPORT/calltree.log" | head -12 | cut -c1-200 >> "$REPORT/stacks.txt"
rm -f "$REPORT/calltree.log"
kill -9 "$PID"

cp "$HOME"/Library/Logs/DiagnosticReports/"$PROCESS"*(N) "$REPORT/" 2>/dev/null && flunk "macOS a înregistrat o blocare (vezi raportul)"
log show --last 10m --predicate "process == \"$PROCESS\" AND messageType >= 16" --style compact 2>/dev/null | tail -300 > "$REPORT/errors.log"
[[ -n "${GITHUB_STEP_SUMMARY:-}" ]] && cat "$SUMMARY" >> "$GITHUB_STEP_SUMMARY"

# The same evidence in the run's log, readable where artifacts cannot be downloaded.
for file in "$REPORT"/{ui-*.txt,articles-by-source.txt,vmmap-*.txt,heap-*.txt,stacks.txt,footprint-*.txt,errors.log}(N); do
  echo "::group::${file:t}"; head -400 "$file"; echo "::endgroup::"
done
for image in "$REPORT"/*.png(N); do
  sips -s format jpeg -s formatOptions 45 -Z 1100 "$image" --out "${image:r}.jpg" >/dev/null 2>&1
  echo "::group::${image:t:r}.jpg"; base64 -b 1000 -i "${image:r}.jpg"; echo "::endgroup::"
  rm -f "${image:r}.jpg"
done
exit $FAILED
