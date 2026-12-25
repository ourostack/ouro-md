#!/usr/bin/env bash
# Drives one released copy of Ouro MD the way a person would, and photographs the whole screen after each step.
set -u
T="$RUNNER_TEMP"; P="$T/pictures"; D="$T/docs"; mkdir -p "$P" "$D"
dom=bot.ouro.md
pid() { pgrep -nx ouro-md || true; }
say() { echo "$(date -u +%T) $*"; }
shot() { screencapture -x "$P/$1.png"; say "picture $1"; "$T/ax" windows "$(pid)" 2>&1 | head -60; }
press() { "$T/ax" press "$(pid)" "$1"; }
front() { osascript -e 'tell application "System Events" to set frontmost of (first process whose name is "ouro-md") to true' >/dev/null; }
key() { osascript -e "tell application \"System Events\" to keystroke \"$1\"${2:-}" >/dev/null; }
ret() { osascript -e 'tell application "System Events" to key code 36' >/dev/null; }
esc() { osascript -e 'tell application "System Events" to key code 53' >/dev/null; }
quit() { osascript -e "tell application \"System Events\" to tell (first process whose name is \"ouro-md\") to click menu item \"Quit Ouro MD\" of menu 1 of menu bar item 2 of menu bar 1" >/dev/null || true; sleep 4; }
stop() { pkill -9 -x ouro-md || true; sleep 2; }
fresh() { # no session, no old window state
  stop; for k in docs docBookmarks folder folderBookmark; do defaults delete $dom ouro.session.$k 2>/dev/null; done
  defaults write $dom ouro.hasLaunched -bool true; defaults write $dom ouro.autoupdate.enabled -bool false
}
file() { echo "    file on disk:"; sed 's/^/    | /' "$1"; }
caret() { front; sleep 1; "$T/ax" click 600 "${1:-186}"; sleep 0.5; key "" ; osascript -e 'tell application "System Events" to key code 124 using command down' >/dev/null; sleep 0.3; }
doc() { printf '# Paper Boats\n\nFirst line.\n\nLast line.\n' > "$1"; }

update() {
  # As a person gets it: 0.9.175 fetches 0.9.176 by itself and puts it in place on quitting.
  fresh; defaults delete $dom ouro.autoupdate.enabled; defaults delete $dom ouro.autoupdate.lastCheckAt 2>/dev/null
  local app="/Applications/Ouro MD.app"; ditto "$T/app/0.9.175/Ouro MD.app" "$app"; doc "$D/boats.md"
  open -a "$app" "$D/boats.md"; sleep 75; shot update-new-0-before-0.9.175
  quit; sleep 15; "$app/Contents/MacOS/ouro-md" --version
  if ! "$app/Contents/MacOS/ouro-md" --version | grep -q 0.9.176; then
    say "the app had not updated itself; putting 0.9.176 in place by hand"
    stop; mv "$app" "$T/old-175.app"; ditto "$T/app/0.9.176/Ouro MD.app" "$app"
  fi
  if [[ -z "$(pid)" ]]; then open -a "$app"; fi
  sleep 3; shot update-new-1-first-launch-3s; sleep 7; shot update-new-2-first-launch-10s
  osascript -e 'tell application "System Events" to tell (first process whose name is "ouro-md") to click menu item "About Ouro MD" of menu 1 of menu bar item 2 of menu bar 1' || true
  sleep 3; shot update-new-3-about
  # The release that still had the window: 0.9.171, then 0.9.172 in its place.
  fresh; defaults delete $dom ouro.lastObservedVersion 2>/dev/null
  open -a "$T/app/0.9.171/Ouro MD.app" "$D/boats.md"; sleep 8; quit; stop
  open -a "$T/app/0.9.172/Ouro MD.app"; sleep 3; shot update-old-0.9.172-first-launch-3s
}

unreadable() {
  for v in 0.9.176 0.9.175; do
    local app="$T/app/$v/Ouro MD.app"
    fresh; doc "$D/secret-$v.md"; open -a "$app" "$D/secret-$v.md"; sleep 9; quit; stop
    defaults read $dom ouro.session.docs; chmod 000 "$D/secret-$v.md"
    open -a "$app"; sleep 8; shot "unreadable-$v-1-relaunched"
    if [[ $v == 0.9.176 ]]; then
      press "Open…"; sleep 3; shot "unreadable-$v-2-open-pressed"; esc; sleep 1
      press Dismiss || press Close; sleep 2; shot "unreadable-$v-3-dismissed"
    fi
    # One good document and one that isn't text any more.
    fresh; doc "$D/good-$v.md"; doc "$D/broken-$v.md"
    open -a "$app" "$D/good-$v.md"; sleep 7; open -a "$app" "$D/broken-$v.md"; sleep 5; quit; stop
    defaults read $dom ouro.session.docs; chmod 000 "$D/broken-$v.md"
    open -a "$app"; sleep 8; shot "unreadable-$v-4-two-documents"
  done
}

unsaved() {
  for v in 0.9.176 0.9.175; do
    local app="$T/app/$v/Ouro MD.app" dir="$D/shelf-$v" f="$D/shelf-$v/boats.md"
    fresh; mkdir -p "$dir"; doc "$f"; open -a "$app" "$f"; sleep 9
    caret; chmod 555 "$dir"; key " alpha"; sleep 6; shot "unsaved-$v-1-first-failure"; file "$f"
    key " bravo"; sleep 5; shot "unsaved-$v-2-typed-on"; file "$f"
    if [[ $v == 0.9.176 ]]; then
      press "Try Again"; sleep 3; shot "unsaved-$v-3-try-again-pressed"; press OK; sleep 2
      press "Save As…"; sleep 4; shot "unsaved-$v-4-save-as-pressed"; esc; sleep 2
    else
      press OK; sleep 2; caret; key " charlie"; sleep 5; shot "unsaved-$v-3-alert-closed-typed-on"; press OK; sleep 1
    fi
    chmod 755 "$dir"; say "folder can be written again; nothing touched for 10 s"; sleep 10
    shot "unsaved-$v-5-folder-back"; file "$f"
    caret; key " delta"; sleep 6; shot "unsaved-$v-6-typed-after"; file "$f"
    # The folder goes away, like a drive that was unplugged, and comes back.
    fresh; mkdir -p "$dir-b"; doc "$dir-b/boats.md"; open -a "$app" "$dir-b/boats.md"; sleep 9
    caret; mv "$dir-b" "$dir-away"; key " echo"; sleep 7; shot "unsaved-$v-7-folder-gone"
    mv "$dir-away" "$dir-b"; sleep 10; shot "unsaved-$v-8-folder-returned"; file "$dir-b/boats.md"
  done
}

other() { printf '# Paper Boats\n\nFirst line.\n\nLast line.\n\n%s\n' "$2" > "$1"; }
changed() {
  for v in 0.9.176 0.9.175; do
    local app="$T/app/$v/Ouro MD.app" f="$D/reload-$v.md" g="$D/keep-$v.md"
    fresh; doc "$f"; open -a "$app" "$f"; sleep 9
    caret; key " mine"; other "$f" "Other program, version one."; sleep 6
    shot "changed-$v-1-changed-under-edits"; file "$f"
    if [[ $v == 0.9.175 ]]; then continue; fi
    key " still"; sleep 5; say "typed more while the bar is up"; shot "changed-$v-2-typed-on"; file "$f"
    key s " using command down"; sleep 3; shot "changed-$v-3-command-s"; file "$f"; press Cancel; sleep 1
    quit; shot "changed-$v-4-quit-asks"; file "$f"; press Cancel; sleep 2
    shot "changed-$v-5-after-cancel"
    other "$f" "Other program, version two."; sleep 3
    press "Reload from Disk"; sleep 4; shot "changed-$v-6-reloaded"; file "$f"
    fresh; doc "$g"; open -a "$app" "$g"; sleep 9
    caret; key " mine"; other "$g" "Other program, version one."; sleep 6
    shot "changed-$v-7-second-document"; press "Keep My Edits"; sleep 5
    shot "changed-$v-8-kept"; file "$g"
    caret; key " later"; sleep 5; shot "changed-$v-9-typed-after-keeping"; file "$g"
  done
}

conflict() { # opens $1 in 0.9.176 with an edit of mine and another program's version on disk
  fresh; doc "$1"; open -a "$T/app/0.9.176/Ouro MD.app" "$1"; sleep 9
  caret; key " mine"; other "$1" "Other program, version one."; sleep 5
}
asks() {
  local f="$D/quit.md" g="$D/close.md"
  conflict "$f"; quit; press "Save All"; sleep 3; shot asks-1-quit-save-all; file "$f"
  press Cancel; sleep 3; shot asks-2-quit-replace-cancelled; file "$f"; say "still running: $(pid)"
  quit; press "Save All"; sleep 3; press Replace; sleep 4; say "after Replace, running: $(pid)"; file "$f"
  conflict "$g"; key w " using command down"; sleep 3; shot asks-3-close; press Save || press "Save All"; sleep 3
  shot asks-4-close-save; file "$g"; press Cancel; sleep 3; shot asks-5-close-replace-cancelled; file "$g"
}
title() {
  for v in 0.9.176 0.9.175; do
    local f="$D/title-$v.md"
    fresh; doc "$f"; open -a "$T/app/$v/Ouro MD.app" "$f"; sleep 9; caret; key " autosaved"; sleep 5
    shot "title-$v-1-autosaved-5s"; file "$f"; sleep 15; shot "title-$v-2-autosaved-20s"
    key " again"; sleep 0.7; key s " using command down"; sleep 5; shot "title-$v-3-command-s"; file "$f"
    osascript -e 'tell application "Finder" to activate'; sleep 2; front; sleep 3; shot "title-$v-4-back-from-finder"
  done
}
"$1"; stop; exit 0
