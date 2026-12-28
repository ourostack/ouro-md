#!/usr/bin/env bash
# #331 again: what happens after the outline has moved both sides.
sed '/^for r in 1 2 3/,$d' "$(dirname "$0")/see331.sh" > "$(dirname "$0")/see331head.sh"; set -- "$1"; . "$(dirname "$0")/see331head.sh"; tag=331b
R="$T/results-331b.txt"; : > "$R"
where() { echo "    zebra is in: $(grep -n zebra "$f" || echo nothing)"; }
for r in 1 2 3; do
start "outline, click the typing side, type"; out_ "The harbour"; near 45; "$T/ax" click $(at "Paragraph 46," "Para"); sleep 0.6; key t:zebra; sleep 1; near 46; save; where; grep zebra "$f" | grep -q 'graph 46'; verdict $? "zebra went where I clicked"
start "outline, click the preview"; out_ "The harbour"; sleep 1.5; q="$("$T/ax" at "$(pid)" "Paragraph 46," "Para" 640)"; echo "    preview at $q"; "$T/ax" click $q; near 45
start "outline, right-click the preview"; out_ "The harbour"; sleep 1.5; q="$("$T/ax" at "$(pid)" "Paragraph 46," "Para" 640)"; "$T/ax" rightclick $q; sleep 1; key esc; near 45
start "outline, right-click the typing side"; out_ "The harbour"; sleep 1.5; "$T/ax" rightclick $(at "Paragraph 46," "Para"); sleep 1; key esc; near 45
start "outline, then type without clicking"; out_ "The harbour"; sleep 1.5; key t:zebra; near 45; save; where; grep zebra "$f" | grep -q harbour; verdict $? "zebra is at the heading"
start "cursor in paragraph 3, outline, then type" "Paragraph 3,"; out_ "The harbour"; sleep 1.5; key t:zebra; near 45; save; where
start "outline, then the wheel"; out_ "The harbour"; sleep 1.5; "$T/wheel" 400 400 -25 6; near 47
done
finish
