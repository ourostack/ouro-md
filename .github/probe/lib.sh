# Shared by paste.sh and source.sh. $v is the version.
T="$RUNNER_TEMP"; P="$T/pictures"; D="$T/docs"; mkdir -p "$P" "$D"; dom=bot.ouro.md; n=0
export LANG=en_US.UTF-8; app="/Applications/Ouro MD.app"
pid() { pgrep -nx ouro-md || true; }
hand() { "$T/hand" "$@"; }
key() { hand key "$@"; }
stop() { pkill -9 -x ouro-md || true; sleep 0.6; }
which_copy() { local e; e="$(ps -o comm= -p "$(pid)")"; echo "    running $e, version $(defaults read "${e%/MacOS/*}/Info" CFBundleShortVersionString)"; }
launch() { # FILE [THEME]
  stop; for k in docs docBookmarks folder folderBookmark; do defaults delete $dom ouro.session.$k 2>/dev/null; done
  defaults write $dom ouro.hasLaunched -bool true; defaults write $dom ouro.autoupdate.enabled -bool false
  defaults write $dom ouro.theme "${2:-quartz}"; open -a "$app" "$1"; sleep 3.5
  osascript -e 'tell application "System Events" to set frontmost of (first process whose name is "ouro-md") to true'; sleep 0.4
  "$T/ax" page "$(pid)" >/dev/null
}
click() { local i; for i in 1 2 3 4 5 6 7 8; do "$T/ax" clicktext "$(pid)" "$1" >/dev/null && { sleep 0.4; return 0; }; sleep 0.6; done; echo "    COULD NOT CLICK $1"; return 1; }
