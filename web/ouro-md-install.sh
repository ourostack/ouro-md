#!/usr/bin/env bash
#
# Ouro MD — one-line installer.
#
#   curl -fsSL https://ouroboros.bot/ouro-md-install.sh | bash
#
# Direct GitHub fallback:
#   curl -fsSL https://raw.githubusercontent.com/ourostack/ouro-md/main/web/ouro-md-install.sh | bash
#
# Self-contained: needs only tools present on a stock macOS (curl, ditto,
# shasum). No git checkout, no GitHub CLI, no jq/python, and no GitHub API, whose
# hourly limit is shared by everyone on the same internet address. Downloads the
# latest published release, verifies its sha256 against the release manifest,
# installs the app, clears the download quarantine, and opens it.
#
# Env overrides:
#   OURO_MD_REPO         GitHub owner/repo        (default: ourostack/ouro-md)
#   OURO_MD_INSTALL_DIR  install destination dir  (default: /Applications, falling
#                                                  back to ~/Applications)
#   OURO_MD_NO_OPEN=1    don't open the app after installing
#   OURO_MD_NO_ALIAS=1   don't add the `md` shell alias
set -euo pipefail

REPO="${OURO_MD_REPO:-ourostack/ouro-md}"
RELEASES="https://github.com/${REPO}/releases"
SITE="https://ouroboros.bot/ouro-md"

say()  { printf '\033[1;36m▸\033[0m %s\n' "$1"; }
warn() { printf '\033[1;33m!\033[0m %s\n' "$1" >&2; }
die()  { printf '\033[1;31m✗\033[0m %s\n' "$1" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || die "Ouro MD is macOS-only (this is $(uname -s))."
for tool in curl shasum ditto; do
  command -v "$tool" >/dev/null 2>&1 || die "required tool not found: $tool"
done

# Choose an install dir we can actually write to (no sudo prompt).
INSTALL_DIR="${OURO_MD_INSTALL_DIR:-/Applications}"
if [ -z "${OURO_MD_INSTALL_DIR:-}" ] && ! { [ -d "$INSTALL_DIR" ] && [ -w "$INSTALL_DIR" ]; }; then
  INSTALL_DIR="$HOME/Applications"
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp" "${new_dest:-}"' EXIT

say "Finding the latest Ouro MD release…"
# GitHub's "latest release" page redirects to the newest release's tag. If it
# doesn't answer, the site's own record names a release at most a few hours old.
tag="$(curl -fsSLI --connect-timeout 10 --max-time 20 -o /dev/null -w '%{url_effective}' "$RELEASES/latest" 2>"$tmp/why" | sed -n 's#.*/releases/tag/\(v[0-9][0-9.]*\)$#\1#p' || true)"
if [ -z "$tag" ] && [ "$REPO" = "ourostack/ouro-md" ]; then
  tag="$(curl -fsSL --connect-timeout 10 --max-time 20 "$SITE/stable.json" 2>/dev/null | sed -n 's/.*"releaseTag": *"\(v[0-9][0-9.]*\)".*/\1/p' || true)"
fi
retry="Try again in a few minutes, or use the Download button on $SITE/."
why="$(head -1 "$tmp/why")"
[ -n "$tag" ] || die "couldn't find the latest release on GitHub${why:+ ($why)}. $retry"

zip_url="$RELEASES/download/$tag/Ouro-MD-${tag#v}.zip"
manifest_url="$RELEASES/download/$tag/Ouro-MD-${tag#v}.manifest.json"
zip_path="$tmp/$(basename "$zip_url")"

say "Downloading $(basename "$zip_url")…"
curl -fsSL --connect-timeout 20 "$zip_url" -o "$zip_path" || die "couldn't download $zip_url. $retry"
manifest="$(curl -fsSL --connect-timeout 20 "$manifest_url")" || die "couldn't download $manifest_url. $retry"

# Verify the archive against the sha256 recorded in the manifest.
expected="$(printf '%s' "$manifest" | grep -o '"sha256": *"[0-9a-f]*"' | sed 's/.*"\([0-9a-f]*\)"/\1/' | head -1)"
[ -n "$expected" ] || die "manifest has no sha256 to verify against."
actual="$(shasum -a 256 "$zip_path" | awk '{print $1}')"
[ "$actual" = "$expected" ] || die "checksum mismatch (expected $expected, got $actual). Aborting."
say "Checksum verified."

say "Extracting…"
ditto -x -k "$zip_path" "$tmp/extracted"
app_src="$(find "$tmp/extracted" -maxdepth 2 -name '*.app' -type d | head -1)"
[ -n "$app_src" ] || die "no .app found inside the archive."
app_name="$(basename "$app_src")"

mkdir -p "$INSTALL_DIR"
dest="$INSTALL_DIR/$app_name"
ver="$(printf '%s' "$manifest" | grep -o '"version": *"[^"]*"' | sed 's/.*"\([^"]*\)"/\1/' | head -1)"
bundle_id="$(printf '%s' "$manifest" | grep -o '"bundleIdentifier": *"[^"]*"' | sed 's/.*"\([^"]*\)"/\1/' | head -1)"
new_dest="${dest}.update-new.$$"
bak_dest="${dest}.update-bak.$$"
rm -rf "$new_dest" "$bak_dest"

restore_existing_install() {
  if mv "$bak_dest" "$dest" 2>/dev/null; then
    [ -d "$dest" ] || die "couldn't restore the previous install; restored path is not an app bundle at $dest."
    return 0
  fi
  die "couldn't restore the previous install; backup remains at $bak_dest."
}

say "Preparing install…"
ditto "$app_src" "$new_dest" || die "couldn't copy the new app into a staging location."
xattr -cr "$new_dest" 2>/dev/null || true
info="$new_dest/Contents/Info.plist"
[ -f "$info" ] || die "staged app is missing Info.plist."
staged_ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info" 2>/dev/null || true)"
[ -z "$ver" ] || [ "$staged_ver" = "$ver" ] || die "staged app version $staged_ver did not match manifest version $ver."
if [ -n "$bundle_id" ]; then
  staged_bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info" 2>/dev/null || true)"
  [ "$staged_bundle_id" = "$bundle_id" ] || die "staged app bundle id $staged_bundle_id did not match manifest bundle id $bundle_id."
fi
/usr/bin/codesign --verify --deep --strict "$new_dest" >/dev/null 2>&1 || die "staged app failed code-signature verification."

if [ -d "$dest" ]; then
  say "Replacing existing install at $dest"
  mv "$dest" "$bak_dest" || die "couldn't move the existing app aside."
  if mv "$new_dest" "$dest"; then
    if [ ! -d "$dest" ]; then
      rm -rf "$dest"
      restore_existing_install
      die "new app was not a valid app bundle; restored the previous install."
    fi
    rm -rf "$bak_dest"
  else
    restore_existing_install
    die "couldn't move the new app into place; restored the previous install."
  fi
else
  mv "$new_dest" "$dest" || die "couldn't move the new app into place."
  [ -d "$dest" ] || { rm -rf "$dest"; die "new app was not a valid app bundle."; }
fi

# The app is Developer ID signed and notarized, so macOS opens it either way.
# Clearing the download quarantine only skips the "downloaded from the Internet"
# question. The lsregister refresh keeps Launch Services tidy.
xattr -cr "$dest" 2>/dev/null || true
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
  -f "$dest" >/dev/null 2>&1 || true

say "Installed ${app_name%.app} ${ver:-} → $dest"

# Wire up the `md` shell alias so `md file.md` opens the editor. Never takes over
# an `md` you already have, wherever your shell gets it from. Opt out with
# OURO_MD_NO_ALIAS=1.
alias_line="alias md='open -a \"${app_name%.app}\"'"
md_opens_app=0

# Starts your shell the way a new terminal does and writes what `md` is there, on
# a line of its own, to $tmp/md. It gets no input and no terminal, and is stopped
# after 10 seconds, so nothing in your shell's startup can hold up the install.
look_up_md() {
  local ask='printf "\nouro-md-found:%s\n" "$(command -v md)"'
  case "${1##*/}" in bash) ask="[ ! -r ~/.bashrc ] || . ~/.bashrc; $ask" ;; esac
  perl -MPOSIX -e '
    my $pid = fork;
    if (!$pid) { POSIX::setsid(); exec @ARGV; POSIX::_exit(127) }
    $SIG{ALRM} = sub { kill "KILL", -$pid; exit 1 };
    alarm 10;
    waitpid $pid, 0;
  ' "$1" -l -i -c "$ask" </dev/null >"$tmp/md" 2>/dev/null || true
}

if [ "${OURO_MD_NO_ALIAS:-}" != "1" ]; then
  case "${SHELL:-}" in
    */bash) rc="$HOME/.bashrc"; user_shell="$SHELL" ;;
    */zsh)  rc="$HOME/.zshrc";  user_shell="$SHELL" ;;
    *)      rc="$HOME/.zshrc";  user_shell=/bin/zsh ;;   # macOS default shell is zsh
  esac
  rc_name="~${rc#"$HOME"}"
  if [ -f "$rc" ] && grep -qxF "$alias_line" "$rc"; then
    md_opens_app=1
    say "Shell alias 'md' already set in $rc_name."
  elif [ -f "$rc" ] && grep -qE '^[[:space:]]*alias[[:space:]]+md=' "$rc"; then
    warn "An 'md' alias already exists in $rc_name; left it untouched."
  else
    look_up_md "$user_shell"
    found="$(sed -n 's/^ouro-md-found://p' "$tmp/md" | head -1)"
    if ! grep -q '^ouro-md-found:' "$tmp/md"; then
      warn "Couldn't check whether you already have an 'md' command, so didn't add the alias. To add it, put this in $rc_name:  $alias_line"
    elif [ -n "$found" ]; then
      warn "Your shell already has an 'md' command ($found); left it untouched."
    elif printf '\n# Open markdown files in %s:  md <file>\n%s\n' "${app_name%.app}" "$alias_line" 2>/dev/null >> "$rc"; then
      md_opens_app=1
      say "Added 'md' shell alias to $rc_name — run:  source $rc_name   (or open a new terminal)"
    else
      warn "Couldn't write to $rc_name, so didn't add the 'md' alias. To add it yourself:  $alias_line"
    fi
  fi
fi

if [ "${OURO_MD_NO_OPEN:-}" != "1" ]; then
  open "$dest" || warn "couldn't auto-open; launch it from $INSTALL_DIR."
fi

printf '\nNext:\n'
if [ "$md_opens_app" = 1 ]; then
  printf '  • Open a markdown file:  md some-file.md   (after opening a new terminal)\n'
  printf '  • Or:                    open -a "Ouro MD" some-file.md\n'
else
  printf '  • Open a markdown file:  open -a "Ouro MD" some-file.md\n'
fi
printf '  • Or just double-click any .md in Finder.\n'
