#!/usr/bin/env bash
# #306: scrolls the side you type in, in the installed app, and reads what each side shows. Usage: source.sh VERSION
set -u
v="$1"; . "$(dirname "$0")/lib.sh"; s=0; L=250; X=541
long() { printf '# Paper Boats\n\n'; for i in $(seq 1 "$1"); do [[ $i == 20 ]] && printf '## The river\n\n'; [[ $i == 45 ]] && printf '## The harbour\n\n'; printf 'Paragraph %d, a made-up line about folding boats.\n\n' "$i"; done; }
begin() { # TITLE [PARAGRAPHS] [THEME]
  n=$((n + 1)); f="$D/source-$n.md"; long "${2:-70}" > "$f"; echo "== $n $1"; launch "$f" "${3:-quartz}"; [[ $n == 1 ]] && which_copy; key cmd+/; sleep 1.8; }
see() { s=$((s + 1)); local q="$P/$v-source-$(printf %02d $s)-$1.png"; screencapture -x "$q"; echo "  [$s] $1"; "$T/ocr" "$q" "$X" seq | head -2; }
finds() { local w="$1"; "$T/ocr" "$P/$v-source-$(printf %02d $s)-$2.png" "$X" "find:$w" | grep -v 'button names' || true; }
wheel() { "$T/wheel" "$@"; sleep 1; }
ends() { hand clip plain none; key cmd+c; sleep 0.4; echo "      selected: $(hand clipget | grep -oE 'Paragraph [0-9]+' | sed -n '1p;$p' | tr '\n' ' ')"; }
for i in 1 2; do
begin "click in the text first, then the outline ($i)"; click "Paragraph 3,"; key ctrl+cmd+1; sleep 1.5; X=640; "$T/ax" clickside "$(pid)" "The harbour"; sleep 2; see clicked-then-outline; X=541; key ctrl+cmd+1
done
stop; exit 0
