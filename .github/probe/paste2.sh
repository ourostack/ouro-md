#!/usr/bin/env bash
# #314: pastes text with a space at either end into the installed app, and reads the saved file. Usage: paste.sh VERSION
set -u
v="$1"; . "$(dirname "$0")/lib.sh"; DOC="";good=0; bad=0; undobad=0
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
show() { diff "$orig" "$f" | grep '^[<>]' | sed $'s/\xc2\xa0/⍽/g' | sed 's/ /·/g; s/^/        /' | sed 's/^        \([<>]\)·/        \1 /'; }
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

# press: like try, with the words typed or pasted by the steps given. do_ NAME CLICK STEP... where a step is "k:TOKENS", "v" (Command-V), "w:SECONDS", "save", "click:TEXT" or "clip".
do_() {
  local name="$1" at="$2" st; shift 2; n=$((n + 1)); f="$D/two-$n.md"; orig="$D/two-orig-$n.md"; doc "$orig"; cp "$orig" "$f"; launch "$f"; [[ $n == 1 ]] && which_copy
  echo "== $n $name"; [[ "${SRC:-}" == 1 ]] && { key cmd+/; sleep 1.2; }
  click "$at" || return
  for st in "$@"; do case "$st" in
    k:*) key ${st#k:};; T:*) key "t:${st#T:}";; v) key cmd+v; sleep 0.8;; pv) key cmd+shift+v; sleep 0.8;; w:*) sleep "${st#w:}";; clip) hand clipget;; click:*) click "${st#click:}";;
    save) save; echo "    file:"; show; "$T/ax" page "$(pid)" | grep -oE "${LOOK:-First[^/]*/}" | head -1 | sed $'s/\xc2\xa0/⍽/g; s/^/        page: /';; esac; done
  [[ -n "${PIC:-}" ]] && screencapture -x "$P/$v-two-$PIC.png"
}
MID="k:cmd+left opt+right right"; END="k:cmd+right"; IN="k:cmd+left right*2"
press() { "$T/ax" press "$(pid)" "$1"; }
state() { local p; p="$(pid)"; [[ -z "$p" ]] && { echo "      the app has closed"; return; }; echo "      windows: $("$T/ax" windows "$p" 2>&1 | grep -oE "window \\[.*\\]|Do you want to save[^\"]*|You have unsaved[^\"]*|\\bEdited\\b" | sort -u | tr '\n' ';')"; }
CODE="k:cmd+left opt+right*2"
# round 5: is the text really selected in Source mode? A picture before copying, typing over it, the mouse, the menu, and TextEdit beside it.
SX1=29; SX2=100; SY=194   # "First line." in the left half, in a 1024x768 window
shot() { screencapture -x "$P/$v-sel-$1-$i.png"; }
src() { n=$((n + 1)); f="$D/sel-$n.md"; orig="$D/sel-orig-$n.md"; doc "$orig"; cp "$orig" "$f"; launch "$f"; [[ $n == 1 ]] && which_copy; key cmd+/; sleep 1.5; hand clip plain none; echo "== $n Source mode, $1"; }
got() { sleep 0.6; hand clipget | tail -n +2 | sed 's/ /·/g; s/^/    clipboard: /'; }
menu() { osascript -e "tell application \"System Events\" to tell process \"ouro-md\" to click menu item \"$1\" of menu \"Edit\" of menu bar item \"Edit\" of menu bar 1" >/dev/null; }
for i in 1 2; do echo "##### round $i, $v"
src "keys: select First, copy"; click "First line."; key cmd+left shift+opt+right; sleep 0.4; shot keys; key cmd+c; got; shot keys-after
src "keys: select First, type X over it"; click "First line."; key cmd+left shift+opt+right; sleep 0.3; key t:X; sleep 0.6; save; show; shot typed
src "drag over the line, copy"; hand drag $SX1 $SY $SX2 $SY 200; sleep 0.4; shot drag; key cmd+c; got; shot drag-after
src "drag over the line, Edit > Copy"; hand drag $SX1 $SY $SX2 $SY 200; sleep 0.4; menu Copy; got
src "drag over the line, type X over it"; hand drag $SX1 $SY $SX2 $SY 200; sleep 0.3; key t:X; sleep 0.6; save; show
src "drag over the line, cut"; hand drag $SX1 $SY $SX2 $SY 200; sleep 0.3; key cmd+x; got; save; show; shot cut
src "double-click a word, copy"; hand dbl 45 $SY; sleep 0.4; shot dbl; key cmd+c; got
src "drag from the first line into the list, copy"; hand drag 60 $SY 80 245 200; sleep 0.4; shot across; key cmd+c; got
src "select all, copy"; click "First line."; key cmd+a; sleep 0.4; key cmd+c; got
src "drag, copy, then paste at the end of the document"; hand drag $SX1 $SY $SX2 $SY 200; sleep 0.3; key cmd+c; sleep 0.5; click "Last words"; key cmd+right cmd+v; sleep 0.8; save; show
hand clip plain none; do_ "normal view, copy a space and a word, paste at the end" "First line." "k:cmd+left opt+right shift+opt+right cmd+c" w:0.5 "k:cmd+right cmd+v" w:0.8 save
hand clip plain none; do_ "normal view, copy First and its space" "First line." "k:cmd+left shift+opt+right shift+right cmd+c" w:0.5; got
stop; printf 'First line.\n' > "$D/note-$i.txt"; open -a TextEdit "$D/note-$i.txt"; sleep 3; hand clip plain none; echo "== TextEdit, copy a space and a word"; key cmd+up opt+right shift+opt+right cmd+c; got; shot textedit; pkill -9 -x TextEdit; sleep 1
done
stop; exit 0
