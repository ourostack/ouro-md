#!/usr/bin/env bash
# Installs one released version in Applications from its public download. Usage: install.sh VERSION
set -eu; v="$1"; vol="$RUNNER_TEMP/vol-$v"; pkill -9 -x ouro-md || true
curl -fsSL --retry 3 -o "$RUNNER_TEMP/app-$v.dmg" "https://github.com/ourostack/ouro-md/releases/download/v$v/Ouro-MD-$v.dmg"
shasum -a 256 "$RUNNER_TEMP/app-$v.dmg"
hdiutil attach -nobrowse -readonly -mountpoint "$vol" "$RUNNER_TEMP/app-$v.dmg" >/dev/null
rm -rf "/Applications/Ouro MD.app"; ditto "$vol/Ouro MD.app" "/Applications/Ouro MD.app"; hdiutil detach "$vol" >/dev/null
spctl -a -vv "/Applications/Ouro MD.app"
echo "installed $(defaults read "/Applications/Ouro MD.app/Contents/Info" CFBundleShortVersionString)"
