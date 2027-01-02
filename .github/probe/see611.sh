#!/usr/bin/env bash
# #514 to #518 in a released app, with real keys, clicks, pastes, saves and exports. Usage: see611.sh VERSION
v="$1"; here="$(cd "$(dirname "$0")" && pwd)"; . "$here/lib.sh"; ok=0; wrong=0; R="$T/results.txt"; : > "$R"
vis() { sed $'s/\xc2\xa0/⍽/g'; }
verdict() { if [[ "$2" == "$3" ]]; then ok=$((ok+1)); echo "    OK     $1: [$3]"; else wrong=$((wrong+1)); echo "    WRONG  $1: got [$3], want [$2]"; echo "#$issue $name: $1: got [$3], want [$2]" >> "$R"; fi; }
saved() { key cmd+s; sleep 1.3; python3 "$here/cells.py" saved "$f" | vis; }
pic() { screencapture -x "$P/$v-$issue-$n-$1.png"; }
begin() { issue="$1"; name="$2"; n=$((n+1)); f="$D/boats-$n.md"; echo "== $n #$issue $name"
  if [[ -n "${3:-}" ]]; then printf 'First\n\n| Boat | Colour |\n| --- | --- |\n| Swift | %s |\n\nLast words\n' "$3" > "$f"; fi
  launch "$f"; [[ $n == 1 ]] && which_copy; }
elsewhere() { click First; key cmd+right "t:${1:-x}"; sleep 0.6; }
before() { local q; q="$("$T/ax" at "$(pid)" "$1" "$2")" || { echo "    COULD NOT FIND $1"; "$T/ax" page "$(pid)"; return; }; "$T/ax" click $q; sleep 0.5; } # puts the caret after $2 in the text $1
export_() { # FORMAT EXTENSION : File > Export > FORMAT…, Return in the save panel; prints where the file went
  osascript -e "tell application \"System Events\" to tell process \"ouro-md\" to click menu item \"$1…\" of menu \"Export\" of menu item \"Export\" of menu \"File\" of menu bar item \"File\" of menu bar 1" >/dev/null 2>&1 || echo "COULD NOT USE THE MENU" >&2
  sleep 2.5; pic "panel-$2"; key ret; local i out; for i in $(seq 1 12); do sleep 1; out="$(find "$D" "$HOME/Documents" "$HOME/Desktop" "$HOME/Downloads" -name "boats-$n.$2" 2>/dev/null | head -1)"; [[ -n "$out" ]] && { sleep 1; echo "$out"; return; }; [[ $2 == pdf && $i == 6 ]] && key ret; done; pic "no-$2"; echo "/nothing"; }
exported() { local out; out="$(export_ HTML html)"; [[ -f "$out" ]] || { echo "NO EXPORT"; return; }; python3 "$here/cells.py" html "$out" | tail -1 | vis; cp "$out" "$P/$v-$issue-$n.html"; }

for c in 'k <b>y</b>' 'k <i>y</i> z' 'H <sub>2</sub> O' 'k **y** z' 'k `y` z'; do
  begin 514 "typing elsewhere, cell $c" "$c"; elsewhere; verdict "saved" "$c" "$(saved)"; grep -q '^Firstx$' "$f"; verdict "the letter was typed" 0 $?
  begin 514 "typing in the cell, cell $c" "$c"; before "${c:0:1}" ""; key t:Q; sleep 0.6; verdict "saved" "Q$c" "$(saved)"; pic after
done
for c in 'k $x$ z' 'k $x$' 'k $$x$$ z' '$y$ k $x$ z'; do
  begin 515 "typing right before the formula, cell $c" "$c"; sleep 1
  case "$c" in '$y$'*) before "k" " "; w='$y$ k Q$x$ z';; *) before k ""; w="${c/k /k Q}";; esac
  key right*2; key t:Q; sleep 0.8; verdict "saved" "$w" "$(saved)"; pic after
done
while IFS='~' read -r c html; do
  begin 516 "formatting against a bar, cell $c" "$c"; pic opened; "$T/ax" page "$(pid)"
  verdict "exported" "$html" "$(exported)"; elsewhere; verdict "saved after typing elsewhere" "$c" "$(saved)"; pic saved
done <<'C'
_b_\| c~<em>b</em>| c
*b*\| c~<em>b</em>| c
\|**"b"**~|<strong>"b"</strong>
a \|**b**\| c~a |<strong>b</strong>| c
C
begin 516 "for comparison: _b_ with no bar" 'k _b_ c'; elsewhere; echo "    saved as [$(saved)]"

issue=517; n=$((n+1)); f="$D/boats-$n.md"; n=$((n-1))
python3 - "$f" "$T/want.txt" <<'Y'
import sys
signs = r'''!"#$%&'()*+,-./:;<=>?@[\]^_`{|}~'''
open(sys.argv[1], "w").write("First\n\n| Sign | Words |\n| --- | --- |\n" + "".join(f"| {i} | a \\{s} b |\n" for i, s in enumerate(signs, 1)) + "| 33 | see \\\\ x |\n")
open(sys.argv[2], "w").write("".join(f"a {s} b\n" for s in signs) + "see \\ x\n")
Y
begin 517 "every escaped character, exported and printed"; pic page; "$T/ax" page "$(pid)"
out="$(export_ HTML html)"; python3 "$here/cells.py" html "$out" | vis > "$T/got.txt"; cp "$out" "$P/$v-517.html"; diff "$T/want.txt" "$T/got.txt" | sed 's/^/        /'
verdict "exported cells that match, of 33" 33 "$(paste -d'\001' "$T/want.txt" "$T/got.txt" | awk -F'\001' '$1==$2' | wc -l | tr -d ' ')"
out="$(export_ PDF pdf)"; "$T/pdftext" "$out" | vis > "$T/pdf.txt"; cp "$out" "$P/$v-517.pdf"; cp "$T/pdf.txt" "$P/$v-517-pdf.txt"
verdict "cells in the PDF that match, of 33" 33 "$(python3 -c 'import sys; w=open(sys.argv[1]).read().splitlines(); t=open(sys.argv[2]).read(); miss=[x for x in w if x not in t]; print(len(w)-len(miss), *miss, sep=" / " if miss else "")' "$T/want.txt" "$T/pdf.txt")"
launch "$f"; osascript -e 'tell application "System Events" to tell process "ouro-md" to click menu item "Print…" of menu "File" of menu bar item "File" of menu bar 1' >/dev/null; sleep 7; pic print-preview; key esc; sleep 1

while IFS='~' read -r c text what want; do
  begin 518 "$what, after the backslash in $c" "$c"; hand clip plain "$(printf '%b' "$text")"; before 'C:\' 'C:'; key right; key cmd+v; sleep 1; pic pasted
  key t:w; sleep 1; first="$(saved)"; echo "    file says [$first]"; pic typed; launch "$f"; pic reopened
  verdict "exported after reopening" "$want" "$(exported)"; elsewhere; verdict "the cell after another edit and save" "$first" "$(saved)"; launch "$f"; "$T/ax" page "$(pid)"
done <<'C'
C:\~ | q\nr~a space, a bar and two lines~C:\ | q<br>rw
C:\~| q~a bar and a word on one line~C:\| qw
`C:\`~| q\nr~a bar and two lines, inside code~<code>C:\| q rw</code>
C:\~ | q~a space, a bar and a word~C:\ | qw
C
stop; echo "TOTAL $v: $ok OK, $wrong WRONG, $n cases"; cat "$R"; exit 0
