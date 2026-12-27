#!/usr/bin/env bash
# #314: pastes text with a space at either end into the installed app, and reads the saved file. Usage: paste.sh VERSION (from the 0.9.185 check)
set -u
v="$1"; . "$(dirname "$0")/lib.sh"; good=0; bad=0; undobad=0
doc() { cat > "$1" <<'M'
# Paper Boats

First line.

- red boat
- blue boat

| Boat  | Colour |
| --- | --- |
| Swift | Green  |

> Quoted words.

Some `inline code` here.

```
fold paper
```

Last words
M
}
save() { key cmd+s; sleep 1; }
show() { diff "$orig" "$f" | grep '^[<>]' | sed 's/ /·/g; s/^/        /' | sed 's/^        \([<>]\)·/        \1 /'; }
# try NAME WANTED CLICK KEYS... ; the clipboard is set by "clip" before, and WANTED uses \n for a line break.
clip() { C=("$@"); }
try() {
  local name="$1" want="$2" at="$3"; shift 3
  n=$((n + 1)); f="$D/paste-$n.md"; orig="$D/orig-$n.md"; doc "$orig"; cp "$orig" "$f"
  launch "$f"; [[ $n == 1 ]] && which_copy
  [[ "${SRC:-}" == 1 ]] && { key cmd+/; sleep 1.2; }
  echo "== $n $name"; click "$at" || return
  key "$@"
  [[ "${C[0]}" == keep ]] || hand clip "${C[@]}"; sleep 0.2
  local i; for i in $(seq 1 "${TIMES:-1}"); do case "${HOW:-key}" in key) key cmd+v;; plain) key cmd+shift+v;; menu) osascript -e 'tell application "System Events" to tell process "ouro-md" to click menu item "Paste" of menu "Edit" of menu bar item "Edit" of menu bar 1' >/dev/null;; esac; sleep 0.7; done
  [[ -n "${THEN:-}" ]] && { key "t:$THEN"; sleep 0.5; }
  save; show
  if python3 -c 'import sys; sys.exit(0 if sys.argv[1].replace("\\n", "\n") in open(sys.argv[2], encoding="utf-8").read() else 1)' "$want" "$f"; then echo "    KEPT"; good=$((good + 1)); else echo "    LOST, wanted: ${want// /·}"; bad=$((bad + 1)); fi
  [[ -n "${PIC:-}" ]] && { screencapture -x "$P/$v-paste-$PIC.png"; }
  if [[ -z "${THEN:-}" ]]; then
    for i in $(seq 1 "${TIMES:-1}"); do key cmd+z; done; sleep 0.5; save
    if cmp -s "$orig" "$f"; then echo "    undo: back as it was"; else echo "    UNDO DIFFERS:"; show; undobad=$((undobad + 1)); fi
  fi
}
A=(cmd+left opt+right)          # after "First"
B=(cmd+left opt+right right)    # before "line"
echo "##### plain text, $v"
clip plain " mine"
PIC=end try "space in front, end of a line" "First line. mine\n" "First line." cmd+right
try "space in front, middle of a line" "First mine line." "First line." "${A[@]}"
try "space in front, end of a list item" "- red boat mine\n" "red boat" cmd+right
try "space in front, end of a table cell" "| Swift mine |" "Swift" cmd+right
try "space in front, end of a heading" "# Paper Boats mine\n" "Paper Boats" cmd+right
try "space in front, end of a quote" "> Quoted words. mine\n" "Quoted words." cmd+right
try "space in front, end of the document" "Last words mine" "Last words" cmd+right
try "space in front, end of a code line" "fold paper mine\n" "fold paper" cmd+right
PIC=inline-code try "space in front, inside inline code" '`inline mine code`' "Some " cmd+left opt+right*2
try "space in front, over a selected word" "First mine." "First line." "${A[@]}" shift+opt+right
TIMES=3 try "space in front, three times" "First line. mine mine mine\n" "First line." cmd+right
HOW=menu try "space in front, Edit > Paste" "First line. mine\n" "First line." cmd+right
HOW=plain try "space in front, Paste as Plain Text" "First line. mine\n" "First line." cmd+right
clip plain "mine "
try "space at the end, start of a line" "mine First line." "First line." cmd+left
try "space at the end, middle of a line" "First mine line." "First line." "${B[@]}"
try "space at the end, start of a list item" "- mine red boat" "red boat" cmd+left
try "space at the end, start of a table cell" "| mine Swift |" "Swift" cmd+left
try "space at the end, middle of a heading" "# Paper mine Boats" "Paper Boats" cmd+left opt+right right
try "space at the end, start of a quote" "> mine Quoted words." "Quoted words." cmd+left
try "space at the end, start of a code line" "mine fold paper" "fold paper" cmd+left
try "space at the end, over a selected word" "mine line." "First line." cmd+left shift+opt+right shift+right
HOW=plain try "space at the end, Paste as Plain Text" "First mine line." "First line." "${B[@]}"
THEN=next PIC=then-type try "space at the end, end of a line, then typing on" "First line.mine next" "First line." cmd+right
THEN=next try "space at the end, on a new line, then typing on" "mine next" "First line." cmd+right ret
clip plain " mine "
PIC=inside-word try "space at both ends, inside a word" "Fi mine rst line." "First line." cmd+left right*2
clip plain " "; try "only a space, inside a word" "Fi rst line." "First line." cmd+left right*2
clip plain $'\tmine'; try "a tab in front" "mine" "First line." cmd+right
clip plain "  mine"; try "two spaces in front" "First line.  mine" "First line." cmd+right
clip plain "    mine"; try "four spaces in front (the maker says it is left alone)" "First line.    mine" "First line." cmd+right
clip plain " **mine** and *yours*"; try "Markdown with a space in front" "First line. **mine** and *yours*" "First line." cmd+right
clip plain " https://example.com/boats"; try "a web address with a space in front" "First line. https://example.com/boats" "First line." cmd+right
clip plain " ⛵ été"; try "an emoji and accents" "First line. ⛵ été" "First line." cmd+right
echo "##### several lines at once, $v"
clip plain $' one\n\ntwo '
try "two paragraphs, inside a word" "Fi one\n\ntwo rst line." "First line." cmd+left right*2
clip plain $' one\ntwo '
try "two lines, inside a word" "Fi one\ntwo rst line." "First line." cmd+left right*2
try "two lines, in code" "fold one\ntwo  paper" "fold paper" cmd+left opt+right
echo "##### formatted text, $v"
clip html "<meta charset='utf-8'><span style='color:#222;font-family:Georgia'> mine</span>" " mine"
PIC=formatted try "space in front, end of a line" "First line. mine\n" "First line." cmd+right
try "space in front, table cell" "| Swift mine |" "Swift" cmd+right
try "space in front, list item" "- red boat mine\n" "red boat" cmd+right
try "space in front, heading" "# Paper Boats mine\n" "Paper Boats" cmd+right
try "space in front, code" "fold paper mine\n" "fold paper" cmd+right
clip html "<meta charset='utf-8'><span>mine </span>" "mine "
try "space at the end, start of a line" "mine First line." "First line." cmd+left
clip html "<meta charset='utf-8'><span> mine </span>" " mine "
try "space at both ends, inside a word" "Fi mine rst line." "First line." cmd+left right*2
clip html "<meta charset='utf-8'><b> mine </b>" " mine "
try "bold, space at both ends, inside a word" "Fi **mine** rst line." "First line." cmd+left right*2
clip html "<meta charset='utf-8'><span class='Apple-converted-space'>&nbsp;</span><i>mine</i>" " mine"
try "Safari's kind of space, then italic" "First line. *mine*" "First line." cmd+right
clip html "<p> one</p><p>two </p>" $' one\n\ntwo '
try "two formatted paragraphs, inside a word" "Fi one\n\ntwo rst line." "First line." cmd+left right*2
echo "##### copied for real, $v"
printf 'red boat' > "$T/boat.txt"; textutil -convert rtf -output "$D/boat.rtf" "$T/boat.txt"; open -a TextEdit "$D/boat.rtf"; sleep 4
osascript -e 'tell application "TextEdit" to activate'; sleep 1; key cmd+right shift+opt+left shift+left cmd+c; sleep 0.5; hand clipget
clip keep; PIC=textedit try "copied from TextEdit: a space and a word" "First line. boat\n" "First line." cmd+right
try "copied inside Ouro MD: a space and a word, pasted at the line's end" "First line. line." "First line." cmd+left opt+right shift+cmd+right cmd+c cmd+right
echo "##### Source mode, $v"
clip plain " mine"
THEN=" and more" try "space in front, then typing on" "First line. mine and more" "First line." cmd+right
clip plain "    mine"; try "four spaces in front, inside a word" "Fi    minerst" "First line." cmd+left right*2
clip plain "mine "; TIMES=2 try "space at the end, twice, middle of a line" "First mine mine line." "First line." "${B[@]}"
clip plain " (see notes) "; try "brackets, both ends, middle" "First (see notes) line." "First line." cmd+left opt+right shift+right
clip plain " - mine"; try "a dash after the space" "First line. - mine" "First line." cmd+right
clip plain " # mine"; try "a hash after the space" "First line. # mine" "First line." cmd+right
SRC=1; clip plain " mine"
PIC=source try "space in front, end of a line" "First line. mine\n" "First line." cmd+right
try "space in front, middle" "First mine line." "First line." "${A[@]}"
clip plain "mine "; try "space at the end, start of a line" "mine First line." "First line." cmd+left
clip html "<meta charset='utf-8'><span> mine </span>" " mine "; try "formatted, both ends, inside a word" "Fi mine rst line." "First line." cmd+left right*2
clip plain $' one\n\ntwo '; try "several lines, inside a word" "Fi one\n\ntwo rst line." "First line." cmd+left right*2
stop; echo "TOTAL $v: $good kept, $bad lost, $undobad undo differs, of $n"; exit 0
