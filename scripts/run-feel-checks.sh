#!/usr/bin/env bash
# Runs Ouro Feel against a built app: its page holds still sideways, its header floats over the page, and every main
# screen passes look().
#
#   scripts/run-feel-checks.sh [OuroMD.app]
#
# It takes over the pointer and the front window, so it runs on a hosted Mac only. Run `swift package resolve` or a
# build first: Feel comes from the ouro-ui-apple checkout SwiftPM made for the app.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${GITHUB_ACTIONS:-}" != true ]]; then
  echo "run-feel-checks: it takes over the pointer, so it runs only on a GitHub-hosted Mac." >&2
  exit 2
fi
app="${1:-OuroMD.app}"
[[ -d "$app" ]] || { echo "run-feel-checks: no app at $app; run ./make-app.sh first" >&2; exit 1; }
app="$(cd "$app" && pwd)"
feel=.build/checkouts/ouro-ui-apple
[[ -d "$feel" ]] || { echo "run-feel-checks: no $feel; run swift package resolve first" >&2; exit 1; }
out="$PWD/.build/feel"
mkdir -p "$out"

# Longer than any window, with two things that can push a page sideways: a long address and a wide table. No long line of
# code: it scrolls in its own box, which accessibility doesn't show, so Feel would call it cut off.
mkdir -p "$out/documents"
document="$out/documents/A long page.md"
{
  printf '# The first line of the page\n\n'
  for i in $(seq 1 60); do printf 'Paragraph %s says a little about the harbour, so that the page runs well past the window.\n\n' "$i"; done
  printf 'https://example.com/%s\n\n' "$(printf 'a-very-long-address-%.0s' $(seq 1 12))"
  printf '| One | Two | Three | Four | Five | Six |\n| - | - | - | - | - | - |\n'
  printf '| a wide cell of words | a wide cell of words | a wide cell of words | a wide cell of words | a wide cell of words | a wide cell of words |\n\n'
  printf 'The last line of the page.\n'
} > "$document"

"$feel/scripts/install-xcodegen.sh" --prefix "$out/xcodegen"
"$out/xcodegen/bin/xcodegen" generate --quiet --spec UITests/project.yml
defaults write bot.ouro.md ouro.hasLaunched -bool true

# One result bundle a run: xcodebuild won't write over an old one.
result="$out/$(date +%Y%m%d-%H%M%S).xcresult"
status=0
TEST_RUNNER_OURO_FEEL_APP="$app" TEST_RUNNER_OURO_FEEL_DOCUMENT="$document" \
  xcodebuild test -project UITests/OuroMDFeel.xcodeproj -scheme OuroMDFeel -destination 'platform=macOS' \
  -derivedDataPath "$out/derived" -resultBundlePath "$result" > "$out/feel.log" 2>&1 || status=$?
grep -E "error:|passed|failed|Executed|TEST (SUCCEEDED|FAILED)" "$out/feel.log" | tail -60 || true
exit "$status"
