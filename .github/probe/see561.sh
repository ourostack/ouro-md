#!/usr/bin/env bash
# List 561: #394 (switching to or from Source mode keeps your place) and #396 (the outline shows plain words afterwards).
here="$(dirname "$0")"; sed "/^HARBOUR=/,\$d" "$here/see331c.sh" > "$here/see331chead.sh"; set -- "$1"; . "$here/see331chead.sh"; tag=561
R="$T/results-561.txt"; : > "$R"; DOC=long
doc_mix() { printf '# Paper Boats\n\n'; for i in $(seq 1 60); do case $i in
  20) printf '## The river\n\n';; 30) printf -- '- red boat\n- blue boat\n- green boat\n\n';; 40) printf '| Boat | Colour |\n| --- | --- |\n| Swiftwing | Amber |\n\n';; 50) printf '```\nfold the paper twice\n```\n\n';; esac
  printf 'Paragraph %d, a made-up line about folding boats.\n\n' "$i"; done; }
doc_heads() { printf '# Paper Boats\n\n'; for i in $(seq 1 40); do case $i in
  4) printf '## The river\n\n';; 8) printf '## A `wide` **sail** heading\n\n';; 12) printf '### Some *slanted* and ~~struck~~ words\n\n';; 16) printf 'Underlined `harbour`\n---\n\n';;
  20) printf '## See [the map](https://example.com) here\n\n';; 24) printf '#### Deep end ####\n\n';; 28) printf '## C# and 3 * 4\n\n';; esac
  printf 'Paragraph %d, a made-up line about folding boats.\n\n' "$i"; done; }
flip() { if [[ $X == 640 ]]; then X=1024; SIDES=left; else X=640; SIDES="left right"; fi; } # which layout is on screen
outline() { "$T/ax" hasside "$(pid)" "${OUTW:-The harbour}" >/dev/null || { key ctrl+cmd+1; sleep 1.5; }; }
switch() { if [[ "${1:-key}" == menu ]]; then osascript -e 'tell application "System Events" to tell process "ouro-md" to click (first menu item of menu 1 of menu bar item "View" of menu bar 1 whose name contains "Source")' >/dev/null || echo "    COULD NOT USE THE MENU"; else key cmd+/; fi; flip; sleep "${2:-2}"; }
far() { "$T/wheel" 400 400 -25 60; sleep 1.2; screencapture -x "$P/$v-$tag-$n-scrolled.png"; "$T/ocr" "$P/$v-$tag-$n-scrolled.png" "$X" seq | head -2; k=$(( $("$T/ocr" "$P/$v-$tag-$n-scrolled.png" "$X" seq | sed -nE 's/.*left: paragraphs ([0-9]+) to .*/\1/p') + ${1:-3} )); }
clickp() { "$T/ax" click $(at "Paragraph $k," "Para"); sleep 0.6; }
inp() { save; echo "    zebra is in: $(grep -n zebra "$f" || echo nothing)"; grep zebra "$f" | grep -qE "graph $k,"; verdict $? "zebra is in paragraph $k, where I had clicked"; }
sides() { "$T/ax" windows "$(pid)" 2>/dev/null | sed -nE 's/^ *AX(StaticText|Button) \["(.*)"\]$/\2/p' | sort -u; }
heads() { # WHEN : what the outline says, and no marks in it
  local got; got="$(sides | grep -E 'Boats|river|sail|words|arbour|map|Deep|C#' | grep -v '\.md')"; echo "    outline, $1: $(tr '\n' '|' <<<"$got")"; screencapture -x "$P/$v-$tag-$n-outline-$(tr -c 'a-z0-9' - <<<"$1").png"
  [[ -n "$got" ]]; local any=$?; ! grep -qE '(^|", ")#+ |`|\*\*|~~|\]\(|\*slanted|####' <<<"$got" && [[ $any == 0 ]]; verdict $? "outline has plain words, $1"; }
for M in source normal; do
for r in 1 2 3; do begin "scroll, click a line, switch, type ($r)"; far; clickp; switch; near $k; key t:zebra; sleep 1; near $k; inp; done
begin "scroll, click a line, switch, wait 5 s, type"; far; clickp; switch key 5; near $k; key t:zebra; sleep 1; near $k; inp
begin "scroll, click a line, switch with the View menu, type"; far; clickp; switch menu; near $k; key t:zebra; sleep 1; inp
begin "switch there and back, type"; far; clickp; switch; switch; near $k; key t:zebra; sleep 1; near $k; inp
begin "type, switch, type more, undo"; far; clickp; key t:QQ; sleep 0.5; switch; near $k; key t:zebra; sleep 1; inp; key cmd+z; sleep 1; near $k; save; contains "QQ" "$f"; echo "    after undo: zebra $(grep -c zebra "$f"), QQ $(grep -c QQ "$f")"
begin "scroll without clicking, switch"; far 3; switch; near $k
begin "click at the top, scroll away, switch" "Paragraph 3,"; far 3; switch; near $k
begin "click a heading in the outline, switch, type"; out_ "The harbour"; sleep 1.5; switch; near 45; key t:zebra; sleep 1; near 45; save; echo "    zebra is in: $(grep -n zebra "$f" || echo nothing)"; grep zebra "$f" | grep -q '^### '; verdict $? "zebra is in that heading, and it's still a heading"
N=700; begin "700 paragraphs, click a line far down, switch, type"; "$T/wheel" 400 400 -25 60; far; clickp; switch key 4; near $k; key t:zebra; sleep 1; near $k; inp; N=70
begin "back to the top line, switch, type (nothing should move)" "Paragraph 2,"; switch; near 2; key t:zebra; sleep 1; near 2; k=2; inp
DOC=mix; OUTW='The river'
for spot in "blue boat|30" "Swiftwing|40" "fold the paper|50"; do w="${spot%|*}"; p="${spot#*|}"
begin "cursor in [$w], switch, type"; "$T/wheel" 400 400 -25 20; for t in 1 2 3 4 5 6 7 8 9 10 11 12; do q="$(at "$w" "${w:0:4}")"; y="$(sed -E 's/.* ([0-9-]+).*/\1/' <<<"${q:-0 9999}")"; [[ $y -gt 120 && $y -lt 640 ]] && break; [[ $y -le 120 ]] && d=25 || d=-25; "$T/wheel" 400 400 $d 6; sleep 0.8; done
echo "    clicking at $q"; "$T/ax" click $q; sleep 0.6; switch; near "$p"; key t:zebra; sleep 1; save; echo "    zebra is in: $(grep -n zebra "$f" || echo nothing)"; grep zebra "$f" | grep -qE "boat|wing|paper|Swift|fold"; verdict $? "zebra is in the line I had clicked"; done
DOC=long; OUTW=
done
DOC=heads; OUTW='The river'; for r in 1 2 3; do M=normal
begin "outline, to Source mode and back ($r)"; heads "before"; switch; heads "in source mode"; switch key 0.6; heads "just after switching back"; sleep 5; heads "5 s later"; click "Paragraph 3,"; key t:zebra; sleep 1.5; heads "after typing"; switch; switch; heads "after a second round"; done
M=source; begin "outline opened in Source mode, then back"; heads "in source mode"; switch key 1; heads "after switching back"; switch menu; switch menu; heads "after the View menu there and back"
M=normal; begin "outline hidden during the switch"; key ctrl+cmd+1; sleep 1; switch; switch; key ctrl+cmd+1; sleep 1.5; "$T/ax" hasside "$(pid)" "Deep end" >/dev/null || { key ctrl+cmd+1; sleep 1.5; }; heads "shown again after the switch"
M=normal; begin "edit a heading in Source mode, then back"; switch; click "The river" ; key cmd+right; key "t: bend"; sleep 1; switch; heads "after editing one"; sides | grep -q "bend"; verdict $? "the outline has the new word"
finish
