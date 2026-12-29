#!/usr/bin/env bash
# #388, real keys and double-clicks. Usage: see388.sh VERSION
set -u; v="$1"; tag=388; . "$(dirname "$0")/steps.sh"
doc_loud() { printf 'Some **loud words** here.\n\nLast words\n'; }
doc_soft() { printf 'Some *loud words* here.\n\nLast words\n'; }
doc_gone() { printf 'Some ~~loud words~~ here.\n\nLast words\n'; }
doc_under() { printf 'Some __loud words__ here.\n\nLast words\n'; }
doc_code() { printf 'Some ``loud words`` here.\n\nLast words\n'; }
doc_both() { printf 'Some ***loud words*** here.\n\nLast words\n'; }
doc_one() { printf 'Some **loud** here.\n\nLast words\n'; }
doc_quote() { printf '> Some ~~loud words~~ here.\n\n- one **loud words** two\n\nLast words\n'; }
L="loud words"; E="k:cmd+right"
one() { # DOC MARK-A-WORD-KEEPS WHOLE-PHRASE
  export DOC="$1"; local w="$2" whole="$3" c x after
  for c in c x; do
    x=Copy; after=w:0; if [[ $c == x ]]; then x=Cut; after=save; fi
    run "$DOC, $x, double-click loud" - "dbl:$L|lo" want:loud k:cmd+$c "clipis:${w}loud$w" $after
    run "$DOC, $x, double-click words" - "dbl:$L|loud wo" want:words k:cmd+$c "clipis:${w}words$w" $after
    run "$DOC, $x, cursor there, double-click loud" "$L" w:1 "dbl:$L|lo" want:loud k:cmd+$c "clipis:${w}loud$w" $after
    run "$DOC, $x, forwards, loud" "$L" "k:cmd+left opt+right right shift+opt+right" sel k:cmd+$c clip $after
    run "$DOC, $x, backwards, words" "$L" "k:cmd+right opt+left left*2 shift+opt+left" sel k:cmd+$c clip $after
    run "$DOC, $x, backwards, words, one key less" "$L" "k:cmd+right opt+left left shift+opt+left" sel k:cmd+$c clip $after
    run "$DOC, $x, forwards, phrase" "$L" "k:cmd+left opt+right right shift+opt+right*2" sel k:cmd+$c "clipis:$whole" $after
    run "$DOC, $x, backwards, phrase" "$L" "k:cmd+right opt+left left shift+opt+left*2" sel k:cmd+$c clip $after
    run "$DOC, $x, backwards, phrase, one key more" "$L" "k:cmd+right opt+left left*2 shift+opt+left*2" sel k:cmd+$c clip $after
    run "$DOC, $x, letter by letter" "$L" "k:cmd+left opt+right right shift+right*10" sel k:cmd+$c clip $after
    run "$DOC, $x, by mouse backwards" - "drag:$L|$L|" sel k:cmd+$c clip $after
  done
}
for r in 1 2 3; do
DOC=gone run "as reported, struck, double-click $r" - "dbl:$L|lo" want:loud k:cmd+c "clipis:~~loud~~"
DOC=loud run "as reported, bold, double-click $r" - "dbl:$L|lo" want:loud k:cmd+c "clipis:loud"
DOC=gone run "as reported, struck, backwards $r" "$L" "k:cmd+right opt+left left*2 shift+opt+left*2" sel k:cmd+c clip "click:Last words" "$E" v save
done
one gone '~~' "~~$L~~"; one loud '' "**$L**"; one soft '' "*$L*"; one under '' "__${L}__"
DOC=code run "code, double-click loud" - "dbl:$L|lo" want:loud k:cmd+c clipis:loud
DOC=code run "code, phrase" "$L" "k:cmd+left opt+right right shift+opt+right*2" sel k:cmd+c clip
DOC=both run "bold italic, double-click loud" - "dbl:$L|lo" want:loud k:cmd+c clipis:loud
DOC=both run "bold italic, phrase" "$L" "k:cmd+left opt+right right shift+opt+right*2" sel k:cmd+c "clipis:***$L***"
DOC=one run "one bold word, double-click" - "dbl:loud|lo" want:loud k:cmd+c "clipis:**loud**"
DOC=quote run "everything" "Last words" k:cmd+a k:cmd+c clipshow
DOC=gone run "triple-click" - "triple:$L|lo" sel k:cmd+c clip
DOC=gone run "Edit > Copy" - "dbl:$L|lo" want:loud menu:Copy "clipis:~~loud~~"
DOC=gone run "paste it back" - "dbl:$L|lo" k:cmd+c "click:Last words" "$E" v save "has:Last words~~loud~~"
DOC=gone run "into TextEdit" - "dbl:$L|lo" k:cmd+c textedit
finish
