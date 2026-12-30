#!/usr/bin/env bash
#
# Shared headless app-scenario gate for local preflight, CI, and packaged-app
# verification. Keep the list here so scenario coverage does not drift between
# SwiftPM and release artifacts.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

exe="${OURO_MD_EXE:-.build/debug/ouro-md}"
timeout_seconds="${OURO_SCENARIO_TIMEOUT_SECONDS:-90}"
export OURO_LINKTEST_SCENARIO_TIMEOUT_SECONDS="${OURO_LINKTEST_SCENARIO_TIMEOUT_SECONDS:-90}"
mkdir -p .build/ouro-native-scenario-profiles
export LLVM_PROFILE_FILE="${LLVM_PROFILE_FILE:-.build/ouro-native-scenario-profiles/default-%p.profraw}"

fail() {
  echo "error: $*" >&2
  exit 1
}

[[ -x "$exe" ]] || fail "ouro-md executable not found or not executable: $exe"

run_with_timeout() {
  local timeout="$1"
  shift
  echo "==> ouro-md $*"
  perl -e 'alarm shift @ARGV; exec @ARGV' "$timeout" "$exe" "$@"
}

run() {
  run_with_timeout "$timeout_seconds" "$@"
}

run_with_timeout "${OURO_UNDO_SCENARIO_TIMEOUT_SECONDS:-180}" --undotest
run --wraptest
run_with_timeout "$OURO_LINKTEST_SCENARIO_TIMEOUT_SECONDS" --linktest
run --wrapgluetest
run --renderprobe
run --mermaidcliptest
run --reloadrendertest
run --darkdiagramtest
run --selectionblurtest
run --copyflavortest
run --writingtoolstest
run --changehighlighttest
run --changehighlighttest --changehighlight-part lists
run --performanceprobe
run --accessibilityaudit
run --markdownparitytest
run --codewraptest

OURO_MD_EXE="$exe" ./scripts/run-visual-qa.sh

run --searchrevealtest
run --uisurfacetest
run --editorsurfacetest
run --firstlaunchtest
run --tablewraptest
run --tablewraptest --tablewrap-file Tests/Fixtures/dogfood-wide-tables.md
run --tablewraptest --tablewrap-width 1000 --tablewrap-height 1300 --tablewrap-file Tests/Fixtures/dogfood-wide-tables.md
run --tablewraptest --tablewrap-width 1400 --tablewrap-height 5000 --tablewrap-file Tests/Fixtures/dogfood-wide-tables.md

tmp="$(mktemp -d /tmp/ouro-md-native-scenarios.XXXXXX)"
cleanup() { rm -rf "$tmp"; }
trap cleanup EXIT

link_fixture="Tests/Fixtures/reference-links-and-anchors.md"
roundtrip_fixture="Tests/Fixtures/reference-links-roundtrip.md"
reference_roundtrip_out="$tmp/reference-links-roundtrip.md"
run_with_timeout "$OURO_LINKTEST_SCENARIO_TIMEOUT_SECONDS" --linktest --linktest-file "$link_fixture" --linktest-mode ir
run_with_timeout "$OURO_LINKTEST_SCENARIO_TIMEOUT_SECONDS" --linktest --linktest-file "$link_fixture" --linktest-mode sv
run --roundtrip "$roundtrip_fixture" --roundtrip-strict raw --out "$reference_roundtrip_out"
cmp "$roundtrip_fixture" "$reference_roundtrip_out"

roundtrip_in="$tmp/roundtrip.md"
roundtrip_out="$tmp/roundtrip-out.md"
cat > "$roundtrip_in" <<'MD'
# Native Scenario Roundtrip

Plain Markdown should survive a headless roundtrip byte-for-byte.

- one
- two

`inline code`
MD
run --roundtrip "$roundtrip_in" --out "$roundtrip_out"
cmp "$roundtrip_in" "$roundtrip_out"

echo "==> ouro-md selftest"
OURO_SELFTEST=1 perl -e 'alarm shift @ARGV; exec @ARGV' "$timeout_seconds" "$exe"

echo "native scenarios ok"
