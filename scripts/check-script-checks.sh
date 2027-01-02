#!/usr/bin/env bash
# Fails unless this run's job `Script checks` passed. `main` requires `Swift tests` and not that job, so `Swift tests` ends with
# this. Waiting for the job before starting would hold every merge up by the minute or so it takes.
set -euo pipefail

pause="${OURO_SCRIPT_CHECKS_PAUSE:-10}"

result() {
  gh api "repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/jobs?per_page=100" \
    --jq '.jobs[] | select(.name == "Script checks") | .conclusion // "unfinished"'
}

check() {
  local found="unfinished" try
  for try in {1..30}; do
    found="$(result)" || found="unfinished"
    case "$found" in
      success) echo "Script checks passed."; return 0 ;;
      ""|unfinished) [[ "$try" == 30 ]] || sleep "$pause" ;;
      *) break ;;
    esac
  done
  echo "::error title=Script checks didn't pass::The job Script checks in this run ended as '${found:-missing}'. Look there: this job's own tests passed."
  return 1
}

selftest() {
  pause=0
  local answers said
  answers="$(mktemp)"
  result() {
    local answer
    answer="$(head -1 "$answers")"
    [[ "$(wc -l < "$answers")" -le 1 ]] || { tail -n +2 "$answers" > "$answers.next"; mv "$answers.next" "$answers"; }
    [[ "$answer" != no-answer ]] || return 1
    echo "$answer"
  }
  expect() {
    local want="$1"; shift
    printf '%s\n' "$@" > "$answers"
    if check > /dev/null; then said=passes; else said=fails; fi
    [[ "$said" == "$want" ]] || { echo "selftest failed: '$*' $said, expected $want" >&2; exit 1; }
  }
  expect passes success
  expect passes unfinished no-answer success
  expect fails failure success
  expect fails cancelled
  expect fails skipped
  expect fails unfinished
  expect fails ""
  rm -f "$answers"
  echo "check-script-checks selftest passed"
}

case "${1:-}" in
  --selftest) selftest ;;
  "") check ;;
  *) echo "usage: $0 [--selftest]" >&2; exit 2 ;;
esac
