# The steps every script here is written in. Needs $v. A case is: run NAME CLICK_TEXT STEP...
. "$(dirname "$0")/lib.sh"; ok=0; wrong=0; R="$T/results-$tag.txt"; : > "$R"
doc_boats() { cat <<'M'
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
doc_lead() { printf ' line one\n\nLast words\n'; }
doc_code() { cat <<'M'
# Boats with `head code` inside

- item `list code` here

| Boat | Colour |
| --- | --- |
| `cell code` | Green |

**bold words** and [link words](https://example.com) and *slanted words* here.

`only code`

Last words
M
}
vis() { sed $'s/\xc2\xa0/⍽/g; s/ /·/g'; }
save() { key cmd+s; sleep 1; }
show() { diff "$orig" "$f" | grep '^[<>]' | vis | sed 's/^/        /'; }
menu() { osascript -e "tell application \"System Events\" to tell process \"ouro-md\" to click menu item \"$1\" of menu \"Edit\" of menu bar item \"Edit\" of menu bar 1" >/dev/null; }
verdict() { # OK? WHAT
  if [[ $1 == 0 ]]; then ok=$((ok + 1)); echo "    OK     $2"; else wrong=$((wrong + 1)); echo "    WRONG  $2"; fi
  printf '%s\t%s\t%s\n' "$([[ $1 == 0 ]] && echo OK || echo WRONG)" "$name" "$2" >> "$R"; }
contains() { python3 -c 'import sys; sys.exit(0 if sys.argv[1].replace("\\n", "\n") in open(sys.argv[2], encoding="utf-8").read() else 1)' "$1" "$2"; }
state() { local p; p="$(pid)"; [[ -z "$p" ]] && { echo "the app has closed"; return; }; "$T/ax" windows "$p" 2>&1 | grep -E 'window|Button|Static' | sed 's/^ *//' | grep -vE '"(close|zoom|minimi)' | sort -u | tr '\n' ';' | cut -c1-600; }
asks() { state | grep -qiE 'want to save|unsaved|Don.t Save|Save changes|Discard'; }
at() { "$T/ax" at "$(pid)" "$1" "$2"; }
textedit() { # pastes after a word in a new TextEdit document, and says what it holds
  sleep 0.4; osascript -e 'tell application "TextEdit"' -e activate -e 'make new document' -e end >/dev/null; sleep 1.5; key t:First; key cmd+v; sleep 1
  echo "    in TextEdit: [$(osascript -e 'tell application "TextEdit" to get text of document 1' | vis)]"; osascript -e 'tell application "TextEdit" to close every document saving no' >/dev/null; }
run() {
  name="$1"; local where="$2" st a b c h x; shift 2; n=$((n + 1)); f="$D/$tag-$n.md"; orig="$D/$tag-orig-$n.md"
  "doc_${DOC:-boats}" > "$orig"; cp "$orig" "$f"; hand clip plain none; launch "$f"; [[ $n == 1 ]] && which_copy
  [[ "${SRC:-}" == 1 ]] && { key cmd+/; sleep 1.5; name="Source: $name"; }
  echo "== $n $name"
  [[ "$where" == - ]] || click "$where" || { verdict 1 "COULD NOT START"; return; }
  for st in "$@"; do a="${st#*:}"; case "$st" in
    k:*) key $a;; T:*) key "t:$a"; sleep 0.4;;
    c:*) hand clip plain "$(printf '%b.' "$a" | sed '$ s/\.$//')"; sleep 0.2;;
    h:*) h="${a%%||*}"; hand clip html "<meta charset='utf-8'>$h" "$(printf '%b.' "${a#*||}" | sed '$ s/\.$//')"; sleep 0.2;;
    v) key cmd+v; sleep 0.8;; vq) key cmd+v;; pv) key cmd+shift+v; sleep 0.8;; w:*) sleep "$a";;
    menu:*) menu "$a"; sleep 0.8;; click:*) click "$a";;
    drag:*) IFS='|' read -r x b c <<<"$a"; hand drag $(at "$x" "$b") $(at "$x" "$c") 200; sleep 0.4;;
    span:*) IFS='|' read -r x b c h <<<"$a"; hand drag $(at "$x" "$b") $(at "$c" "$h") 200; sleep 0.4;;
    shiftclick:*) IFS='|' read -r x b <<<"$a"; hand clickshift $(at "$x" "$b"); sleep 0.4;;
    dbl:*) IFS='|' read -r x b <<<"$a"; hand dbl $(at "$x" "$b"); sleep 0.4;;
    triple:*) IFS='|' read -r x b <<<"$a"; hand triple $(at "$x" "$b"); sleep 0.4;;
    sel) echo "    selected on the page: [$("$T/ax" sel "$(pid)" | vis)]";;
    selis:*) x="$("$T/ax" sel "$(pid)" | sed $'s/\xc2\xa0/ /g')"; [[ "$x" == "$a" ]] || { echo "    NOT WHAT I MEANT TO SELECT: [$x]"; name="$name (selected something else)"; };;
    html) echo "    formatted copy: $(hand clipraw html | sed -E 's/ style="[^"]*"//g' | vis | cut -c1-400)";;
    clip) sleep 0.4; echo "    clipboard: $(hand clipraw plain | vis)";;
    clipis:*) sleep 0.4; x="$(hand clipraw plain)"; echo "    clipboard: $(vis <<<"$x")"; [[ "$x" == "[$(printf '%b.' "$a" | sed '$ s/\.$//')]" ]]; verdict $? "copied [$a]";;
    save) save; show; if grep -q $'\xc2\xa0' "$f"; then verdict 1 "a non-breaking space in the file"; fi;;
    has:*) contains "$a" "$f"; verdict $? "file has [$a]";;
    hasnt:*) ! contains "$a" "$f"; verdict $? "file hasn't [$a]";;
    same) cmp -s "$orig" "$f"; verdict $? "file is as it was";;
    state) echo "    windows: $(state)";;
    kept:*) sleep 1; if contains "$a" "$f"; then verdict 0 "file has [$a]"; elif asks; then verdict 0 "asked before closing"; else echo "    windows: $(state)"; verdict 1 "closed without asking, file hasn't [$a]"; fi;;
    pagehas:*) "$T/ax" page "$(pid)" | grep -qF -- "$a"; verdict $? "page shows [$a]";;
    textedit) textedit;;
    reopen) stop; launch "$f";;
    pic:*) screencapture -x "$P/$v-$tag-$n-$a.png";;
    *) echo "    UNKNOWN STEP $st";;
  esac; done
}
finish() { stop; echo "TOTAL $v $tag: $ok OK, $wrong WRONG, $n cases"; grep ^WRONG "$R" || true; exit 0; }
