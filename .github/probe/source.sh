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
begin "the wheel, as reported"; see start
wheel $L 400 -25 30; see wheel-over-left
wheel 350 600 -25 30; see wheel-over-left-lower
hand key cmd+up; sleep 1; see command-up
"$T/ax" click $L 400; wheel $L 400 -25 30; see click-then-wheel
wheel $L 400 25 200; see wheel-back-to-the-top
wheel $L 400 -100 80; see wheel-to-the-end
begin "a mouse wheel's clicks, and a trackpad's finger"; hand notch $L 400 -3 12; sleep 1; see mouse-clicks
hand pad $L 400 -12 60; sleep 1.5; see trackpad
begin "Page Down and Page Up"; "$T/ax" click $L 400; sleep 0.3; key pgdn; sleep 1; see page-down-1; key pgdn; sleep 1; see page-down-2; key pgup; sleep 1; see page-up; key end; sleep 1; see end-key; key home; sleep 1; see home-key
begin "arrow keys past the edge, then typing"; click "Paragraph 3,"; key 'down*50'; sleep 1; see down-50; key "t:zebra"; sleep 1.5; see typed-there; finds zebra typed-there; key 'up*46'; sleep 1; see up-46
begin "dragging a selection past the bottom, and back past the top"; hand clip plain none; hand drag 60 244 200 703 4000; sleep 0.5; see drag-down; key cmd+c; sleep 0.4; hand clipget | grep -oE 'Paragraph [0-9]+' | sed -n '1p;$p' | tr '\n' ' '; echo
begin "dragging upwards"; key cmd+down; sleep 1; see at-the-end; hand drag 200 500 60 88 4000; sleep 0.5; see drag-up; hand clip plain none; key cmd+c; sleep 0.4; hand clipget | grep -oE 'Paragraph [0-9]+' | sed -n '1p;$p' | tr '\n' ' '; echo
begin "a heading in the outline"; key ctrl+cmd+1; sleep 1.5; X=640; see outline-open; "$T/ax" clickside "$(pid)" "The harbour"; sleep 1.5; see outline-harbour; wheel 380 400 -25 20; see wheel-after-outline; "$T/ax" clickside "$(pid)" "The river"; sleep 1.5; see outline-river; key ctrl+cmd+1; X=541
begin "Find"; key cmd+f; sleep 1; key "t:Paragraph 60"; sleep 0.8; key ret; sleep 1.2; see find-60; key esc; sleep 1; see find-closed
begin "typing at the end"; click "Paragraph 3,"; key cmd+down; sleep 1; see command-down
for i in 1 2 3 4 5 6 7 8; do key "t:New line $i" ret ret; done; key "t:zebra at the end"; sleep 1.5; see typed-at-the-end; finds zebra typed-at-the-end; key cmd+s; sleep 1; echo "      file ends: $(tail -3 "$f" | tr '\n' '/')"
wheel $L 400 25 40; see wheel-up-after-typing
begin "scroll, click, type in the middle"; wheel $L 400 -25 40; see before-typing; "$T/ax" click 200 400; sleep 0.5; key "t:zebra"; sleep 2; see typed-in-the-middle; finds zebra typed-in-the-middle; key cmd+s; sleep 1; echo "      file line: $(grep -n zebra "$f")"; sleep 3; see five-seconds-later
begin "the wheel over the preview"; wheel 760 400 -25 40; see wheel-over-preview
begin "normal view to Source mode and back"; key cmd+/; sleep 1.5; X=1024; wheel 500 400 -25 40; see normal-scrolled; X=541; key cmd+/; sleep 2; see into-source; wheel $L 400 -25 20; see source-scrolled; key cmd+/; sleep 2; X=1024; see back-to-normal; wheel 500 400 -25 20; see normal-again; X=541
begin "700 paragraphs" 700; wheel $L 400 -200 100; see long-wheel; key cmd+down; sleep 2; see long-end
begin "a dark theme" 70 graphite; wheel $L 400 -25 30; see dark-wheel
begin "a small window"; osascript -e 'tell application "System Events" to tell process "ouro-md" to set size of window 1 to {900, 420}'; sleep 1; X=470; see small-start; wheel 200 250 -25 30; see small-wheel; X=541
begin "another program changes the file while you're halfway down"; wheel $L 400 -25 40; see halfway; printf 'Added by another program.\n' >> "$f"; sleep 4; see after-other-program
begin "Page Down, then type"; "$T/ax" click 200 400; sleep 0.3; key 'pgdn*3'; sleep 1; see three-pages-down; key "t:zebra"; sleep 1.5; see typed-after-page-down; finds zebra typed-after-page-down
begin "Find, then Find Next"; key cmd+f; sleep 1; key "t:Paragraph 5"; sleep 0.8; key ret; sleep 1; key 'cmd+g*5'; sleep 1.2; see find-next-5
stop; exit 0
