#!/usr/bin/env bash
#
# The one way a workflow here opens a pull request that merges itself: Next version and Shell Dependency Watch use it.
#
#   scripts/automation-pr.sh find BRANCH                       prints its open pull request's number, or nothing
#   scripts/automation-pr.sh current BRANCH                    prints true when that pull request needs nothing more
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

fetch_branch() {
  git fetch -q origin main "+refs/heads/$1:refs/remotes/origin/$1"
}

on_main_tip() {
  git merge-base --is-ancestor origin/main "origin/$1"
}

# Somebody pushed their own commit to the branch, to get its checks to pass. It is theirs to finish.
repaired() {
  local authors
  authors="$(git log --no-merges --format=%ae "origin/main..origin/$1")"
  [[ -n "$authors" ]] && grep -qv 'github-actions\[bot\]@users.noreply.github.com$' <<< "$authors"
}

merges_itself() {
  [[ "$(gh pr view "$1" --json autoMergeRequest --jq '.autoMergeRequest != null')" == true ]]
}

cmd="${1:-}"
branch="${2:-}"
[[ -n "$branch" ]] || usage
number="$(find_pr "$branch")"
[[ -z "$number" ]] || fetch_branch "$branch"

case "$cmd" in
  find) printf '%s\n' "$number" ;;
  current)
    if [[ -n "$number" ]] && { repaired "$branch" || { on_main_tip "$branch" && merges_itself "$number"; }; }; then
      echo true
    else
      echo false
    fi
    ;;
  publish)
    [[ $# -eq 4 ]] || usage
    title="$3"
    body_file="$4"
    if [[ -n "$number" ]] && repaired "$branch"; then
      echo "#$number has somebody's own commits, so it is left to them."
      exit 0
    fi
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
