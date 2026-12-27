#!/usr/bin/env bash
#
# Fetches the Swift packages Package.resolved pins, and tries again when GitHub can't be reached.
#
#   scripts/fetch-packages.sh             # for the package in the current folder
#   scripts/fetch-packages.sh --selftest
#
# CI runs this as a step of its own before anything builds. A hosted Mac can lose its network for a few minutes, and
# `swift test` then fails while fetching, before any test starts. That turned main red under the name of the header check
# (#337). Only the fetch is tried again: no build and no test runs here, so a check that fails still fails the first time.
set -euo pipefail

if [[ "${1:-}" == "--selftest" ]]; then
  # Runs this script against a stub `swift` that fails a set number of times, so nothing is fetched.
  self="$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")"
  work="$(mktemp -d "${TMPDIR:-/tmp}/ouro-fetch-packages-selftest.XXXXXX")"
  mkdir "$work/bin"
  cat > "$work/bin/swift" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_CALLS"
[[ "$*" == "package resolve" ]] || exit 64
[[ "$(wc -l < "$STUB_CALLS")" -gt "$STUB_FAILURES" ]]
STUB
  chmod +x "$work/bin/swift"
  expect() {
    local name="$1" failures="$2" want="$3" want_calls="$4" got=0 calls
    STUB_CALLS="$work/$name.calls" STUB_FAILURES="$failures" OURO_FETCH_PAUSES="0 0" PATH="$work/bin:$PATH" \
      "$self" > "$work/$name.out" 2>&1 || got=$?
    calls="$(wc -l < "$work/$name.calls" | tr -d ' ')"
    if [[ "$got" != "$want" || "$calls" != "$want_calls" ]]; then
      echo "selftest FAIL $name: exit $got (want $want), $calls tries (want $want_calls)" >&2
      cat "$work/$name.out" >&2
      exit 1
    fi
    echo "selftest ok   $name"
  }
  expect fetches-at-once 0 0 1
  expect network-comes-back 2 0 3
  expect never-fetches 99 1 3
  echo "fetch-packages selftest passed"
  exit 0
fi

# Seconds to wait before each new try. They add up to nearly four minutes; the outage in #337 lasted at least two.
read -r -a pauses <<< "${OURO_FETCH_PAUSES:-15 30 60 120}"

tries=1
until swift package resolve; do
  if [[ "$tries" -gt "${#pauses[@]}" ]]; then
    echo "::error title=Packages not fetched::swift package resolve failed $tries times. Nothing was built or tested."
    exit 1
  fi
  pause="${pauses[$((tries - 1))]}"
  echo "::warning title=Package fetch failed::Try $tries failed; trying again in $pause seconds."
  sleep "$pause"
  tries=$((tries + 1))
done
echo "Packages fetched on try $tries."
