#!/usr/bin/env bash
# #335: copying, cutting, deleting, typing and pasting over a selection in Source mode.
set -u; v="$1"; tag=335; . "$(dirname "$0")/steps.sh"; SRC=1; F="First line."; W="k:cmd+left shift+opt+right"; D_="drag:$F||First line."
for r in 1 2 3; do echo "##### round $r, $v"
run "word by keys, Command-C" "$F" "$W" pic:selected k:cmd+c "clipis:First" pic:after "selis:First"
run "line dragged, Command-C" - "$D_" k:cmd+c "clipis:First line." 
run "word double-clicked, Command-C" - "dbl:$F|Fi" k:cmd+c "clipis:First"
run "word, Command-X" "$F" "$W" k:cmd+x "clipis:First" save "has:\n line.\n" k:cmd+z w:0.6 save same
run "word, type X" "$F" "$W" T:X pic:typed save "has:\nX line.\n"
run "word, Delete" "$F" "$W" k:del save "has:\n line.\n" k:cmd+z w:0.6 save same
run "word, paste over it" "$F" "$W" c:mine v save "has:\nmine line.\n" k:cmd+z w:0.6 save same
done
run "line dragged, Command-X" - "$D_" k:cmd+x "clipis:First line." save "hasnt:First"
run "line dragged, type X" - "$D_" T:X save "has:\nX\n" "hasnt:First"
run "line dragged, Delete" - "$D_" k:del save "hasnt:First"
run "line dragged, paste" - "$D_" c:mine v save "has:\nmine\n"
run "double-click, type X" - "dbl:$F|Fi" T:X save "has:\nX line.\n"
run "triple-click, Command-C" - "triple:$F|Fi" sel k:cmd+c clip
run "triple-click, type X" - "triple:$F|Fi" T:X save "has:X" "hasnt:First"
run "word, forward delete" "$F" "$W" k:fdel save "has:\n line.\n"
run "word, Return" "$F" "$W" k:ret save "hasnt:First" "has:line."
run "word, type a longer word" "$F" "$W" T:Second save "has:\nSecond line.\n"
run "word, formatted paste over it" "$F" "$W" "h:<b>mine</b>||mine" v save "has:mine" "hasnt:First"
run "Edit > Copy" "$F" "$W" menu:Copy "clipis:First"
run "Edit > Cut" "$F" "$W" menu:Cut "clipis:First" save "has:\n line.\n"
run "Edit > Paste over it" "$F" "$W" c:mine menu:Paste save "has:\nmine line.\n"
run "wait 5 s with it selected, Command-C" "$F" "$W" w:5 k:cmd+c "clipis:First"
run "Command-C twice, then type X" "$F" "$W" k:cmd+c w:0.4 k:cmd+c "clipis:First" T:X save "has:\nX line.\n"
run "after typing: select, Command-X" "$F" k:cmd+right T:Z w:1 "$W" k:cmd+x "clipis:First" save "has:\n line.Z\n"
run "after typing: select, type X" "$F" k:cmd+right T:Z w:3 "$W" T:X save "has:\nX line.Z\n"
run "cut the word, paste it at the end" "$F" "$W" k:cmd+x w:0.5 k:cmd+right v save "has:\n line.First\n"
run "copy the line, paste it after Last words" - "$D_" k:cmd+c w:0.5 "click:Last words" k:cmd+right v save "has:Last wordsFirst line."
run "_line with its space, Command-C" "$F" "k:cmd+left opt+right shift+opt+right" k:cmd+c "clipis: line"
run "_line with its space, Command-X" "$F" "k:cmd+left opt+right shift+opt+right" k:cmd+x "clipis: line" save "has:\nFirst.\n"
run "a word in the list, Command-X" "red boat" "k:cmd+right shift+opt+left" k:cmd+x "clipis:boat" save "has:- red \n"
run "a word in the heading, type X" "Paper Boats" "k:cmd+right shift+opt+left" T:X save "has:# Paper X\n"
run "one letter with Shift-Right, Command-X" "$F" "k:cmd+left shift+right" k:cmd+x "clipis:F" save "has:\nirst line.\n"
echo "##### more than one line, $v"
SP="span:$F|First|red boat|- red"
run "into the list, Command-C" - "$SP" sel k:cmd+c clip
run "into the list, Command-X" - "$SP" sel k:cmd+x clip save "hasnt:First line." k:cmd+z w:0.6 save same
run "into the list, type X" - "$SP" T:X save "has:X" "hasnt:First line."
run "into the list, Delete" - "$SP" k:del save "hasnt:First line."
run "into the list, paste" - "$SP" c:mine v save "has:mine" "hasnt:First line."
run "Select All, Command-C" "$F" k:cmd+a k:cmd+c clip
run "Select All, Command-X" "$F" k:cmd+a k:cmd+x clip save "hasnt:First" "hasnt:Last" k:cmd+z w:0.8 save same
run "Select All, type X" "$F" k:cmd+a T:X save "has:X" "hasnt:First" "hasnt:Last"
finish
