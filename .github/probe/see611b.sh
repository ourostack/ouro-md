#!/usr/bin/env bash
# Second round. #515 with the caret put at every spot around the formula; #517 as a PDF and in Print; #516 with typing in the cell. Usage: see611b.sh VERSION
v="$1"; here="$(cd "$(dirname "$0")" && pwd)"; . "$here/lib.sh"; ok=0; wrong=0; R="$T/results.txt"; : > "$R"
vis() { sed $'s/\xc2\xa0/⍽/g'; }
pic() { screencapture -x "$P/$v-$issue-$n-$1.png"; }
saved() { key cmd+s; sleep 1.3; python3 "$here/cells.py" saved "$f" | vis; }
begin() { issue="$1"; n=$((n+1)); f="$D/boats-$n.md"; printf 'First\n\n| Boat | Colour |\n| --- | --- |\n| Swift | %s |\n\nLast words\n' "$2" > "$f"; launch "$f"; [[ $n == 1 ]] && which_copy; }
# The typed Q is the only change: without it the row must be what it was.
judge() { local got="$1" cell="$2" how="$3" s=OK; [[ "$got" == *Q* ]] || s=NO-Q; [[ "${got/Q/}" == "$cell" ]] || s=WRONG
  [[ $s == OK ]] && ok=$((ok+1)) || { wrong=$((wrong+1)); echo "#$issue [$cell] $how: $s [$got]" >> "$R"; }; echo "  $s  [$cell] $how: [$got]"; }
spot() { "$T/ax" at "$(pid)" k ""; }
at515() { local cell="$1" how="$2" q; begin 515 "$cell"; sleep 0.8; q="$(spot)" || { echo "  NO k in the page"; return; }; set -- $q
  case "$how" in
    click*) "$T/ax" click "$(python3 -c "print($1+${how#click})")" "$2" ;;
    left*) "$T/ax" click "$1" "$2"; sleep 0.4; key cmd+right; sleep 0.3; key "left*${how#left}" ;;
    right*) "$T/ax" click "$1" "$2"; sleep 0.4; key "right*${how#right}" ;;
  esac
  sleep 0.5; key t:Q; sleep 0.9; local got; got="$(saved)"; judge "$got" "$cell" "$how"; [[ "${got/Q/}" == "$cell" ]] || pic "$how"; }
echo "== #515"
for cell in 'k $x$ z' 'k $$x$$ z'; do
  for how in click8 click10 click12 click14 click16 click18 left1 left2 left3 left4 left5 left6 left7 right1 right2 right3; do at515 "$cell" "$how"; done
done
for how in click10 click12 click14 click16 left1 left2 left3 left4 left5; do at515 'k $x$' "$how"; done

if [[ "$v" != 0.9.219 ]]; then
  echo "== #516, typing in the cell"
  for cell in '_b_\| c' '\|**"b"** c' 'a \|**b**\| c' 'k _b_ c'; do
    begin 516 "$cell"; case "$cell" in k*) t=k;; a*) t=a;; *) t=c;; esac
    if q="$("$T/ax" at "$(pid)" "$t" "")"; then "$T/ax" click $q; else echo "  NO $t"; fi
    [[ $t == c ]] && key cmd+right; sleep 0.4; key t:Q; sleep 0.9; judge "$(saved)" "$cell" "typing in the cell"; pic typed
  done

  echo "== #517, PDF and Print"; issue=517; n=$((n+1)); f="$D/boats-$n.md"
  python3 - "$f" "$T/want.txt" <<'Y'
import sys
signs = r'''!"#$%&'()*+,-./:;<=>?@[\]^_`{|}~'''
open(sys.argv[1], "w").write("First\n\n| Sign | Words |\n| --- | --- |\n" + "".join(f"| {i} | a \\{s} b |\n" for i, s in enumerate(signs, 1)) + "| 33 | see \\\\ x |\n")
open(sys.argv[2], "w").write("".join(f"a {s} b\n" for s in signs) + "see \\ x\n")
Y
  menu() { osascript -e "tell application \"System Events\" to tell process \"ouro-md\" to click $1" >/dev/null || echo "  COULD NOT USE THE MENU"; }
  launch "$f"; menu 'menu item "PDF…" of menu "Export" of menu item "Export" of menu "File" of menu bar item "File" of menu bar 1'
  sleep 2.5; key ret; sleep 8; pic pdf-options; "$T/ax" press "$(pid)" "Export PDF"; sleep 6; out="$HOME/Documents/boats-$n.pdf"
  [[ -f "$out" ]] || { "$T/ax" click 943 678; sleep 6; }
  pic pdf-after; [[ -f "$out" ]] || out="$(find "$D" "$HOME/Desktop" "$HOME/Downloads" -name "boats-$n.pdf" | head -1)"
  if [[ -f "$out" ]]; then cp "$out" "$P/$v-517.pdf"; "$T/pdftext" "$out" | vis > "$P/$v-517-pdf.txt"
    python3 -c 'import sys; w=open(sys.argv[1]).read().splitlines(); t=open(sys.argv[2]).read(); miss=[x for x in w if x not in t]; print("  PDF:", len(w)-len(miss), "of", len(w), "cells right; not found:", miss)' "$T/want.txt" "$P/$v-517-pdf.txt"
  else echo "  NO PDF"; fi
  launch "$f"; menu 'menu item "Print…" of menu "File" of menu bar item "File" of menu bar 1'; sleep 8; pic print-1
  for i in 2 3; do "$T/ax" press "$(pid)" Next; sleep 1.5; pic print-$i; done
  "$T/ax" press "$(pid)" "Continue to Print"; sleep 5; pic print-system; key esc
fi
stop; echo "TOTAL $v: $ok OK, $wrong not OK, $n cases"; cat "$R"; exit 0
