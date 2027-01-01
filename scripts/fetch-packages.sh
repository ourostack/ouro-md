#!/usr/bin/env bash
#
# Fetches the Swift packages Package.resolved pins, and tries again when GitHub can't be reached.
#
#   scripts/fetch-packages.sh             # for the package in the current folder
#   scripts/fetch-packages.sh --selftest
#
# CI runs this as a step of its own before anything builds. A hosted Mac can lose its network for a few minutes, and
# `swift test` then fails while fetching, before any test starts. That turned main red under the name of the header check
# (#337). The fetch can also stop answering without failing, which held a job until its own time limit (#520), so each try
# has a limit, and a try that reaches it is stopped and counts as failed. Only the fetch is tried again: no build and no test runs here, so a check that fails still fails the first time.
set -euo pipefail

if [[ "${1:-}" == "--selftest" ]]; then
  # Runs this script against a stub `swift` that fails or never returns a set number of times, so nothing is fetched.
  self="$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")"
  work="$(mktemp -d "${TMPDIR:-/tmp}/ouro-fetch-packages-selftest.XXXXXX")"
  mkdir "$work/bin"
  cat > "$work/bin/swift" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_CALLS"
[[ "$*" == "package resolve" ]] || exit 64
calls="$(wc -l < "$STUB_CALLS")"
if [[ "$calls" -le "$STUB_HANGS" ]]; then
  # SwiftPM starts git in a process group of its own, and so does this. The first one ignores a polite request to stop.
  set -m
  [[ "$calls" -gt 1 ]] || trap '' TERM
  sleep 300 &
  echo "$$ $!" >> "$STUB_CALLS.pids"
  wait
fi
[[ "$calls" -gt "$STUB_FAILURES" ]]
STUB
  chmod +x "$work/bin/swift"
  expect() {
    local name="$1" failures="$2" hangs="$3" limit="$4" want="$5" want_calls="$6" got=0 calls pid started="$SECONDS"
    STUB_CALLS="$work/$name.calls" STUB_FAILURES="$failures" STUB_HANGS="$hangs" OURO_FETCH_PAUSES="0 0" \
      OURO_FETCH_LIMIT="$limit" PATH="$work/bin:$PATH" "$self" > "$work/$name.out" 2>&1 || got=$?
    calls="$(wc -l < "$work/$name.calls" | tr -d ' ')"
    if [[ "$got" != "$want" || "$calls" != "$want_calls" ]]; then
      echo "selftest FAIL $name: exit $got (want $want), $calls tries (want $want_calls)" >&2
      cat "$work/$name.out" >&2
      exit 1
    fi
    if [[ "$hangs" != 0 ]]; then
      if [[ $((SECONDS - started)) -ge 200 ]]; then
        echo "selftest FAIL $name: a try was waited for until it ended by itself" >&2
        exit 1
      fi
      for pid in $(cat "$work/$name.calls.pids"); do
        if kill -0 "$pid" 2> /dev/null; then
          echo "selftest FAIL $name: process $pid, started by a try that was stopped, is still running" >&2
          exit 1
        fi
      done
    fi
    echo "selftest ok   $name"
  }
  # name, tries that fail, tries that never return, seconds a try may take; then the exit code and the number of tries.
  # All at once, because the last two mostly wait.
  cases=()
  expect fetches-at-once 0 0 60 0 1 & cases+=($!)
  expect network-comes-back 2 0 60 0 3 & cases+=($!)
  expect never-fetches 99 0 60 1 3 & cases+=($!)
  expect answers-after-a-hang 0 1 15 0 2 & cases+=($!)
  expect never-answers 99 99 8 1 3 & cases+=($!)
  failed=0
  for case in "${cases[@]}"; do wait "$case" || failed=1; done
  [[ "$failed" -eq 0 ]] || exit 1
  echo "fetch-packages selftest passed"
  exit 0
fi

# Seconds to wait before each new try. They add up to nearly four minutes; the outage in #337 lasted nearly two.
read -r -a pauses <<< "${OURO_FETCH_PAUSES:-15 30 60 120}"
# Seconds each try may take. A fetch on a hosted Mac takes 20 to 40. With the pauses, five tries that all reach the limit
# take under 15 minutes, which leaves the jobs that run this (25 minutes or more) time to say so.
limit="${OURO_FETCH_LIMIT:-120}"

# Prints the given processes and everything they started, whichever process group it is in.
with_descendants() {
  ps -axo pid=,ppid= | awk -v roots="$*" '
    BEGIN { n = split(roots, r, " "); for (i = 1; i <= n; i++) found[r[i]] = 1 }
    { parent[$1] = $2 }
    END {
      do { more = 0; for (p in parent) if (!(p in found) && parent[p] in found) { found[p] = 1; more = 1 } } while (more)
      for (p in found) if (p in parent) print p
    }' | sort -n
}

# The same, with all of it paused, so that none of it can start anything more before it is stopped.
freeze() {
  local held="" now
  now="$(with_descendants "$@")"
  while [[ -n "$now" && "$now" != "$held" ]]; do
    held="$now"
    kill -STOP $held 2> /dev/null || true
    now="$(with_descendants $held)"
  done
  echo "$now"
}

try_pid=""
stop_try() {
  local left
  [[ -n "$try_pid" ]] || return 0
  left="$(freeze "$try_pid")"
  # Asked first, so git can remove a half-made clone, then made to.
  kill -TERM $left 2> /dev/null || true
  kill -CONT $left 2> /dev/null || true
  for _ in 1 2 3 4 5; do
    left="$(with_descendants $left)"
    [[ -n "$left" ]] || break
    sleep 1
  done
  [[ -z "$left" ]] || left="$(freeze $left)"
  [[ -z "$left" ]] || kill -KILL $left 2> /dev/null || true
  wait "$try_pid" 2> /dev/null || true
  try_pid=""
}

fetch_once() {
  local deadline=$((SECONDS + limit)) status=0
  trap 'stop_try; exit 130' INT
  trap 'stop_try; exit 143' TERM
  swift package resolve &
  try_pid=$!
  while kill -0 "$try_pid" 2> /dev/null; do
    if [[ "$SECONDS" -ge "$deadline" ]]; then
      echo "swift package resolve gave no result in $limit seconds, so it was stopped."
      stop_try
      trap - INT TERM
      return 1
    fi
    sleep 1
  done
  wait "$try_pid" || status=$?
  try_pid=""
  trap - INT TERM
  return "$status"
}

tries=1
until fetch_once; do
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
