#!/usr/bin/env bash
# #515, what was left of it: typing and deleting beside a space in a cell, with real keys. Usage: see622.sh VERSION
v="$1"; here="$(cd "$(dirname "$0")" && pwd)"; . "$here/lib.sh"; ok=0; wrong=0; R="$T/results.txt"; : > "$R"
vis() { sed $'s/\xc2\xa0/⍽/g'; }
# CELL, keys pressed from the cell's start, and the cell the file should then hold. ⍽ is a non-breaking space.
edit() { local cell="$1" keys="$2" want="$3" got s=OK q; n=$((n+1)); f="$D/boats-$n.md"
  printf 'First\n\n| Boat | Colour |\n| --- | --- |\n| Swift | %s |\n\nLast words\n' "$(sed $'s/⍽/\xc2\xa0/g' <<<"$cell")" > "$f"; launch "$f"; [[ $n == 1 ]] && which_copy; sleep 0.8
  q="$("$T/ax" at "$(pid)" k "")" || { echo "  NO k [$cell]"; wrong=$((wrong+1)); return; }
  "$T/ax" click $q; sleep 0.4; key cmd+left; sleep 0.3; for k in $keys; do key "$k"; sleep 0.25; done; sleep 0.9
  key cmd+s; sleep 1.3; got="$(python3 "$here/cells.py" saved "$f" | vis)"
  [[ "$got" == "$want" ]] && ok=$((ok+1)) || { s=WRONG; wrong=$((wrong+1)); echo "[$cell] $keys: [$got], not [$want]" >> "$R"; screencapture -x "$P/$v-$n.png"; }
  echo "  $s  [$cell] $keys: [$got]"; }
echo "== typing"
for x in '$x$' '**x**' '*x*' '`x`' '[x](u)' '<u>x</u>'; do
  edit "k $x z" "right t:Q" "kQ $x z"
  edit "k $x z" "cmd+right left t:Q" "k $x Qz"
  edit "k $x z" "right t:QW" "kQW $x z"
done
edit 'k $$x$$ z' "right t:Q" 'kQ $$x$$ z'
edit 'k $x$' "right t:Q" 'kQ $x$'
echo "== deleting"
for x in '$x$' '**x**' '`x`' '[x](u)'; do
  edit "ka $x z" "right*2 del" "k $x z"
  edit "ka $x z" "right fdel" "k $x z"
  edit "k $x az" "cmd+right left del" "k $x z"
done
edit 'see kit cat' "right*7 del*3 t:a" 'see a cat'
edit 'k a b' "right*3 del t:Q" 'k Q b'
echo "== non-breaking spaces written on purpose"
edit 'k⍽ $x$' "right t:Q" 'kQ⍽ $x$'
edit 'k⍽$x$ z' "right t:Q" 'kQ⍽$x$ z'
edit '10⍽kg' "right*3 t:Q" '10⍽Qkg'
echo "== undo"
edit 'k $x$ z' "right t:Q cmd+z" 'k $x$ z'
stop; echo "TOTAL $v: $ok OK, $wrong not OK, $n cases"; cat "$R"; exit 0
