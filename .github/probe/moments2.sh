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
  "$T/ax" clicktext "$(pid)" "${3:-First line.}"; sleep 0.3
  osascript -e 'tell application "System Events" to key code 124 using command down'; sleep 0.8
}
m() { "$T/moment" "$f" "$@"; }

if [[ "${ONLY:-}" == repeat ]]; then
  echo "#### Another program writes about 655 ms after a word, $v"
  for gap in 560 600 600 600 600 640 680; do start "repeat: write $gap ms after typing ' mine'"; m " mine" 60 $gap write 3000; state; done
  stop; exit 0
fi
echo "#### Another program writes, at different moments"
for keys in "mine" " mine"; do for gap in 400 600 700 800 900 1100 1400; do
  start "write $gap ms after typing '$keys'"; m "$keys" 60 $gap write 3000; state
done; done
echo "#### Paste"
printf 'pasted' | pbcopy
for gap in 0 100 300; do start "paste, Command-S after $gap ms"; m "@" 0 $gap save 3500; done
for gap in 0 100 300; do start "paste, Command-W after $gap ms"; m "@" 0 $gap close 1000; state; [[ $gap == 0 ]] && shot paste-close; press Save; sleep 1; echo "    after Save: $(flat)"; done
start "paste, Command-Q at once"; m "@" 0 0 quit 1000; state; press "Save All"; sleep 1; echo "    after Save All: $(flat)"
for gap in 0 100; do start "paste, another program writes after $gap ms"; m "@" 0 $gap write 3000; state; done
printf ' lead and trail ' | pbcopy; start "paste of text with a space at each end, nothing else"; m "@" 0 0 none 3500; state
echo "#### Other edits, then Command-W at once"
start "cut a word"; m "(%" 200 0 close 1000; state; press Save; sleep 1; echo "    after Save: $(flat)"
echo "#### Closing and quitting at once, again"
for i in 1 2 3; do start "type, Command-W ($i)"; m "mine" 60 0 close 700; state; press Save; sleep 1; echo "    after Save: $(flat)"; done
for i in 1 2 3; do start "type, Command-Q ($i)"; m "mine" 60 0 quit 700; state; press "Save All"; sleep 1; echo "    after Save All: $(flat)"; done
start "type, Command-W, wait, then Don't Save"; m "mine" 60 0 close 3000; state; press "Don't Save"; sleep 1; echo "    after Don't Save: $(flat)"
echo "#### In a table and a code block"
table() { printf '# Paper Boats\n\n| Boat | Colour |\n| --- | --- |\n| Swift | Red |\n' > "$1"; }
code() { printf '# Paper Boats\n\n```\nfold paper\n```\n\nLast line.\n' > "$1"; }
start "table cell, Command-S at once" table Swift; m "x" 60 0 save 3000; state
start "code block, Command-S at once" code "fold paper"; m "x" 60 0 save 3000; state; shot code
stop; exit 0
