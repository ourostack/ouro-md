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
doc_poem() { cat <<'M'
# Poem

alpha one
beta two

Some **loud words** here.

| Boat | Colour |
| --- | --- |
| Swift | Green |
|  | Blue |

Last words
M
}
doc_html() { cat <<'M'
# Paper Boats

First line.

| A | B |
| --- | --- |
| a<br>b | <!-- c --> |
| x &amp; y | <h3>In</h3> |

See [a](u "<b>x</b>") here.

## Harbour {#<b>x</b>}

```a<br>b
code
```

Last words
M
}
doc_nested() { cat <<'M'
First line.

> | A | B |
> | --- | --- |
> | bee | cat |
> | dog | eel |

- item

  | A | B |
  | --- | --- |
  | fox | gnu |

See [one][1].

[1]: https://example.com "Title"

Last words
M
}
doc_spaces() { cat <<'M'
 line one

First line.

  two spaces

   three spaces

- item one
  more of it
  - nested two
    deeper text

Last words
M
}
doc_code4() { printf 'First line.\n\n    code four\n    code five\n\nMiddle words\n\n\tcode tab\n\nLast words\n'; }
front() { osascript -e 'tell application "System Events" to set frontmost of (first process whose name is "ouro-md") to true'; sleep 0.8; }
lim() { perl -e 'alarm shift; exec @ARGV' "$@"; }
copyfrom() { # APP HTML : shows the text in a real app, selects it all with the keyboard and copies it
  local n0 i who; n0="$D/src-$n"; printf "<!doctype html><meta charset='utf-8'><body>%s</body>" "$2" > "$n0.html"
  case "$1" in
    safari) who=Safari; lim 20 open -a Safari "$n0.html";;
    chrome) who="Google Chrome"; lim 20 open -na "Google Chrome" --args --no-first-run --no-default-browser-check --user-data-dir="$T/chrome" "file://$n0.html";;
    textedit) who=TextEdit; textutil -convert rtf -output "$n0.rtf" "$n0.html"; lim 20 open -a TextEdit "$n0.rtf";;
  esac
  for i in 1 2 3 4 5 6; do sleep 4; lim 10 open -a "$who"; sleep 1; key cmd+a; sleep 0.3; key cmd+c; sleep 0.8; [[ "$(hand clipraw plain)" != "[none]" ]] && break; done
  echo "    copied from $1: $(hand clipraw plain | vis | tr '\n' '~')"; echo "    its HTML: $(hand clipraw html | sed -E 's/ style="[^"]*"//g' | tail -c 400 | tr '\n' ' ')"
  if [[ "$(hand clipraw plain)" == "[none]" ]]; then screencapture -x "$P/$v-$tag-$n-copy-failed.png"; echo "    COULD NOT COPY from $1, so nothing was tried"; front; return 1; fi; front; }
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
at() { local i; for i in 1 2 3 4 5; do "$T/ax" at "$(pid)" "$1" "$2" && return; sleep 1; done; }
textedit() { # pastes at the start of a new TextEdit document, saves it, and says what it holds
  local d="$D/te-$n.rtf"; printf '{\\rtf1 }' > "$d"; sleep 0.4; lim 20 open -a TextEdit "$d"; sleep 4; lim 10 open -a TextEdit "$d"; sleep 1; key cmd+v; sleep 1; screencapture -x "$P/$v-$tag-$n-textedit.png"; key cmd+s; sleep 2
  echo "    in TextEdit: $(textutil -convert html -stdout "$d" | sed -n '/<body/,$p' | tr '\n' ' ' | vis)"; key cmd+w; sleep 1; front; }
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
    slow:*) IFS='|' read -r x b <<<"$a"; hand dbl $(at "$x" "$b") 330; sleep 0.4;;
    triple:*) IFS='|' read -r x b <<<"$a"; hand triple $(at "$x" "$b"); sleep 0.4;;
    dbldrag:*) IFS='|' read -r x b c h <<<"$a"; hand dbldrag $(at "$x" "$b") $(at "$c" "$h"); sleep 0.4;;
    dbldown:*) IFS='|' read -r x b <<<"$a"; hand dbldrag $(at "$x" "$b") 400 750 3000; sleep 0.4; x="$("$T/ax" sel "$(pid)")"; echo "    selected $(wc -l <<<"$x") lines, from [$(head -c 40 <<<"$x")] to [$(tail -c 40 <<<"$x")]";;
    dblmove:*) IFS='|' read -r x b <<<"$a"; hand dbldrag $(at "$x" "$b") 400 750 3000 move; sleep 0.4; x="$("$T/ax" sel "$(pid)")"; echo "    selected $(wc -l <<<"$x") lines, from [$(head -c 40 <<<"$x")] to [$(tail -c 40 <<<"$x")]";;
    want:*) x="$("$T/ax" sel "$(pid)")"; echo "    selected on the page: [$(vis <<<"$x")]"; [[ "$x" == "$a" ]]; verdict $? "selected [$a]";;
    sel) echo "    selected on the page: [$("$T/ax" sel "$(pid)" | vis)]";;
    selis:*) x="$("$T/ax" sel "$(pid)" | sed $'s/\xc2\xa0/ /g')"; [[ "$x" == "$a" ]] || { echo "    NOT WHAT I MEANT TO SELECT: [$x]"; name="$name (selected something else)"; };;
    html) echo "    formatted copy: $(hand clipraw html | sed -E 's/ style="[^"]*"//g' | vis | cut -c1-400)";;
    clip) sleep 0.4; echo "    clipboard: $(hand clipraw plain | vis)";;
    clipis:*) sleep 0.4; x="$(hand clipraw plain)"; echo "    clipboard: $(vis <<<"$x")"; [[ "$x" == "[$(printf '%b.' "$a" | sed '$ s/\.$//')]" ]]; verdict $? "copied [$a]";;
    save) save; show; if grep -q $'\xc2\xa0' "$f"; then verdict 1 "a non-breaking space in the file"; fi;;
    has:*) contains "$a" "$f"; verdict $? "file has [$a]";;
    hasnt:*) ! contains "$a" "$f"; verdict $? "file hasn't [$a]";;
    same) cmp -s "$orig" "$f"; verdict $? "file is as it was";;
    show2) show;;
    state) echo "    windows: $(state)";;
    kept:*) sleep 1; if contains "$a" "$f"; then verdict 0 "file has [$a]"; elif asks; then verdict 0 "asked before closing"; else echo "    windows: $(state)"; verdict 1 "closed without asking, file hasn't [$a]"; fi;;
    pagehas:*) "$T/ax" page "$(pid)" | grep -qF -- "$a"; verdict $? "page shows [$a]";;
    textedit) textedit;;
    from:*) copyfrom "${a%%:*}" "${a#*:}" || return;;
    exact:*) python3 "$(dirname "$0")/exact.py" "$orig" "$f" "$a"; verdict $? "only this changed: $a";;
    page) "$T/ax" page "$(pid)" | cut -c1-600;;
    clipshow) sleep 0.4; echo "    clipboard: $(hand clipraw plain | vis | tr '\n' '~') html: $(hand clipraw html | tail -c 500 | tr '\n' ' ')";;
    reopen) stop; launch "$f";;
    pic:*) screencapture -x "$P/$v-$tag-$n-$a.png";;
    *) echo "    UNKNOWN STEP $st";;
  esac; done
}
finish() { stop; echo "TOTAL $v $tag: $ok OK, $wrong WRONG, $n cases"; grep ^WRONG "$R" || true; exit 0; }
