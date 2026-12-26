#!/usr/bin/env bash
# Types into one released copy of Ouro MD and acts in the same moment. Usage: moments.sh VERSION
set -u
v="$1"; T="$RUNNER_TEMP"; P="$T/pictures"; D="$T/docs"; mkdir -p "$P" "$D"; dom=bot.ouro.md; n=0
app="$T/app/$v/Ouro MD.app"
pid() { pgrep -nx ouro-md || true; }
look() { local p; p="$(pid)"; if [[ -z "$p" ]]; then echo "    the app is not running"; else "$T/ax" windows "$p" 2>&1 | grep -vE 'Sidebar|File Status' | cut -c1-200 | head -20; "$T/ax" page "$p" | cut -c1-200 | head -3; fi; }
shot() { screencapture -x "$P/$v-$1.png"; echo "    picture $1"; }
press() { "$T/ax" press "$(pid)" "$1"; }
stop() { pkill -9 -x ouro-md || true; sleep 1; }
doc() { printf '# Paper Boats\n\nFirst line.\n\nLast line.\n' > "$1"; }
start() { # $1 is what is being tried, $2 the document maker
  stop; for k in docs docBookmarks folder folderBookmark; do defaults delete $dom ouro.session.$k 2>/dev/null; done
  defaults write $dom ouro.hasLaunched -bool true; defaults write $dom ouro.autoupdate.enabled -bool false
  n=$((n + 1)); f="$D/doc-$v-$n.md"; echo "== $v $n: $1"; "${2:-doc}" "$f"; open -a "$app" "$f"; sleep 6
  osascript -e 'tell application "System Events" to set frontmost of (first process whose name is "ouro-md") to true'; sleep 0.5
  "$T/ax" click 600 "${3:-186}"; sleep 0.4
  osascript -e 'tell application "System Events" to key code 124 using command down'; sleep 1.2
}
m() { "$T/moment" "$f" "$@"; }

for gap in 0 300 600; do
  start "another program writes $gap ms after typing"; m " mine" 60 $gap write 5000; look
  if [[ $gap == 0 ]]; then shot 1-other-program-writes; fi
  press "Keep My Edits" && { sleep 3; echo "    after Keep My Edits: $(tr '\n' '/' < "$f")"; }
done
start "another program writes right after one key"; m "x" 60 0 write 5000; look
start "another program writes while typing goes on"; m " one two three four five six seven eight" 100 0 writemid 5000; look; shot 2-other-program-writes-mid-typing
press "Keep My Edits" && { sleep 3; echo "    after Keep My Edits: $(tr '\n' '/' < "$f")"; }

for gap in 0 300; do start "Command-S $gap ms after typing"; m " mine" 60 $gap save 4000; done
start "Command-S right after one key"; m "x" 60 0 save 4000
start "Command-S right after Backspace"; m "<<<<<" 60 0 save 4000
start "Command-S right after Return and a word"; m "^new" 60 0 save 4000
printf ' pasted' | pbcopy; start "Command-S right after a paste"; m "@" 60 0 save 4000
start "scripted typing, then Command-S in the same script"
osascript -e 'tell application "System Events"' -e 'keystroke " scripted"' -e 'keystroke "s" using command down' -e 'end tell'; m "" 0 0 none 1; sleep 0.4; echo "    file 0.4 s later: $(tr '\n' '/' < "$f")"; sleep 4; echo "    file 4 s later: $(tr '\n' '/' < "$f")"

start "Command-W right after typing"; m " mine" 60 0 close 1300; look; shot 3-close
press Save && sleep 2; echo "    after Save: $(tr '\n' '/' < "$f")"; look
start "red close button right after typing"; m " mine" 60 0 red 1300; look; press Save && sleep 2; echo "    after Save: $(tr '\n' '/' < "$f")"
start "Command-W right after one key"; m "x" 60 0 close 1300; look; press Save && sleep 2; echo "    after Save: $(tr '\n' '/' < "$f")"
start "Command-W, then Cancel"; m " mine" 60 0 close 1300; press Cancel; sleep 4; look; echo "    file: $(tr '\n' '/' < "$f")"
start "scripted typing, then Command-W in the same script"
osascript -e 'tell application "System Events"' -e 'keystroke " scripted"' -e 'keystroke "w" using command down' -e 'end tell'; sleep 1.2; look; press Save && sleep 2; echo "    after Save: $(tr '\n' '/' < "$f")"

start "Command-Q right after typing"; m " mine" 60 0 quit 1300; look; shot 4-quit
press "Save All" && sleep 3; echo "    after Save All: $(tr '\n' '/' < "$f")"; echo "    running: $(pid)"
start "Command-Q right after one key"; m "x" 60 0 quit 1300; look; press "Save All" && sleep 3; echo "    after Save All: $(tr '\n' '/' < "$f")"

start "autosave timing after a word, nothing else pressed"; m " mine" 60 0 none 6000
start "autosave while typing goes on"; m " one two three four five six seven eight" 100 0 none 6000
stop; exit 0
