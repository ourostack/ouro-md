#!/usr/bin/env bash
#
# The one way a workflow here opens a pull request that merges itself: Next version and Shell Dependency Watch use it.
#
#   scripts/automation-pr.sh find BRANCH                       prints its open pull request's number, or nothing
#   scripts/automation-pr.sh current BRANCH                    prints true when that pull request is on main's tip
#   scripts/automation-pr.sh publish BRANCH TITLE BODY_FILE    pushes HEAD there and opens or updates the pull request
#   scripts/automation-pr.sh close BRANCH REASON               closes it, if one is open
set -euo pipefail

usage() {
  sed -n '3,8p' "$0" >&2
  exit 2
}

# Only a branch of this repository counts. `gh pr list --head` also matches a fork's branch of the same name, and
# merging that would let anyone on GitHub ship code from here.
find_pr() {
  gh pr list --head "$1" --base main --state open --json number,isCrossRepository \
    --jq '[.[] | select(.isCrossRepository == false)][0].number // ""'
}

on_main_tip() {
  git fetch -q origin main "+refs/heads/$1:refs/remotes/origin/$1"
  git merge-base --is-ancestor origin/main "origin/$1"
}

cmd="${1:-}"
branch="${2:-}"
[[ -n "$branch" ]] || usage
number="$(find_pr "$branch")"

case "$cmd" in
  find) printf '%s\n' "$number" ;;
  current)
    if [[ -n "$number" ]] && on_main_tip "$branch"; then echo true; else echo false; fi
    ;;
  publish)
    [[ $# -eq 4 ]] || usage
    title="$3"
    body_file="$4"
    # main asks a pull request to be up to date before it merges, so a branch that is behind is made again from HEAD.
    if [[ -n "$number" ]] && on_main_tip "$branch" && git diff --quiet "origin/$branch" HEAD; then
      echo "#$number already has this change."
    else
      git push --force-with-lease origin "HEAD:refs/heads/$branch"
    fi
    if [[ -n "$number" ]]; then
      gh pr edit "$number" --title "$title" --body-file "$body_file"
    else
      gh pr create --base main --head "$branch" --title "$title" --body-file "$body_file"
      number="$(find_pr "$branch")"
      [[ -n "$number" ]] || { echo "error: no open pull request for $branch after opening it" >&2; exit 1; }
    fi
    gh pr merge "$number" --auto --squash --subject "$title (#$number)" --body-file "$body_file"
    ;;
  close)
    [[ $# -eq 3 ]] || usage
    [[ -z "$number" ]] || gh pr close "$number" --comment "$3"
    ;;
  *) usage ;;
esac
