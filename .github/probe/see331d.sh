#!/usr/bin/env bash
# After #331: the core outline steps again, then two leftovers without the outline: switching mode, and clicking the title bar.
here="$(dirname "$0")"; sed "/^HARBOUR=/,\$d" "$here/see331c.sh" > "$here/see331chead.sh"; set -- "$1"; . "$here/see331chead.sh"; tag=331d
R="$T/results-331d.txt"; : > "$R"; HARBOUR='### The harbour'; DOC=long
landed() { save; show; python3 - "$orig" "$f" "$1" <<'P'
import sys,re
o,n=[open(p,encoding="utf-8").read() for p in sys.argv[1:3]]; line=sys.argv[3]
o=re.sub(r"(?m)^---$","-"*25,o) # both releases lengthen this underline when they save
i=o.index(line); marks=len(line)-len(line.lstrip("#>- ")); at=n.find("zebra")-i
print("    zebra is", "missing" if "zebra" not in n else f"at character {at} of the heading; its marks take {marks}")
sys.exit(0 if marks<=at<=len(line) and n==o[:i+at]+"zebra"+o[i+at:] else 1)
P
  verdict $? "zebra went into the heading, which is still one, and nothing else changed"; }
where() { save; echo "    zebra is in: $(grep -n zebra "$f" || echo nothing)"; }
far() { "$T/wheel" 400 400 -25 60; sleep 1.2; screencapture -x "$P/$v-331d-$n-scrolled.png"; "$T/ocr" "$P/$v-331d-$n-scrolled.png" "$X" seq | head -2; }
mid() { "$T/ocr" "$P/$v-331d-$n-scrolled.png" "$X" seq | sed -nE 's/.*left: paragraphs ([0-9]+) to .*/\1/p'; }
for M in source normal; do for r in 1 2 3; do
begin "outline, type ($r)"; out_ "The harbour"; sleep 0.3; key t:zebra; near 45; landed "$HARBOUR"
begin "the end, then the first heading, type ($r)"; out_ "The end"; near 69; out_ "Paper Boats"; near 1; key t:zebra; landed '# Paper Boats'
if [[ $M == source ]]; then
begin "outline, click the preview ($r)" "Paragraph 3,"; out_ "The harbour"; sleep 1.5; "$T/ax" click $("$T/ax" at "$(pid)" "Paragraph 46," "Para" 640); near 45
begin "outline, right-click the preview ($r)" "Paragraph 3,"; out_ "The harbour"; sleep 1.5; "$T/ax" rightclick $("$T/ax" at "$(pid)" "Paragraph 46," "Para" 640); sleep 1; key esc; near 45
fi
begin "NO OUTLINE CLICK: scroll, click a line, switch mode, type ($r)"; far; k=$(( $(mid) + 3 )); "$T/ax" click $(at "Paragraph $k," "Para"); sleep 0.6; key cmd+/; sleep 2; if [[ $M == source ]]; then X=1024; SIDES=left; else X=640; SIDES="left right"; fi; near $k; key t:zebra; sleep 1; near $k; where; grep zebra "$f" | grep -q "graph $k"; verdict $? "zebra is in paragraph $k, where I had clicked"
begin "NO OUTLINE CLICK: scroll, click a line, click the title bar, type ($r)"; far; k=$(( $(mid) + 3 )); "$T/ax" click $(at "Paragraph $k," "Para"); sleep 0.6; IFS=, read -r wx wy ww wh <<<"$(win)"; h=$((r * 12)); echo "    window at $wx,$wy, $ww by $wh; clicking $h below its top"; "$T/ax" click $((wx + ww / 2)) $((wy + h)); near $k; key t:zebra; sleep 1; near $k; where; grep zebra "$f" | grep -q "graph $k"; verdict $? "zebra is in paragraph $k, where I had clicked"
done; done
finish
