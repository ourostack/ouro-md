#!/usr/bin/env bash
# Tries one released copy of Ouro MD on the faults in #295, #300 and #305, and on what their fixes could have broken. Usage: see.sh VERSION
set -u
v="$1"; T="$RUNNER_TEMP"; P="$T/pictures"; D="$T/docs"; mkdir -p "$P" "$D"; dom=bot.ouro.md; n=0
app="$T/app/$v/Ouro MD.app"
pid() { pgrep -nx ouro-md || true; }
flat() { tr '\n' '/' < "$f"; }
shot() { screencapture -x "$P/$v-$1.png"; echo "    picture $1"; }
press() { "$T/ax" press "$(pid)" "$1"; }
stop() { pkill -9 -x ouro-md || true; sleep 0.7; }
state() {
  local w p; p="$(pid)"; [[ -z "$p" ]] && { echo "    the app has closed"; return; }
  w="$("$T/ax" windows "$p" 2>&1)"
  echo "    shows: $(grep -oE 'Do you want to save the changes|You have unsaved changes|changed on disk' <<<"$w" | sort -u | tr '\n' ';') windows=$(grep -c -- '- window' <<<"$w") says-Edited=$(grep -cE '\bEdited\b' <<<"$w")"
  "$T/ax" page "$p" | grep -v 'page: $' | cut -c1-200 | head -1
}
start() { # TITLE [autosave: true/false]
  stop; for k in docs docBookmarks folder folderBookmark; do defaults delete $dom ouro.session.$k 2>/dev/null; done
  defaults write $dom ouro.hasLaunched -bool true; defaults write $dom ouro.autoupdate.enabled -bool false; defaults write $dom ouro.autosave -bool "${2:-true}"
  n=$((n + 1)); f="$D/boats-$v-$n.md"; echo "== $v $n: $1"
  printf '# Paper Boats\n\nFirst line.\n\nLast line.\n' > "$f"; open -a "$app" "$f"; sleep 4
  osascript -e 'tell application "System Events" to set frontmost of (first process whose name is "ouro-md") to true'; sleep 0.3
  local i; for i in 1 2 3 4 5 6; do "$T/ax" page "$(pid)" >/dev/null; "$T/ax" clicktext "$(pid)" "First line." >/dev/null && { echo "    ready (try $i)"; break; }; sleep 0.8; done; sleep 0.3
  osascript -e 'tell application "System Events" to key code 124 using command down'; sleep 0.8
}
m() { "$T/moment" "$f" "$@"; }

echo "##### $v: #295, words just typed"
for i in 1 2; do
  start "another program writes the file while I type ($i)"; m " one two three four five six" 100 0 writemid 3000; state; [[ $i == 1 ]] && shot 295-write
  press "Keep My Edits"; sleep 3; echo "    file after Keep My Edits: $(flat)"
  start "another program writes right after my last key ($i)"; m " mine" 60 0 write 3000; state; press "Keep My Edits"; sleep 3; echo "    file after Keep My Edits: $(flat)"
  start "Command-S right after my last key ($i)"; m " mine" 60 0 save 600
  start "Command-W right after my last key, Save ($i)"; m " mine" 60 0 close 700; state; press Save; sleep 2; echo "    file after Save: $(flat)"
  start "Command-Q right after my last key, Save All ($i)"; m " mine" 60 0 quit 700; state; press "Save All"; sleep 3; echo "    file after Save All: $(flat)"; state
done

echo "##### $v: #300, the title says Edited"
start "the title before typing"; state; shot 300-a-untouched
start "type, then wait 20 s"; m " mine" 60 0 none 300; shot 300-b-just-typed; state; sleep 20; echo "    file: $(flat)"; state; shot 300-c-after-20s
m " again" 60 0 save 3000; state; shot 300-d-after-save
osascript -e 'tell application "Finder" to activate'; sleep 2; osascript -e 'tell application "System Events" to set frontmost of (first process whose name is "ouro-md") to true'; sleep 1.5; state; shot 300-e-finder-and-back
start "another program writes, Reload from Disk"; m " mine" 60 0 write 2500; press "Reload from Disk"; sleep 2.5; state; echo "    file: $(flat)"; shot 300-f-reloaded
start "autosave off: the title must still say it is unsaved" false; m " mine" 60 0 none 6000; state; shot 300-g-autosave-off-unsaved
m "" 0 0 none 1; osascript -e 'tell application "System Events" to keystroke "s" using command down'; sleep 2; echo "    file after Command-S: $(flat)"; state; shot 300-h-autosave-off-saved

echo "##### $v: #305, Don't Save"
for i in 1 2 3; do
  start "Command-W, wait 5 s, Don't Save ($i)"; m " mine" 60 0 close 5000; state; [[ $i == 1 ]] && shot 305-question; press "Don't Save"; sleep 3; echo "    file after Don't Save: $(flat)"
  start "Command-Q, wait 5 s, Discard ($i)"; m " mine" 60 0 quit 5000; state; press Discard; sleep 3; echo "    file after Discard: $(flat)"; state
done
echo "##### $v: what those fixes could have broken"
start "Command-W, wait 5 s, Save"; m " mine" 60 0 close 5000; press Save; sleep 2; echo "    file after Save: $(flat)"
start "Command-W, wait 5 s, Cancel, touch nothing"; m " mine" 60 0 close 5000; press Cancel; sleep 5; echo "    file 5 s after Cancel: $(flat)"; state
start "Command-Q, wait 5 s, Cancel, touch nothing"; m " mine" 60 0 quit 5000; press Cancel; sleep 5; echo "    file 5 s after Cancel: $(flat)"; state
start "Command-W, Cancel, type more"; m " mine" 60 0 close 3000; press Cancel; sleep 1; m " more" 60 0 none 4000; state
start "a word autosaved, then another word, Command-W, Don't Save"; m " kept" 60 0 none 5000; m " dropped" 60 0 close 4000; state; press "Don't Save"; sleep 3; echo "    file after Don't Save: $(flat)"
start "autosave off, Command-W, Don't Save" false; m " mine" 60 0 close 4000; press "Don't Save"; sleep 2; echo "    file after Don't Save: $(flat)"
stop; exit 0
