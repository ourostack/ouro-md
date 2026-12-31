#!/usr/bin/env bash
# #331: click a heading in the outline, then type, paste or click elsewhere, in Source mode and the normal view.
here="$(dirname "$0")"; sed '/^for r in 1 2 3/,$d' "$here/see331.sh" > "$here/see331head.sh"; set -- "$1"; . "$here/see331head.sh"; tag=331c
R="$T/results-331c.txt"; : > "$R"
doc_odd() { printf '# Paper Boats\n\n'; for i in $(seq 1 70); do case $i in
  10|60) printf '## Same name\n\n';; 20) printf '> ## Quoted isle\n\n';; 27) printf -- '- ## Listed bay\n\n';; 34) printf '***\n\n## After stars\n\n';;
  41) printf 'A `wide` **sail** heading\n---\n\n';; 48) printf '```\n# The shore\n```\n\n';; 54) printf '## The shore\n\n';; 66) printf '#### Deep end ####\n\n';; esac
  printf 'Paragraph %d, a made-up line about folding boats.\n\n' "$i"; done; }
SIDES="left right"
near() { local q="$P/$v-331c-$n-$1-$RANDOM.png" out side; sleep 1.8; screencapture -x "$q"; out="$("$T/ocr" "$q" "$X" seq | head -2)"; echo "$out"
  for side in $SIDES; do python3 -c 'import re,sys
m=re.search(sys.argv[1]+r": paragraphs (\d+) to (\d+)",sys.argv[3]); k=int(sys.argv[2]); sys.exit(0 if m and int(m[1])<=k<=int(m[2]) else 1)' "$side" "$1" "$out"; verdict $? "$side side shows paragraph $1"; done; }
# begin NAME [CLICK_TEXT] : opens the document in the mode $M with the outline showing
begin() { if [[ $M == source ]]; then SRC=1; X=640; SIDES="left right"; else SRC=; X=1024; SIDES=left; fi; run "$M: $1" "${2:--}"; name="$M: $1"; outline; }
landed() { # LINE [WORD] : WORD is inside LINE, which is still the heading it was, and nothing else changed
  save; show; python3 - "$orig" "$f" "$1" "${2:-zebra}" <<'P'
import sys
o,n=[open(p,encoding="utf-8").read() for p in sys.argv[1:3]]; line,w=sys.argv[3:]
i=o.index(line); ok=any(n==o[:j]+w+o[j:] for j in range(i,i+len(line)+1))
marks=len(line)-len(line.lstrip("#>- ")); at=n.find(w)-i
print(f"    {w} is {'missing' if w not in n else 'at character %d of the heading line; its marks take %d' % (at,marks)}")
sys.exit(0 if ok and at>=marks else 1)
P
  verdict $? "[${2:-zebra}] went into the heading, which is still one, and nothing else changed"; }
win() { osascript -e 'tell application "System Events" to tell process "ouro-md" to get {position, size} of window 1' | tr -d ' '; }
HARBOUR='### The harbour'
for M in source normal; do
DOC=long
for r in 1 2 3; do
begin "type straight away ($r)"; out_ "The harbour"; sleep 0.3; key t:zebra; near 45; landed "$HARBOUR"
begin "cursor in paragraph 3, wait 4 s, type ($r)" "Paragraph 3,"; out_ "The harbour"; near 45; sleep 2.5; key t:zebra; near 45; landed "$HARBOUR"
if [[ $M == source ]]; then
begin "click the preview, then type ($r)" "Paragraph 3,"; out_ "The harbour"; sleep 1.5; q="$("$T/ax" at "$(pid)" "Paragraph 46," "Para" 640)"; echo "    preview at $q"; "$T/ax" click $q; near 45; key t:zebra; sleep 1; save; show; near 45
begin "right-click the preview ($r)" "Paragraph 3,"; out_ "The harbour"; sleep 1.5; q="$("$T/ax" at "$(pid)" "Paragraph 46," "Para" 640)"; "$T/ax" rightclick $q; sleep 1; key esc; near 45
fi
done
begin "paste" "Paragraph 3,"; hand clip plain mine; out_ "The harbour"; sleep 0.5; key cmd+v; near 45; landed "$HARBOUR" mine
begin "Return, then type" "Paragraph 3,"; out_ "The harbour"; sleep 0.5; key ret t:zebra; near 45; save; show; contains "# Paper Boats\n\nParagraph 1," "$f"; verdict $? "the top of the file is as it was"
begin "type, undo" "Paragraph 3,"; out_ "The harbour"; sleep 0.5; key t:zebra; sleep 1; key cmd+z; near 45; save; show; ! contains zebra "$f"; verdict $? "undo took the word out"
begin "words selected before" "Paragraph 3,"; key cmd+left shift+opt+right; out_ "The harbour"; sleep 0.5; key t:zebra; near 45; landed "$HARBOUR"
begin "typed just before" "Paragraph 3,"; key cmd+right t:QQ; out_ "The harbour"; sleep 0.5; key t:zebra; near 45; save; show; contains "boats.QQ" "$f"; verdict $? "the earlier word is kept"; grep zebra "$f" | grep -q '^### .*'; verdict $? "zebra is in the heading"
begin "the first heading, from below" ; out_ "The end"; near 69; out_ "Paper Boats"; near 1; key t:zebra; landed '# Paper Boats'
begin "the last heading"; out_ "The end"; near 69; key t:zebra; landed '## The end'
begin "two clicks: river, then harbour"; out_ "The river"; near 20; out_ "The harbour"; sleep 0.5; key t:zebra; near 45; landed "$HARBOUR"
begin "after the wheel" "Paragraph 3,"; "$T/wheel" 400 400 -25 60; sleep 1; out_ "The river"; near 20; key t:zebra; landed '## The river'
begin "then click the title bar, type" "Paragraph 3,"; out_ "The harbour"; sleep 1; IFS=, read -r wx wy ww wh <<<"$(win)"; "$T/ax" click $((wx + ww / 2)) $((wy + 8)); near 45; key t:zebra; near 45; landed "$HARBOUR"
begin "then click empty sidebar" "Paragraph 3,"; out_ "The harbour"; sleep 1; IFS=, read -r wx wy ww wh <<<"$(win)"; "$T/ax" click $((wx + 90)) $((wy + wh - 60)); near 45; key t:zebra; near 45; landed "$HARBOUR"
begin "then another app and back, type" "Paragraph 3,"; out_ "The harbour"; sleep 1; osascript -e 'tell application "Finder" to activate'; sleep 1.5; front; near 45; key t:zebra; near 45; landed "$HARBOUR"
begin "close the sidebar, type" "Paragraph 3,"; out_ "The harbour"; sleep 1; key cmd+shift+l; sleep 1; key t:zebra; near 45; landed "$HARBOUR"
begin "switch mode after the click, type" "Paragraph 3,"; out_ "The harbour"; sleep 1; key cmd+/; sleep 2; [[ $M == source ]] && { X=1024; SIDES=left; } || { X=640; SIDES="left right"; }; near 45; key t:zebra; sleep 1; near 45; landed "$HARBOUR"
N=700; begin "700 paragraphs"; out_ "The harbour"; sleep 0.5; key t:zebra; near 45; landed "$HARBOUR"; N=70
DOC=odd
begin "second of two headings with one name"; out_ "Same name" 2; near 60; key t:zebra; sleep 1; save; show; awk '/Paragraph 59,/{a=1} a&&/zebra/{f=1} END{exit !f}' "$f"; verdict $? "zebra is in the second one"
begin "heading in a quote"; out_ "Quoted isle"; near 20; key t:zebra; landed '> ## Quoted isle'
begin "heading in a list"; out_ "Listed bay"; near 27; key t:zebra; landed '- ## Listed bay'
begin "heading after a *** rule"; out_ "After stars"; near 34; key t:zebra; landed '## After stars'
begin "underlined heading with formatting"; out_ "sail"; near 41; key t:zebra; landed 'A `wide` **sail** heading'
begin "words also in a code block"; out_ "The shore"; near 54; key t:zebra; landed '## The shore'
begin "heading with closing marks"; out_ "Deep end"; near 66; key t:zebra; landed '#### Deep end ####'
done
finish
