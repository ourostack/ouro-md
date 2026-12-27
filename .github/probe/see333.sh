#!/usr/bin/env bash
# #333: copying and cutting in the normal view.
set -u; v="$1"; tag=333; . "$(dirname "$0")/steps.sh"; F="First line."; L="k:cmd+left opt+right shift+opt+right"; FS="k:cmd+left shift+opt+right shift+right"
for r in 1 2; do echo "##### round $r, $v"
run "_line, Command-C" "$F" "$L" "selis: line" pic:selected k:cmd+c "clipis: line" html
run "First_, Command-C" "$F" "$FS" "selis:First " k:cmd+c "clipis:First " html
run "_line, Command-X" "$F" "$L" k:cmd+x "clipis: line" save "has:\nFirst.\n" k:cmd+z w:0.6 save same
run "_line, Edit > Copy" "$F" "$L" menu:Copy "clipis: line" html
run "_line, Edit > Cut" "$F" "$L" menu:Cut "clipis: line" save "has:\nFirst.\n"
run "_line, dragged with the mouse" - "drag:$F|First|First line" sel k:cmd+c "clipis: line"
run "First_, dragged with the mouse" - "drag:$F||First " sel k:cmd+c "clipis:First "
done
run "_line, dragged backwards, Command-X" - "drag:$F|First line|First" sel k:cmd+x "clipis: line"
run "First_, click and Shift-click, Edit > Copy" "$F" k:cmd+left "shiftclick:$F|First " sel menu:Copy "clipis:First "
run "double-click a word" - "dbl:$F|Fi" "selis:First" k:cmd+c "clipis:First"
run "copy _line, paste at the line's end" "$F" "$L" k:cmd+c w:0.5 k:cmd+right v save "has:First line. line\n"
run "copy First_, paste before the last words" "$F" "$FS" k:cmd+c w:0.5 "click:Last words" k:cmd+left v save "has:First Last words"
run "cut First_, paste before Quoted" "$F" "$FS" k:cmd+x w:0.5 "click:Quoted" k:cmd+left v save "has:> First Quoted words." "has:\nline.\n"
run "only a space" "$F" "k:cmd+left opt+right shift+right" k:cmd+c "clipis: "
run "no space selected" "$F" "k:cmd+left shift+opt+right" k:cmd+c "clipis:First"
run "the whole line" "$F" "k:cmd+left shift+cmd+right" k:cmd+c "clipis:First line."
run "_boat in a list" "red boat" "$L" k:cmd+c "clipis: boat" html
run "red_ in a list, Command-X" "red boat" "$FS" k:cmd+x "clipis:red " save "has:- boat"
run "_Boats in a heading" "Paper Boats" "$L" k:cmd+c "clipis: Boats"
run "Quoted_ in a quote" "Quoted" "$FS" k:cmd+c "clipis:Quoted "
run "_paper in a code block" "fold paper" "$L" k:cmd+c "clipis: paper"
run "_code in inline code" "Some " "k:cmd+left opt+right*2 shift+opt+right" sel k:cmd+c clip
run "Some_ before inline code" "Some " "$FS" sel k:cmd+c "clipis:Some "
echo "##### more than one line, $v"
run "_line down to red_, by keys" "$F" "k:cmd+left opt+right shift+down shift+down" sel k:cmd+c clip html
run "_line down to red_, by mouse" - "span:$F|First|red boat|red " sel k:cmd+c clip html pic:lines
run "_line down to red_, Edit > Copy" - "span:$F|First|red boat|red " sel menu:Copy clip
run "_line down to red_, Command-X" - "span:$F|First|red boat|red " sel k:cmd+x clip save k:cmd+z w:0.6 save same
run "_boat to blue_, two list items" - "span:red boat|red|blue boat|blue " sel k:cmd+c clip html
run "Select All" "$F" k:cmd+a k:cmd+c clip
DOC=code
run "bold_ in bold" "bold words" "k:cmd+left" "k:shift+opt+right shift+right" sel k:cmd+c clip html
run "_and_ between bold and a link" - "drag: and || and " sel k:cmd+c clip html
finish
