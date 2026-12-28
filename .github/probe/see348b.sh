#!/usr/bin/env bash
# The odd results from the first run, tried again on both releases, next to typing by hand.
set -u; v="$1"; tag=348b; . "$(dirname "$0")/steps.sh"; F="First line."; E="k:cmd+right"; IN="k:cmd+left right*2"; S="k:cmd+left"
for r in 1 2 3; do echo "##### #314, round $r, $v"
TWO='c:one\n\ntwo '
run "header cell Boat: mine_" Colour "k:cmd+left left cmd+left" "c:mine " v save "has:| mine Boat "
run "two paragraphs at a line's end, then type next" "$F" "$E" "$TWO" v T:next save "has:two next"
run "two lines at a line's end, then type next" "$F" "$E" 'c:one\ntwo ' v T:next save "has:two next"
run "two lines into a cell, before Green" Green "$S" 'c:one\ntwo' v save pic:cell2 k:cmd+z w:0.6 save same
run "bold _mine_ inside First" "$F" "$IN" "h:<b> mine </b>|| mine " v save reopen pic:bold "has:**mine**"
done
run "two paragraphs, Paste as Plain Text, then type next" "$F" "$E" "$TWO" pv T:next save "has:two next"
run "two paragraphs, Edit > Paste, then type next" "$F" "$E" "$TWO" menu:Paste T:next save "has:two next"
run "two paragraphs, 5 s, then type next" "$F" "$E" "$TWO" v w:5 T:next save "has:two next"
run "two paragraphs, formatted, then type next" "$F" "$E" "h:<p>one</p><p>two </p>||one\n\ntwo " v T:next save "has:two next"
run "two paragraphs at the document's end, then type next" "Last words" "$E" "$TWO" v T:next save "has:two next"
run "two list items, then type next" "red boat" "$E" 'c:- one\n- two ' v T:next save "has:two next"
SRC=1 run "two paragraphs, then type next" "$F" "$E" "$TWO" v T:next save "has:two next"
run "two lines into a cell, Paste as Plain Text" Green "$S" 'c:one\ntwo' pv save
run "two lines into a cell, after Swift" Swift "$E" 'c:one\ntwo' v save
run "two lines over the whole of Green" Green "$S" "k:shift+opt+right" 'c:one\ntwo' v save
run "bold mine_ at a line's end" "$F" "$E" "h:<b>mine </b>||mine " v save
run "by hand: a space and X before Green" Green "$S" "T: X" save
SRC=1 run "mine_ in the table's source, before Swift" "$F" "k:down*7 cmd+left" "c:mine " v save "has:mine | Swift"
echo "##### #330, $v"; W="Some "
for r in 1 2 3; do echo "round $r"
run "paste over inline, in the code" "$W" "k:cmd+left opt+right*2 shift+opt+left" sel pic:before c:mine v pic:pasted save "has:\`mine code\`"
run "paste over inline, close at once" "$W" "k:cmd+left opt+right*2 shift+opt+left" c:mine vq k:cmd+w "kept:\`mine code\`" state
done
run "paste over inline, selected forwards" "$W" "k:cmd+left opt+right right*2 shift+opt+right" sel c:mine v save "has:\`mine code\`"
run "paste over _code" "$W" "k:cmd+left opt+right*2 shift+opt+right" sel c:mine v save "has:\`inlinemine\`"
run "paste over a double-clicked word in the code" - "dbl:inline code|inl" sel c:mine v save "has:mine code"
run "paste over inline, Edit > Paste" "$W" "k:cmd+left opt+right*2 shift+opt+left" c:mine menu:Paste save "has:\`mine code\`"
run "paste over inline, Paste as Plain Text" "$W" "k:cmd+left opt+right*2 shift+opt+left" c:mine pv save "has:\`mine code\`"
run "type X over inline" "$W" "k:cmd+left opt+right*2 shift+opt+left" T:X save "has:\`X code\`"
run "paste over inline, then type X" "$W" "k:cmd+left opt+right*2 shift+opt+left" c:mine v T:X save "has:\`mineX code\`"
run "one letter over: paste over i" "$W" "k:cmd+left opt+right*2 shift+left" sel c:mine v save "has:\`inlinmine code\`"
run "over the code's end and past it, typing X" "$W" "k:cmd+left opt+right*2 shift+opt+right*2" sel T:X save
run "over the code's end and past it, paste" "$W" "k:cmd+left opt+right*2 shift+opt+right*2" sel c:mine v save
DOC=code
run "link text: type X after link" "bold words" "k:cmd+left opt+right*4" T:X pic:linktyped save "has:X"
for r in 1 2 3; do run "link text: paste after link" "bold words" "k:cmd+left opt+right*4" c:mine v pic:link save "has:linkmine"; done
run "link text: paste after link, close at once" "bold words" "k:cmd+left opt+right*4" c:mine vq k:cmd+w "kept:mine" state
DOC=boats
echo "##### #333, $v"; L="k:cmd+left opt+right shift+opt+right"
for r in 1 2 3; do echo "round $r"
run "_line, Edit > Cut" "$F" "$L" sel menu:Cut "clipis: line" save "has:\nFirst.\n"
run "double-click a word" - "dbl:$F|Fi" sel k:cmd+c "clipis:First"
run "_line down to red_, into TextEdit" - "span:$F|First|red boat|red " sel k:cmd+c clip html textedit
done
run "_line, into TextEdit" "$F" "$L" k:cmd+c clip html textedit
run "First_, into TextEdit" "$F" "k:cmd+left shift+opt+right shift+right" k:cmd+c clip html textedit
run "_line down to red_, pasted after Last words" - "span:$F|First|red boat|red " k:cmd+c w:0.5 "click:Last words" "$E" v save
DOC=code run "_and_ between bold and a link" - "drag: and || and" sel k:cmd+c clip html
echo "##### #335, $v"
for r in 1 2 3; do echo "round $r"
SRC=1 run "Return over First" "$F" "k:cmd+left shift+opt+right" k:ret pic:return save "hasnt:First"
SRC=1 run "Return after First, nothing selected" "$F" "k:cmd+left opt+right" k:ret T:X save "has:First\nX"
SRC=1 run "cut First, paste it at the end" "$F" "k:cmd+left shift+opt+right cmd+x" w:0.5 save k:cmd+right v save "has:\n line.First\n"
DOC=lead; SRC=1 run "a line that starts with a space: paste at its end" "line one" "$E" c:mine v save "has: line onemine\n"
DOC=lead; SRC=1 run "a line that starts with a space: type at its end" "line one" "$E" T:X save "has: line oneX\n"
DOC=boats
done
SRC=1 run "Return over First, then type X" "$F" "k:cmd+left shift+opt+right" k:ret T:X save "hasnt:First"
run "normal view: Return over First" "$F" "k:cmd+left shift+opt+right" k:ret save "hasnt:First"
finish
