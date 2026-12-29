#!/usr/bin/env bash
# #415, real double-clicks. Usage: see415.sh VERSION
set -u; v="$1"; tag=415; . "$(dirname "$0")/steps.sh"
doc_line() { printf 'Some **%s** here.\n\nLast words\n' "one two three"; }
doc_gone() { printf 'Some ~~loud words~~ here.\n\nLast words\n'; }
doc_soft() { printf 'Some *loud words* here.\n\nLast words\n'; }
doc_link() { printf 'See [big blue boats](https://example.com/a/long/address) sail.\n\nLast words\n'; }
doc_code() { printf 'Run `make big boats` now.\n\nLast words\n'; }
doc_head() { printf '## Some **loud words** here\n\nLast words\n'; }
doc_two() { printf 'A **bold bit** and then plain ends here.\n\nLast words\n'; }
doc_cell() { printf '| A | B |\n| --- | --- |\n| Some **loud words** here | x |\n\nLast words\n'; }
doc_wrap() { printf 'This line is long enough that it has to wrap somewhere near the right edge of the page, so the **marks that appear can push words** from the end of one line down to the start of the next one when they show.\n\nLast words\n'; }
doc_lots() { printf "Some **don't stop 3.14 caf\xc3\xa9 \xe6\x97\xa5\xe6\x9c\xac\xe8\xaa\x9e here** end.\n\nLast words\n"; }
T3="one two three"
doc_lod() { printf 'Some ~~lod words~~ here.\n\nLast words\n'; }
doc_tall() { printf 'Some **one two three** here.\n\n'; for i in $(seq 1 60); do printf 'Paragraph %d about boats.\n\n' "$i"; done; }
doc_under() { printf 'And _soft hush_ now.\n\nLast words\n'; }
doc_calm() { printf 'Then _calm_\n\nLast words\n'; }
doc_long() { printf 'Then **mmmmmmmm i** too.\n\nLast words\n'; }
doc_fence() { printf 'First.\n\n```\nlet boats = many\n```\n\nLast words\n'; }
doc_strong() { printf 'Some __one two three__ here.\n\nLast words\n'; }
doc_both() { printf 'Some **one *two* three** and ***four five*** here.\n\nLast words\n'; }
doc_item() { printf -- '- first **loud words** here\n- second ~~soft hush~~ now\n\nLast words\n'; }
doc_quote() { printf '> Some **loud words** here.\n\nLast words\n'; }
doc_pair() { printf 'Some **bold bit** and ~~loud words~~ here.\n\nLast words\n'; }
for r in 1 2 3; do
DOC=gone run "struck, middle of loud $r" - "dbl:loud words|lo" want:loud pic:struck k:cmd+c clip
DOC=line run "bold, start of two $r" - "dbl:$T3|one t" want:two
DOC=line run "bold, start of one $r" - "dbl:$T3|o" want:one
done
for p in "on:one" "one tw:two" "one two t:three" "one two thre:three"; do DOC=line run "bold, after '${p%%:*}'" - "dbl:$T3|${p%%:*}" "want:${p#*:}" pic:bold; done
DOC=gone run "struck, words" - "dbl:loud words|loud wo" want:words
DOC=soft run "italic, loud" - "dbl:loud words|l" want:loud
DOC=link run "link, blue" - "dbl:big blue boats|big b" want:blue pic:link
DOC=code run "code, big" - "dbl:make big boats|make b" want:big
DOC=head run "heading, bold" - "dbl:loud words|l" want:loud pic:head
DOC=head run "heading, plain" - "dbl:Some|So" want:Some
DOC=cell run "table" - "dbl:loud words|l" want:loud
DOC=wrap run "near the edge, appear" - "dbl:marks that appear|marks that ap" want:appear pic:wrap
DOC=wrap run "near the edge, push" - "dbl:can push words|can pu" want:push pic:wrap
DOC=lots run "don't" - "dbl:don't stop|do" "want:don't"
DOC=lots run "3.14" - "dbl:stop 3.14|stop 3" want:3.14
DOC=two run "marks earlier in the line close" "bold bit" w:1 "dbl:plain ends|plai" want:plain
DOC=two run "marks earlier in the line close, next word" "bold bit" w:1 "dbl:plain ends|plain e" want:ends
DOC=line run "cursor already there" "$T3" w:1 "dbl:$T3|one t" want:two
DOC=line run "plain word" - "dbl:Last words|La" want:Last
DOC=gone run "all selected first" "Last words" k:cmd+a "dbl:loud words|lo" want:loud pic:all
echo "##### dragging, tripling, then using it"
DOC=line run "drag on" - "dbldrag:$T3|on|$T3|$T3" "want:$T3" pic:dragon
DOC=line run "drag back" - "dbldrag:$T3|one two th|$T3|one" "want:$T3"
DOC=two run "plain, drag on" - "dbldrag:then plain|th|then plain|then pl" "want:then plain"
DOC=long run "short drag into a long word" - "dbldrag:mmmmmmmm i|mmmmmmmm i|mmmmmmmm i|mmmmmmmm" "want:mmmmmmmm i" pic:long
DOC=long run "no drag beside a long word" - "dbl:mmmmmmmm i|mmmmmmmm " sel
DOC=fence run "fenced code" - "dbl:let boats|let bo" sel pic:fence
DOC=fence run "fenced code, cursor there first" "let boats" w:1 "dbl:let boats|let bo" sel pic:fence
DOC=line run "triple" - "triple:$T3|one t" sel
DOC=line run "type over" - "dbl:$T3|one t" T:six save "has:Some **one six three** here."
DOC=gone run "delete" - "dbl:loud words|lo" k:del save sel "hasnt:loud"
DOC=line run "make italic" - "dbl:$T3|one t" "k:cmd+c" clip
DOC=line run "click once after" - "dbl:$T3|one t" "click:Last words" w:1 T:X save "has:X"
DOC=lod run "a word with a letter typed into it" "lod words" k:cmd+left "k:right*9" T:u "click:Last words" w:1 "dbl:lo|lo" want:loud pic:split
DOC=tall run "drag past the bottom" - "dbldown:$T3|on" pic:down
DOC=tall run "plain word, drag past the bottom" - "dbldown:Some|So" pic:down
DOC=tall run "drag past the bottom, still moving" - "dblmove:$T3|on" pic:move
DOC=tall run "plain word, drag past the bottom, still moving" - "dblmove:Some|So" pic:move
DOC=under run "underscores, soft" - "dbl:soft hush|so" want:soft pic:under
DOC=calm run "underscores, drag into the space after" - "dbldrag:calm|ca|calm|calm" sel pic:calm
DOC=under run "underscores, hush" - "dbl:soft hush|soft hu" want:hush
echo "##### ways the report did not try"
DOC=gone run "slow, struck, middle of loud" - "slow:loud words|lo" want:loud
DOC=line run "slow, after t of two" - "slow:$T3|one t" want:two pic:slow
DOC=line run "slow, after o of one" - "slow:$T3|o" want:one
DOC=strong run "__bold__, two" - "dbl:$T3|one t" want:two
DOC=both run "italic inside bold" - "dbl:two|t" want:two pic:both
DOC=both run "bold italic" - "dbl:four five|four f" want:five
DOC=item run "list, bold" - "dbl:loud words|l" want:loud
DOC=item run "list, struck" - "dbl:soft hush|soft h" want:hush
DOC=quote run "quote, bold" - "dbl:loud words|loud w" want:words
DOC=pair run "cursor in another marked phrase" "bold bit" w:1 "dbl:loud words|lo" want:loud
DOC=pair run "one double-click after another" - "dbl:bold bit|bo" want:bold w:1 "dbl:loud words|lo" want:loud
DOC=gone run "copy the word" - "dbl:loud words|lo" k:cmd+c "clipis:loud"
DOC=gone run "type over, undo" - "dbl:loud words|lo" T:calm save "has:~~calm words~~" k:cmd+z k:cmd+z k:cmd+z k:cmd+z save
SRC=1 DOC=line run "two" - "dbl:$T3|one t" want:two
finish
