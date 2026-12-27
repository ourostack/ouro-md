#!/usr/bin/env bash
# #330: pasting into inline code, saving, closing and quitting.
set -u; v="$1"; tag=330; . "$(dirname "$0")/steps.sh"; I="k:cmd+left opt+right*2"; W="Some "; G="inlinemine code"
for r in 1 2; do echo "##### round $r, $v"
run "paste, save, wait 8 s, click away, save" "$W" "$I" c:mine v pic:pasted save "has:$G" w:8 "click:Last words" save "has:$G"
run "paste, wait 3 s, save, close, open again" "$W" "$I" c:mine v w:3 save k:cmd+w "kept:$G" reopen pic:reopened "pagehas:inlinemine"
run "paste, close at once" "$W" "$I" c:mine vq k:cmd+w "kept:$G" state
run "paste, quit at once" "$W" "$I" c:mine vq k:cmd+q "kept:$G" state
done
run "paste, quit 5 s later" "$W" "$I" c:mine v w:5 k:cmd+q "kept:$G" state
run "paste, save, quit, open again" "$W" "$I" c:mine v save k:cmd+q w:1 state reopen "pagehas:inlinemine"
run "Edit > Paste" "$W" "$I" c:mine menu:Paste save "has:$G"
run "Paste as Plain Text" "$W" "$I" c:mine pv save "has:$G"
run "formatted" "$W" "$I" "h:<b>mine</b>||mine" v save "has:mine"
run "formatted, copied from a web page's code" "$W" "$I" "h:<code>mine</code>||mine" v save "has:mine"
run "spaces at both ends" "$W" "$I" "c: mine " v save "has:inline mine  code"
run "space at the end, type next" "$W" "$I" "c:mine " v T:next save "has:inlinemine next code"
run "two lines" "$W" "$I" "c:one\ntwo" v save "has:one" "has:two"
run "two paragraphs" "$W" "$I" "c:one\n\ntwo" v save "has:one" "has:two"
run "a backtick" "$W" "$I" 'c:a`b' v save "has:a\`b"
run "stars and brackets" "$W" "$I" 'c:*a*[b](c)' v save "has:*a*[b](c)"
run "a web address" "$W" "$I" "c:https://example.com/a" v save "has:https://example.com/a"
run "over a selected word" "$W" "k:cmd+left opt+right*2 shift+opt+left" c:mine v save "has:\`mine code\`"
run "over part of the code and the words after it" "$W" "k:cmd+left opt+right*2 shift+opt+right*2" c:mine v save "has:mine" "hasnt:here"
run "at the start of the code" "$W" "k:cmd+left opt+right right*2" c:mine v save "has:mine"
run "at the end of the code" "$W" "k:cmd+left opt+right*3" c:mine v save "has:mine"
run "three times" "$W" "$I" c:mine v v v save "has:inlineminemine"
run "undo" "$W" "$I" c:mine v save k:cmd+z w:0.6 save same
run "undo, redo" "$W" "$I" c:mine v k:cmd+z w:0.6 k:shift+cmd+z w:0.6 save "has:$G"
run "then type" "$W" "$I" c:mine v T:X save "has:inlinemineX code"
run "then Delete" "$W" "$I" c:mine v k:del save "has:inlinemin code"
run "cut a word out of the code" "$W" "k:cmd+left opt+right*2 shift+opt+left cmd+x" w:0.5 save "hasnt:inline" "clipis:inline"
run "delete a word in the code, save, close" "$W" "k:cmd+left opt+right*2 shift+opt+left del" save k:cmd+w w:1 "hasnt:inline"
run "copied inside Ouro MD, pasted into the code" "First line." "k:cmd+left shift+opt+right cmd+c" w:0.5 "click:$W" "$I" v save "has:inlineFirst code"
SRC=1 run "in Source mode" "$W" "$I" c:mine v save "has:mine"
DOC=code
run "code in a heading" "Boats with" "k:cmd+left opt+right*3" c:mine v save "has:headmine code"
run "code in a list" "item " "k:cmd+left opt+right*2" c:mine v save "has:listmine code"
run "code in a table" "cell code" "k:cmd+left opt+right" c:mine v save "has:mine"
run "code on a line by itself" "only code" "k:cmd+left opt+right" c:mine v save "has:onlymine code"
run "bold" "bold words" "k:cmd+left opt+right" c:mine v save "has:mine"
run "link text" "link words" c:mine v save "has:mine"
run "italics" "slanted words" c:mine v save "has:mine"
finish
