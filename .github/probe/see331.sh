#!/usr/bin/env bash
# #331: the outline in Source mode, and which part of the text each side shows afterwards.
set -u; v="$1"; tag=331; . "$(dirname "$0")/steps.sh"; X=640
doc_long() { printf '# Paper Boats\n\n'; for i in $(seq 1 "${N:-70}"); do
  [[ $i == 20 ]] && printf '## The river\n\n'; [[ $i == 30 ]] && printf 'A `wide` **sail** heading\n---\n\n'; [[ $i == 38 ]] && printf '```\n# The shore\n```\n\n'
  [[ $i == 45 ]] && printf '### The harbour\n\n'; [[ $i == 55 ]] && printf '## The shore\n\n'; [[ $i == 69 ]] && printf '## The end\n\n'
  printf 'Paragraph %d, a made-up line about folding boats.\n\n' "$i"; done; }
DOC=long
near() { # PARAGRAPH: both sides show it
  local q="$P/$v-331-$n-$1-$RANDOM.png" out; sleep 1.8; screencapture -x "$q"; out="$("$T/ocr" "$q" "$X" seq | head -2)"; echo "$out"
  for side in left right; do
    if python3 - "$side" "$1" "$out" <<'P'
import re, sys
m = re.search(sys.argv[1] + r": paragraphs (\d+) to (\d+)", sys.argv[3]); k = int(sys.argv[2])
sys.exit(0 if m and int(m[1]) <= k <= int(m[2]) else 1)
P
    then verdict 0 "$side side shows paragraph $1"; else verdict 1 "$side side shows paragraph $1"; fi
  done; }
out_() { "$T/ax" clickside "$(pid)" "$1" "${2:-1}"; }
outline() { "$T/ax" hasside "$(pid)" "The harbour" >/dev/null || { key ctrl+cmd+1; sleep 1.5; }; }
start() { SRC=1 run "$1" "${2:--}"; [[ -n "${KEEP:-}" ]] || outline; }
for r in 1 2 3; do
start "no click first ($r)"; out_ "The harbour"; near 45; key t:zebra; sleep 1; save; echo "    typed without clicking: $(grep -n zebra "$f")"
start "click in the text first ($r)" "Paragraph 3,"; out_ "The harbour"; near 45
done
start "down, back up, down again"; out_ "The harbour"; near 45; out_ "The river"; near 20; out_ "Paper Boats"; near 1; out_ "The shore"; near 55
start "the last heading"; out_ "The end"; near 69
start "a heading with formatting in it, underlined"; out_ "sail"; near 30
start "a heading whose words are also in a code block"; out_ "The shore"; near 55
start "after scrolling the typing side by hand"; "$T/wheel" 400 400 -25 60; sleep 1; out_ "The river"; near 20
start "then click there and type"; out_ "The harbour"; near 45; p="$("$T/ocr" "$(ls -t "$P"/$v-331-$n-45-*.png | head -1)" $X "find:Paragraph 46" | head -1)"; echo "$p"
y="$(sed -nE 's/.* y ([0-9]+)-.*/\1/p' <<<"$p" | head -1)"; x="$(sed -nE 's/.* x ([0-9]+) y.*/\1/p' <<<"$p" | head -1)"
"$T/ax" click $((${x:-300} + 30)) $((${y:-400} + 6)); sleep 0.5; key t:zebra; sleep 1; near 46; save; echo "    typed: $(grep -n zebra "$f")"; contains "zebra" "$f" && grep zebra "$f" | grep -q "Paragraph\|Para.*graph 46\|boats"; verdict $? "the word went where I clicked"
start "after typing at the top" "Paragraph 3,"; key t:zebra; sleep 1; out_ "The harbour"; near 45
start "after adding ten lines above" "Paragraph 3,"; key cmd+right; for i in 1 2 3 4 5 6 7 8 9 10; do key ret ret "t:New line"; done; sleep 2; out_ "The harbour"; near 45
KEEP=1; name=x; SRC= run "outline opened in the normal view, then Source mode" -; outline; key cmd+/; sleep 2; out_ "The harbour"; near 45
SRC= run "normal view, to compare" -; outline; out_ "The harbour"; X=1024; sleep 1.8; q="$P/$v-331-normal.png"; screencapture -x "$q"; "$T/ocr" "$q" 1024 seq | head -1; X=640; key t:zebra; sleep 1; save; echo "    typed without clicking: $(grep -n zebra "$f")"; KEEP=
N=700; start "700 paragraphs"; out_ "The end"; near 69; out_ "The harbour"; near 45; N=70
start "a smaller window"; osascript -e 'tell application "System Events" to tell process "ouro-md" to set size of window 1 to {900, 420}'; sleep 1; X=560; out_ "The harbour"; near 45; X=640
finish
