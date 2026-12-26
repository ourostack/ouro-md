#!/usr/bin/env bash
# Second look: writes near the autosave, pastes, repeated closes and quits. Usage: moments2.sh VERSION
set -u
v="$1"; T="$RUNNER_TEMP"; P="$T/pictures"; D="$T/docs"; mkdir -p "$P" "$D"; dom=bot.ouro.md; n=0
app="$T/app/$v/Ouro MD.app"
pid() { pgrep -nx ouro-md || true; }
flat() { tr '\n' '/' < "$f"; }
shot() { screencapture -x "$P/$v-$1.png"; echo "    picture $1"; }
press() { "$T/ax" press "$(pid)" "$1"; }
stop() { pkill -9 -x ouro-md || true; sleep 0.7; }
state() { # one line: is a dialog or the bar up, and what the page of the newest document says
  local w; w="$("$T/ax" windows "$(pid)" 2>&1)"
  echo "    shows: $(grep -oE 'Do you want to save the changes|You have unsaved changes|changed on disk|not running' <<<"$w" | sort -u | tr '\n' ';') windows=$(grep -c -- '- window' <<<"$w")"
  "$T/ax" page "$(pid)" | grep -v 'page: $' | cut -c1-160 | head -1
}
plain() { printf '# Paper Boats\n\nFirst line.\n\nLast line.\n' > "$1"; }
start() { # TITLE [MAKER] [TEXT TO CLICK]
  stop; for k in docs docBookmarks folder folderBookmark; do defaults delete $dom ouro.session.$k 2>/dev/null; done
  defaults write $dom ouro.hasLaunched -bool true; defaults write $dom ouro.autoupdate.enabled -bool false
  n=$((n + 1)); f="$D/again-$v-$n.md"; echo "== $v $n: $1"; "${2:-plain}" "$f"; open -a "$app" "$f"; sleep 4
  osascript -e 'tell application "System Events" to set frontmost of (first process whose name is "ouro-md") to true'; sleep 0.3
  local i; for i in 1 2 3 4 5 6; do "$T/ax" page "$(pid)" >/dev/null; "$T/ax" clicktext "$(pid)" "${3:-First line.}" >/dev/null && { echo "    clicked the text (try $i)"; break; }; sleep 0.6; done; sleep 0.3
  osascript -e 'tell application "System Events" to key code 124 using command down'; sleep 0.8
}
m() { "$T/moment" "$f" "$@"; }

defaults read $dom ouro.autosave 2>/dev/null || echo "autosave: the app's default"
for i in 1 2; do start "type, Command-W, wait 4 s, Don't Save ($i)"; m " mine" 60 0 close 4000; state; [[ $i == 1 ]] && shot dont-save; press "Don't Save"; sleep 1.5; echo "    after Don't Save: $(flat)"; done
for i in 1 2; do start "type, Command-Q, wait 4 s, Discard ($i)"; m " mine" 60 0 quit 4000; state; press "Discard"; sleep 1.5; echo "    after Discard: $(flat)"; done
start "type, Command-W, Don't Save at once"; m " mine" 60 0 close 300; state; press "Don't Save"; sleep 4; echo "    4 s after Don't Save: $(flat)"
start "type, Command-Q, Discard at once"; m " mine" 60 0 quit 300; state; press "Discard"; sleep 4; echo "    4 s after Discard: $(flat)"
other="$D/other-$v.md"; printf '# Kites\n\nAnother document.\n' > "$other"
start "type, then open another file at once, wait 4 s, Don't Save"; m " mine" 60 0 none 0; open -a "$app" "$other"; sleep 1; echo "    1 s after opening: $(flat)"; state; sleep 4; echo "    5 s after opening: $(flat)"; state; press "Don't Save"; sleep 1.5; echo "    after Don't Save: $(flat)"; state
table() { printf '# Paper Boats\n\n| Boat | Colour |\n| --- | --- |\n| Swift | Red |\n' > "$1"; }
code() { printf '# Paper Boats\n\n```\nfold paper\n```\n\nLast line.\n' > "$1"; }
start "table cell, Command-S at once" table Swift; m "x" 60 0 save 3000
start "code block, Command-S at once" code "fold paper"; m "x" 60 0 save 3000
stop; exit 0
