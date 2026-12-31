#!/usr/bin/env bash
# #502: dragging words. Usage: see502.sh VERSION
set -u; v="$1"; tag=502; . "$(dirname "$0")/steps.sh"; DOC=text; SRC2=1
F="First line."; W="k:cmd+left shift+opt+right"; L="Last words"; X=(k:cmd+right T:X w:1)
MID='Title.\n\nFirst line.\n\nMore below.\n\nLast words\n'; TEXT="$MID"
TOP='has:Tit First le.\n\nline.\n\nMore below.\n\nLast words'; LOW='has:Title.\n\nline.\n\nMo First re below.\n\nLast words'
KEPT='has:Title.\n\nFirst line.\n\nMo First re below.\n\nLast words'
UP="move:$F|Fi|Title.|Tit"; DOWN="move:$F|Fi|More below.|Mor"; S=("$W" selis:First)
SRC=1; echo "##### Source mode, the report"
for r in 1 2 3; do
run "into Title $r" "$F" "${S[@]}" "$UP" save full "$TOP"
run "into More below $r" "$F" "${S[@]}" "$DOWN" save full "$LOW"
run "into Title, after an edit $r" "$L" "${X[@]}" "click:$F" "${S[@]}" "$UP" save full "$TOP"
done
echo "##### Source mode, other ways to select it"
run "real Option and Shift presses" "$F" k:cmd+left optword selis:First "$DOWN" save full "$LOW"
run "double-click" "$L" "dbl:$F|Fi" sel "$DOWN" save full "$LOW"
run "double-click, after an Option key" "$L" k:opt+left "dbl:$F|Fi" sel "$DOWN" save full "$LOW"
run "shift and arrows" "$F" "k:cmd+left shift+right*5" selis:First "$DOWN" save full "$LOW"
echo "##### Source mode, Option during the drag"
run "Option held to the drop" "$F" "k:cmd+left shift+right*5" selis:First "$DOWN|opt" save full "$KEPT"
run "Option held to the drop, chosen with Option" "$F" "${S[@]}" "$DOWN|opt" save full "$KEPT"
run "Option let go before the drop" "$F" "k:cmd+left shift+right*5" selis:First "$DOWN|optup" save full "$LOW"
run "Command held" "$F" "k:cmd+left shift+right*5" selis:First "$DOWN|cmd" save full "$LOW"
echo "##### Source mode, undo"
run "undo" "$F" "${S[@]}" "$DOWN" w:1 k:cmd+z w:1 save same
run "undo after 5 s" "$F" "${S[@]}" "$DOWN" w:5 k:cmd+z w:1 save same
run "undo, redo" "$F" "${S[@]}" "$DOWN" w:1 k:cmd+z w:1 k:cmd+shift+z w:1 save full "$LOW"
run "after an edit, undo" "$L" "${X[@]}" "click:$F" "${S[@]}" "$UP" w:1 k:cmd+z w:1 save full 'has:Title.\n\nFirst line.\n\nMore below.\n\nLast wordsX'
run "Option copy, undo" "$F" "${S[@]}" "$DOWN|opt" w:1 k:cmd+z w:1 save same
run "twice, undo twice" "$F" "${S[@]}" "$DOWN" w:1 "click:$L" "$W" selis:Last "move:$L|La|Title.|Tit" w:1 save full k:cmd+z w:1 k:cmd+z w:1 save same
echo "##### Source mode, other places"
run "a letter" "$F" "k:cmd+left shift+right" selis:F "move:$F|F|More below.|Mor" save full 'has:Title.\n\nirst line.\n\nMoFre below.'
run "across two paragraphs" "$F" "k:cmd+left shift+down*2 shift+opt+right" sel "move:$F|Fi|Last words|Las" save full
TEXT='Title.\n\nOne two three four.\n\nLast words\n'
run "within its paragraph" "One two" "k:cmd+left opt+right right shift+opt+right" selis:two "move:One two three four.|One tw|One two three four.|One two three" save full 'has:One thre two e four.'
run "within its paragraph, undo" "One two" "k:cmd+left opt+right right shift+opt+right" selis:two "move:One two three four.|One tw|One two three four.|One two three" w:1 k:cmd+z w:1 save same
TEXT='# Head\n\nFirst line.\n\n- red boat\n- blue boat\n\n> Quoted words.\n\n```\nfold paper\n```\n\nLast words\n'
for to in 'Head|Hea' 'red boat|re' 'Quoted words.|Quo' 'fold paper|fo'; do run "into ${to%%|*}" "$F" "${S[@]}" "move:$F|Fi|$to" save full 'has:\n\nline.\n' "hasnt:First line"; done
run "a list word out" "blue boat" "k:cmd+left right*2 shift+opt+right" selis:blue "move:blue boat|bl|First line.|First" save full 'has:- boat\n' 'hasnt:blue boat'
TEXT='Title.\r\n\r\nFirst line.\r\n\r\nMore below.\r\n'; run "Windows line ends" "$F" "${S[@]}" "move:$F|Fi|More below.|Mor" save full hasnt:First\ line
TEXT="$MID"; echo "##### Source mode, two windows"
run "from another window" "$F" "${S[@]}" two "click:Boats sail." "k:cmd+left shift+right*5" "move:Boats sail.|Bo|More below.|Mor" w:1 "pic:two" save othersame "click:Title." save full 'has:Title.\n\nFirst line.\n\nMo Boats re below.' hasnt:sail
SRC2=; run "from another window's normal view" "$F" "${S[@]}" two "click:Boats sail." "k:cmd+left shift+right*5" "move:Boats sail.|Bo|More below.|Mor" w:1 save othersame "click:Title." save full 'has:Title.\n\nFirst line.\n\nMoBoatsre below.'
SRC2=1; OTHER='Boats **a_b** sail.\n\nOther end\n'
run "marks from another window" "$F" "${S[@]}" two "click:Boats" "k:cmd+left shift+cmd+right" "move:Boats|Bo|More below.|Mor" w:1 save othersame "click:Title." save full 'has:Title.\n\nFirst line.\n\nMo Boats **a_b** sail. re below.'
run "two paragraphs from another window" "$F" "${S[@]}" two "click:Boats" "k:cmd+left shift+down*2 shift+cmd+right" "move:Boats|Bo|More below.|Mor" w:1 save othersame "click:Title." save full 'has:Title.\n\nFirst line.\n\nMoBoats **a_b** sail.\n\nOther endre below.'
OTHER=; run "from another window, only a cursor here, then undo" "$L" two "click:Boats sail." "k:cmd+left shift+right*5" "move:Boats sail.|Bo|More below.|Mor" w:1 "click:Title." w:1 k:cmd+z w:1 save same
echo "##### Source mode, undo at once"
run "drag, undo at once" "$F" "${S[@]}" "moveq:$F|Fi|More below.|Mor" k:cmd+z w:2 save same
run "drag, undo and redo at once" "$F" "${S[@]}" "moveq:$F|Fi|More below.|Mor" k:cmd+z k:cmd+shift+z w:2 save full "$LOW"
run "after an edit, undo the drag at once" "$L" "${X[@]}" "click:$F" "${S[@]}" "moveq:$F|Fi|More below.|Mor" k:cmd+z w:2 save full 'has:Title.\n\nFirst line.\n\nMore below.\n\nLast wordsX'
run "after an edit, undo both at once" "$L" "${X[@]}" "click:$F" "${S[@]}" "moveq:$F|Fi|More below.|Mor" k:cmd+z k:cmd+z w:2 save same
run "typing, undo at once" "$L" k:cmd+right T:X w:2 T:Y k:cmd+z w:2 save full 'has:Last wordsX\n'
echo "##### normal view"; SRC=0
for r in 1 2 3; do run "into More below $r" "$F" "${S[@]}" "$DOWN" save full "hasnt:First line" has:First; done
run "into Title" "$F" "${S[@]}" "$UP" save full "hasnt:First line" has:First
run "after an edit" "$L" "${X[@]}" "click:$F" "${S[@]}" "$DOWN" save full "hasnt:First line" has:First
run "double-click" "$L" "dbl:$F|Fi" sel "$DOWN" save full "hasnt:First line" has:First
run "Option held" "$F" "k:cmd+left shift+right*5" selis:First "$DOWN|opt" save full "has:First line" 
run "undo" "$F" "${S[@]}" "$DOWN" w:1 k:cmd+z w:1 save same
run "from another window" "$F" "${S[@]}" two "click:Boats sail." "k:cmd+left shift+right*5" "move:Boats sail.|Bo|More below.|Mor" w:1 save othersame "click:Title." save full "has:First line." has:Boats 'hasnt:More below'
run "from another window, undo" "$L" "${X[@]}" "click:$F" "${S[@]}" two "click:Boats sail." "k:cmd+left shift+right*5" "move:Boats sail.|Bo|More below.|Mor" w:1 "click:Title." w:1 k:cmd+z w:1 save full 'has:Title.\n\nFirst line.\n\nMore below.\n\nLast wordsX'
OTHER='Boats **a_b** sail.\n\nOther end\n'
run "marks from another window's Source mode" "$F" "${S[@]}" two "click:Boats" "k:cmd+left shift+cmd+right" "move:Boats|Bo|More below.|Mor" w:1 save othersame "click:Title." save full 'has:Title.\n\nFirst line.\n\nMoBoats **a_b** sail.re below.'
SRC2=; run "marks from another window's normal view" "$F" "${S[@]}" two "click:Boats" "k:cmd+left shift+cmd+right" "move:Boats|Bo|More below.|Mor" w:1 save othersame "click:Title." save full 'has:Title.\n\nFirst line.\n\nMoBoats **a_b** sail.re below.'
SRC2=1
run "two paragraphs from another window" "$F" "${S[@]}" two "click:Boats" "k:cmd+left shift+down*2 shift+cmd+right" "move:Boats|Bo|More below.|Mor" w:1 save othersame "click:Title." save full 'has:First line.\n\nMo\n\nBoats **a_b** sail.\n\nOther end\n\nre below.'
OTHER=
TEXT='Title.\n\nFirst line.\n\n```\nsome code here\n```\n\nLast words\n'
run "onto a code block" "$F" "${S[@]}" "move:$F|Fi|some code here|some c" save full same
run "from another window onto a code block" "$F" "${S[@]}" two "click:Boats sail." "k:cmd+left shift+right*5" "move:Boats sail.|Bo|some code here|some c" w:1 save othersame "click:Title." save full same
TEXT='Title.\n\nOne two three four.\n\nLast words\n'
run "within its paragraph" "One two" "k:cmd+left opt+right right shift+opt+right" selis:two "move:One two three four.|One tw|One two three four.|One two three" save full 'hasnt:One two'
finish
