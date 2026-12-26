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
one() { # LABEL X PIXELS : scroll, picture while moving, at the stop, and 5 s later
  "$T/wheel" "$2" 400 "$3" 30 & w=$!; sleep 0.7; snap "$1-moving"; wait $w; sleep 0.15; snap "$1-stop"; sleep 5; snap "$1-later"
  echo "  $b $1"; "$T/venv/bin/python" .github/probe/strip.py diff "$P/$b-$1-stop.png" "$P/$b-$1-later.png"
}
for mode in source normal; do
  b="$v-$theme-$mode"; echo "== $b"; begin
  [[ $mode == source ]] && osascript -e 'tell application "System Events" to keystroke "/" using command down'; sleep 2; snap 0-top
  "$T/ax" page "$(pid)" | grep -oE '\b(Desktop|Tablet|Mobile/Wechat|Wechat|Zhihu)\b' | sort | uniq -c
  "$T/ax" windows "$(pid)" | head -3
  for s in 1 2 3; do one "$s-right" 760 -25; done
  one 4-back 760 25
  [[ $mode == source ]] && { one 5-left 250 -25; one 6-left 250 -25; }
  "$T/venv/bin/python" .github/probe/strip.py "$P/strip-$b.png" "$P/$b"-0-top.png "$P/$b"-1-right-{moving,stop,later}.png "$P/$b"-2-right-{moving,later}.png
  [[ $mode == source ]] && "$T/venv/bin/python" .github/probe/strip.py "$P/strip-$b-left.png" "$P/$b"-5-left-{moving,stop,later}.png "$P/$b"-6-left-{moving,later}.png
  osascript -e 'tell application "System Events" to keystroke "1" using {command down, control down}'; sleep 1.5
  "$T/ax" clickside "$(pid)" "The harbour"; sleep 2; snap 7-heading
done
pkill -9 -x ouro-md; exit 0
