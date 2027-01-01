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

# Whether the branch already makes the same change to main as HEAD does. The merge queue tests it together with what merged
# since, so being behind main is no reason to make it again and throw its checks away.
same_change() {
  [[ "$(git diff "origin/main...origin/$1" | git patch-id --stable | cut -d' ' -f1)" == "$(git diff origin/main...HEAD | git patch-id --stable | cut -d' ' -f1)" ]]
}

# Somebody pushed their own commit to the branch, to get its checks to pass. It is theirs to finish.
repaired() {
  local authors
  authors="$(git log --no-merges --format=%ae "origin/main..origin/$1")"
  [[ -n "$authors" ]] && grep -qv 'github-actions\[bot\]@users.noreply.github.com$' <<< "$authors"
}

# Prints queued, judged (it left the merge queue, and merge-queue.yml is finding out whether it's at fault), armed
# (merges once its checks pass), failed (a check failed, or merge-queue.yml says it was) or stuck (auto-merge is off, or it
# conflicts with main). Once main has moved, a failed one is stuck: it's worth making again.
standing() {
  local now
  now="$(gh api graphql -F number="$1" -F owner='{owner}' -F name='{repo}' \
    -f query='query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){pullRequest(number:$number){isInMergeQueue mergeable headRefOid autoMergeRequest{enabledAt} commits(last:1){nodes{commit{statusCheckRollup{state}}}} comments(last:20){nodes{body author{login __typename}}} timelineItems(last:1,itemTypes:[ADDED_TO_MERGE_QUEUE_EVENT,REMOVED_FROM_MERGE_QUEUE_EVENT,PULL_REQUEST_COMMIT,HEAD_REF_FORCE_PUSHED_EVENT]){nodes{... on RemovedFromMergeQueueEvent{reason actor{login}}}}}}}' \
    --jq '.data.repository.pullRequest | "<!-- ouro-merge-queue: \(.headRefOid) -->" as $out
      | if .isInMergeQueue then "queued"
        elif any(.comments.nodes[]?; .author.login == "github-actions" and .author.__typename == "Bot" and (.body | contains($out))) or any(.commits.nodes[]?; .commit.statusCheckRollup.state == "FAILURE") then "failed"
        elif any(.timelineItems.nodes[]?; .reason == "failed_checks" or .reason == "checks_timed_out" or (.reason == "manual" and .actor.login == "github-actions")) then "judged"
        elif .autoMergeRequest != null and .mergeable != "CONFLICTING" then "armed" else "stuck" end')"
  if [[ "$now" == failed ]] && ! git merge-base --is-ancestor origin/main "origin/$2"; then now=stuck; fi
  printf '%s\n' "$now"
}

cmd="${1:-}"
branch="${2:-}"
[[ -n "$branch" ]] || usage
number="$(find_pr "$branch")"
[[ -z "$number" ]] || fetch_branch "$branch"

case "$cmd" in
  find) printf '%s\n' "$number" ;;
  current)
    if [[ -z "$number" ]]; then
      echo false
    elif repaired "$branch"; then
      echo true
    else
      now="$(standing "$number" "$branch")"
      if [[ "$now" == stuck ]]; then echo false; else echo true; fi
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
    now=""
    [[ -z "$number" ]] || now="$(standing "$number" "$branch")"
    # GitHub refuses a push to a queued branch. Once it has merged, the next run looks again.
    if [[ "$now" == queued ]]; then
      echo "#$number is in the merge queue already."
      exit 0
    fi
    if [[ "$now" == failed || "$now" == judged ]] && same_change "$branch"; then
      echo "#$number has this change, and a check failed on it, so nothing is made again yet."
      exit 0
    fi
    if [[ "$now" == armed ]] && same_change "$branch"; then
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
