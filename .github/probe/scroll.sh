#!/usr/bin/env bash
# Scrolls Source mode and the normal view in a visible window, and photographs it. Usage: scroll.sh VERSION THEME
set -u
v="$1"; theme="$2"; T="$RUNNER_TEMP"; P="$T/pictures"; D="$T/docs"; mkdir -p "$P" "$D"; dom=bot.ouro.md
app="$T/app/$v/Ouro MD.app"; f="$D/scroll-$v-$theme.md"
pid() { pgrep -nx ouro-md || true; }
{ printf '# Paper Boats\n\nJump to [the harbour](#the-harbour).\n\n'
  for i in $(seq 1 70); do [[ $i == 20 ]] && printf '## The river\n\n'; [[ $i == 45 ]] && printf '## The harbour\n\n'; printf 'Paragraph %d, a made-up line about folding boats.\n\n' $i; done; } > "$f"
begin() {
  pkill -9 -x ouro-md || true; sleep 0.8
  for k in docs docBookmarks folder folderBookmark; do defaults delete $dom ouro.session.$k 2>/dev/null; done
  defaults write $dom ouro.hasLaunched -bool true; defaults write $dom ouro.autoupdate.enabled -bool false
  defaults write $dom ouro.theme "$theme"; [[ $theme == graphite ]] && defaults write $dom ouro.theme.lastDark graphite || defaults write $dom ouro.theme.lastLight "$theme"
  open -a "$app" "$f"; sleep 5
  osascript -e 'tell application "System Events" to set frontmost of (first process whose name is "ouro-md") to true'; sleep 0.5
}
snap() { screencapture -x "$P/$b-$1.png"; }
py="$T/venv/bin/python"
bars() { # PICTURE-LABEL : a bar at the right edge of each pane?
  printf '      %-16s right edge: %s' "$1" "$($py .github/probe/bar.py "$P/$b-$1.png" 960 1024)"
  [[ $mode == source ]] && printf ' | middle: %s' "$($py .github/probe/bar.py "$P/$b-$1.png" 440 600)"; echo
}
one() { # LABEL X PIXELS : scroll, picture while moving, at the stop, and 5 s later
  "$T/wheel" "$2" 400 "$3" 30 & w=$!; sleep 0.7; snap "$1-moving"; wait $w; sleep 0.15; snap "$1-stop"; sleep 5; snap "$1-later"
  echo "  $b $1"; for k in moving stop later; do bars "$1-$k"; done
  $py .github/probe/strip.py diff "$P/$b-$1-stop.png" "$P/$b-$1-later.png"
  "$T/ocr" "$P/$b-$1-later.png" 512 seq
}
mode=source; b="$v-$theme-left"; echo "== $b"; begin
osascript -e 'tell application "System Events" to keystroke "/" using command down'; sleep 2
see() { snap "$1"; echo "  $1"; "$T/ocr" "$P/$b-$1.png" 512 seq | head -2; }
see a-start
"$T/wheel" 250 400 -25 30; sleep 1; see b-wheel-over-left
"$T/wheel" 350 600 -25 30; sleep 1; see c-wheel-over-left-lower
"$T/wheel" 760 400 -25 30; sleep 1; see d-wheel-over-right
"$T/ax" click 250 400; sleep 0.5; "$T/wheel" 250 400 -25 30; sleep 1; see e-click-left-then-wheel
osascript -e 'tell application "System Events" to key code 121'; sleep 1; see f-page-down-key
osascript -e 'tell application "System Events" to key code 125 using command down'; sleep 1; see g-command-down-key
"$T/wheel" 250 400 25 30; sleep 1; see h-wheel-up-over-left
pkill -9 -x ouro-md; exit 0
