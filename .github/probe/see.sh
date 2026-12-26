#!/usr/bin/env bash
# Second look, for #295: words pasted, cut and undone, as well as typed. Says which copy is really running. Usage: see.sh VERSION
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
  local i; for i in 1 2 3 4 5 6; do "$T/ax" page "$(pid)" >/dev/null; "$T/ax" clicktext "$(pid)" "First line." >/dev/null && { echo "    ready (try $i), running $(ps -o comm= -p "$(pid)" | grep -oE 'app/[0-9.]+')"; break; }; sleep 0.8; done; sleep 0.3
  osascript -e 'tell application "System Events" to key code 124 using command down'; sleep 0.8
}
m() { "$T/moment" "$f" "$@"; }


clip() { printf ' pasted' | pbcopy; }
try() { # WHAT KEYS [KEYS TYPED FIRST, THEN LEFT TO AUTOSAVE]
  local what="$1" keys="$2" first="${3:-}" i
  for i in 1 2; do
    start "$what, Command-S at once ($i)"; clip; [[ -n "$first" ]] && m "$first" 60 0 none 4000; m "$keys" 60 0 save 700
    start "$what, Command-W at once ($i)"; clip; [[ -n "$first" ]] && m "$first" 60 0 none 4000; m "$keys" 60 0 close 900; state; press Save; sleep 2; echo "    file in the end: $(flat)"
    start "$what, Command-Q at once ($i)"; clip; [[ -n "$first" ]] && m "$first" 60 0 none 4000; m "$keys" 60 0 quit 900; state; press "Save All"; sleep 2.5; echo "    file in the end: $(flat)"
    start "$what, another program writes at once ($i)"; clip; [[ -n "$first" ]] && m "$first" 60 0 none 4000; m "$keys" 60 0 write 2500; state; press "Keep My Edits"; sleep 2.5; echo "    file in the end: $(flat)"
  done
}
echo "##### $v: #295"
try "typed" " mine"
try "pasted" "@"
try "cut a word" "(%"
try "typed, autosaved, then undone" "~" " mine"
menupaste() { osascript -e 'tell application "System Events" to tell process "ouro-md" to click menu item "Paste" of menu "Edit" of menu bar item "Edit" of menu bar 1' >/dev/null; }
for i in 1 2; do
  start "Paste from the Edit menu, Command-W at once ($i)"; clip; menupaste; m "" 0 0 close 900; state; press Save; sleep 2; echo "    file in the end: $(flat)"
done
echo "##### $v: #300"
start "type, wait 10 s"; m " mine" 60 0 none 10000; echo "    file: $(flat)"; shot second-typed-and-saved
start "paste, wait 10 s"; clip; m "@" 60 0 none 10000; echo "    file: $(flat)"; shot second-pasted-and-saved
stop; exit 0
