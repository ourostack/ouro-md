#!/usr/bin/env bash
#
# Shared release policy for CI, release packaging, and local maintainer checks.
# It answers four questions:
#   freshness         Does this app/release-affecting change have a new version?
#   needs-version     Does main hold app changes under a version that is already released?
#   scan              Are source/artifacts free of a forbidden legacy brand token?
#   verify-published  Does the public release/installer point at this build?
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

repo_default="ourostack/ouro-md"

fail() {
  echo "error: $*" >&2
  exit 1
}

usage() {
  cat >&2 <<'USAGE'
usage:
  scripts/release-policy.sh freshness [--mode auto|pr|main] [--base-ref REF] [--repo OWNER/REPO] [--allow-overtaken]
  scripts/release-policy.sh needs-version [--repo OWNER/REPO]
  scripts/release-policy.sh next-patch
  scripts/release-policy.sh release-exists --version X.Y.Z [--repo OWNER/REPO]
  scripts/release-policy.sh release-state --version X.Y.Z --sha SHA [--repo OWNER/REPO]
  scripts/release-policy.sh discard-draft --version X.Y.Z [--repo OWNER/REPO]
  scripts/release-policy.sh verify-files --version X.Y.Z --sha SHA --zip ZIP --dmg DMG --manifest MANIFEST
  scripts/release-policy.sh scan [PATH...]
  scripts/release-policy.sh selftest-pr-base
  scripts/release-policy.sh selftest-needs-version
  scripts/release-policy.sh selftest-release-api-fallback
  scripts/release-policy.sh selftest-package-guards
  scripts/release-policy.sh selftest-harness-policy
  scripts/release-policy.sh selftest-vditor-vendor
  scripts/release-policy.sh selftest-shell-dependency
  scripts/release-policy.sh selftest-shell-dependency-watch
  scripts/release-policy.sh selftest-live-update-runner
  scripts/release-policy.sh selftest-app-store-resubmission
  scripts/release-policy.sh verify-local --version X.Y.Z --sha SHA --zip ZIP [--dmg DMG] --manifest MANIFEST
  scripts/release-policy.sh verify-published [--repo OWNER/REPO] [--version X.Y.Z] [--sha SHA]
USAGE
  exit 2
}

current_version() {
  ./scripts/verify-release-version.sh --print
}

json_get() {
  local field="$1"
  python3 -c '
import json
import sys

field = sys.argv[1]
try:
    value = json.load(sys.stdin)
except json.JSONDecodeError:
    sys.exit(1)

for part in field.split("."):
    if isinstance(value, dict):
        value = value.get(part)
    else:
        value = None
    if value is None:
        break

if isinstance(value, bool):
    print("true" if value else "false")
elif value is not None:
    print(value)
' "$field"
}

strip_v() {
  printf '%s' "${1#v}"
}

semver_gt() {
  python3 - "$1" "$2" <<'PY'
import re
import sys

def parse(raw):
    raw = raw.removeprefix("v")
    if not re.fullmatch(r"\d+\.\d+\.\d+", raw):
        raise SystemExit(2)
    return tuple(int(p) for p in raw.split("."))

sys.exit(0 if parse(sys.argv[1]) > parse(sys.argv[2]) else 1)
PY
}

semver_lt() {
  python3 - "$1" "$2" <<'PY'
import re
import sys

def parse(raw):
    raw = raw.removeprefix("v")
    if not re.fullmatch(r"\d+\.\d+\.\d+", raw):
        raise SystemExit(2)
    return tuple(int(p) for p in raw.split("."))

sys.exit(0 if parse(sys.argv[1]) < parse(sys.argv[2]) else 1)
PY
}

release_relevant_path() {
  case "$1" in
    # Test-only harnesses and probe runners: they live in the binary (or run only
    # in CI) but are reachable solely via --xxxtest / --xxxprobe flags and test
    # scripts — never normal app launch — so they change nothing a user sees and
    # don't gate a user-facing release. Keep the *Test/*Probe naming (or extend the
    # explicit list) when adding a harness. NOTE: these patterns must precede the
    # Sources/* line below, since the first matching case wins.
    Sources/OuroMD/*Test.swift|Sources/OuroMD/*Probe.swift) return 1 ;;
    Sources/OuroMD/Snapshot.swift|Sources/OuroMD/RoundTrip.swift|Sources/OuroMD/HeadlessHarness.swift) return 1 ;;
    scripts/run-native-scenarios.sh|scripts/run-visual-qa.sh|scripts/swift-test-budget.sh) return 1 ;;

    # Anything that shapes the shipped artifact, or how it's built, packaged,
    # installed, or verified for publish, DOES gate a release.
    Package.swift|Package.resolved|make-app.sh|config/app-store-entitlements.plist) return 0 ;;
    Sources/*|Resources/*|web/*) return 0 ;;
    scripts/lib/app-version.sh) return 0 ;;
    scripts/check-hosted-installer.sh|scripts/check-live-update-path.sh|scripts/check-shell-dependency.sh|scripts/check-signing-readiness.sh|scripts/prepare-ci-signing-assets.sh|scripts/sign-notarize-app.sh|scripts/create-dmg.sh|scripts/check-app-store-build.sh|scripts/package-release.sh|scripts/package-app-store.sh|scripts/pr-preflight.sh) return 0 ;;
    scripts/check-shell-boundary.sh|scripts/shell-boundary-allowlist.txt) return 0 ;;
    scripts/verify-packaged-app.sh|scripts/verify-release-version.sh|scripts/release-policy.sh) return 0 ;;
    .github/workflows/release.yml) return 0 ;;
    *) return 1 ;;
  esac
}

filter_release_relevant() {
  local path
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    if release_relevant_path "$path"; then
      printf '%s\n' "$path"
    fi
  done
}

app_store_resubmission_evidence_allows_same_version() {
  local version="$1"
  local mode="$2"
  local base_ref="$3"
  local relevant_paths="$4"
  local policy_now_override="${5:-}"
  python3 - "$version" "$mode" "$base_ref" "$relevant_paths" "$policy_now_override" <<'PY'
import hashlib
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

version, mode, base_ref, relevant_blob, policy_now_override = sys.argv[1:6]
policy_source_commit = os.environ.get("OURO_APP_STORE_WAIVER_SOURCE_COMMIT", "")

expected_version = "0.9.80"
expected_branch = "worker/app-store-spam-rejection"
expected_evidence_path = Path("worker/tasks/2026-07-08-1918-doing-app-store-spam-rejection/unit7h-final-live-status.json")
expected_relevant_paths = {
    "Sources/OuroMD/AppInfoView.swift",
    "Sources/OuroMD/CLI.swift",
    "Sources/OuroMD/OuroMDShellContract.swift",
    "Sources/OuroMD/Welcome.swift",
    "Sources/OuroMDCore/OuroMDRelease.swift",
    "scripts/package-app-store.sh",
    "scripts/pr-preflight.sh",
    "scripts/release-policy.sh",
}
expected_hashes = {
    "Sources/OuroMD/AppInfoView.swift": "c054480510ad4e98b47dec3c83d1bf07474cd377b5f493b871208bd65dfb4555",
    "Sources/OuroMD/CLI.swift": "dafba358707fb416c6496b157dfd7398c7d8d393675abc558da63d40ba882929",
    "Sources/OuroMD/OuroMDShellContract.swift": "4295d8c618bd42ed3ce45d5a83fdbe67c8f56beb7cafa9ded9650ba5f379ae43",
    "Sources/OuroMD/Welcome.swift": "045af3d3f391471b0775ccf38cfd4f34364c795e35919e3528f31fbd43aade34",
    "Sources/OuroMDCore/OuroMDRelease.swift": "9cae9c56f381e3f82914b7e8c199b6e7a28f043849a998a6840219278a46d89c",
    "scripts/package-app-store.sh": "0aacf740a5342606ac44317ce6179a0c749ea5867e9201059be45707af24458a",
    "scripts/pr-preflight.sh": "384aec9149fdf51f993f61572afaaa32640e1dac8bde434865877cbb967faee0",
    "scripts/release-policy.sh": "faa9981f0c1c4f9ca9d35dccd8d00a249e9f920d864328bd643ee1ab9d3274bd",
    str(expected_evidence_path): "879056295b4fbe4f397ba53eae3f108c43ac957f0eb98ecf72a4a8e6caacbe5e",
}
expected_evidence = {
    "schemaVersion": 1,
    "capturedAt": "2026-07-09T10:25:51.162Z",
    "statusPurpose": "submission-readiness",
    "usedRejectedAuditDefaults": False,
    "appId": "6787262892",
    "bundleId": "bot.ouro.md",
    "teamId": "743GT2AJ24",
    "currentAppStoreVersionId": "7309944f-cbe8-4518-960c-444e6116ab46",
    "currentVersionString": expected_version,
    "currentVersionState": "WAITING_FOR_REVIEW",
    "appStoreVersionLocalizationId": "5dca4b0b-3e0d-4913-acbd-b172f6c1bacb",
    "reviewDetailId": "3bc7284e-27d5-4dd3-a049-b9e859289bd1",
    "reviewSubmissionId": "b37f847e-0ecb-4e7a-bb00-14e3038b0f4c",
    "reviewSubmissionState": "WAITING_FOR_REVIEW",
    "reviewSubmissionItemId": "YjM3Zjg0N2UtMGVjYi00ZTdhLWJiMDAtMTRlMzAzOGIwZjRjfDZ8ODg3ODEyNjgx",
    "reviewSubmissionItemAppStoreVersionId": "7309944f-cbe8-4518-960c-444e6116ab46",
    "reviewSubmissionItemState": "READY_FOR_REVIEW",
    "buildId": "827fa5b9-6994-41eb-bc75-ab3ca469a96f",
    "buildVersion": expected_version,
    "buildProcessingState": "VALID",
    "screenshotSetId": "f37ecb51-c96e-451d-9b29-20d86d7f118e",
    "screenshotDisplayType": "APP_DESKTOP",
    "screenshotCount": 4,
    "screenshotIds": [
        "ff2cbccb-ec2f-4847-835d-5547c964a979",
        "b1a6690c-4303-4b0d-87e7-c6345f8a65d3",
        "e844bca6-e0c6-44cd-86ba-25719cb2c5f9",
        "d6cb623a-1435-4488-a793-59a6d9efe327",
    ],
    "screenshotDeliveryStates": ["COMPLETE", "COMPLETE", "COMPLETE", "COMPLETE"],
}


def reject():
    raise SystemExit(1)


def git_text(*args):
    try:
        return subprocess.check_output(["git", *args], text=True, stderr=subprocess.DEVNULL).strip()
    except (OSError, subprocess.CalledProcessError):
        return ""


def file_bytes(path):
    if policy_source_commit:
        try:
            return subprocess.check_output(
                ["git", "show", f"{policy_source_commit}:{path}"],
                stderr=subprocess.DEVNULL,
            )
        except (OSError, subprocess.CalledProcessError):
            print(
                f"app store waiver policy source unavailable: {policy_source_commit}:{path}",
                file=sys.stderr,
            )
            reject()
    return Path(path).read_bytes()


def release_policy_hash(path):
    text = file_bytes(path).decode("utf-8")
    pattern = re.compile(r'("scripts/release-policy\.sh":\s*")[0-9a-f]{64}(")')
    text = pattern.sub(lambda match: match.group(1) + "<release-policy-self-sha256>" + match.group(2), text, count=1)
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def file_hash(path):
    if path == "scripts/release-policy.sh":
        return release_policy_hash(path)
    return hashlib.sha256(file_bytes(path)).hexdigest()


if version != expected_version:
    reject()
if mode not in {"pr", "main"}:
    reject()
if base_ref not in {"main", "origin/main", "refs/heads/main"}:
    reject()

repository = os.environ.get("GITHUB_REPOSITORY")
if repository and repository != "ourostack/ouro-md":
    reject()

event = os.environ.get("GITHUB_EVENT_NAME")
if mode == "pr":
    if event and event not in {"pull_request", "pull_request_target"}:
        reject()
    branch = os.environ.get("GITHUB_HEAD_REF") or git_text("rev-parse", "--abbrev-ref", "HEAD")
    if branch != expected_branch:
        reject()
    github_ref = os.environ.get("GITHUB_REF", "")
    if github_ref.startswith("refs/pull/") and github_ref != "refs/pull/103/merge":
        reject()
else:
    if event and event != "push":
        reject()
    ref_name = os.environ.get("GITHUB_REF_NAME") or git_text("rev-parse", "--abbrev-ref", "HEAD")
    if event and ref_name != "main":
        reject()

actual_relevant_paths = {line for line in relevant_blob.splitlines() if line}
if actual_relevant_paths != expected_relevant_paths:
    reject()

for path, expected_hash in expected_hashes.items():
    try:
        actual_hash = file_hash(path)
    except OSError:
        reject()
    if actual_hash != expected_hash:
        reject()

try:
    data = json.loads(file_bytes(str(expected_evidence_path)).decode("utf-8"))
except (OSError, json.JSONDecodeError):
    reject()

for key, expected_value in expected_evidence.items():
    if data.get(key) != expected_value:
        reject()

try:
    captured_at = datetime.fromisoformat(str(data["capturedAt"]).replace("Z", "+00:00"))
except (KeyError, TypeError, ValueError):
    reject()
try:
    policy_now = datetime.fromisoformat(policy_now_override.replace("Z", "+00:00")) if policy_now_override else datetime.now(timezone.utc)
except ValueError:
    reject()
if policy_now - captured_at > timedelta(days=14):
    reject()

print(expected_evidence_path)
PY
}

stream_has_needle() {
  local needle="$1"
  if command -v rg >/dev/null 2>&1; then
    LC_ALL=C rg -a -i -q -- "$needle"
  else
    LC_ALL=C grep -a -i -q -- "$needle"
  fi
}

content_paths_with_needle() {
  local path="$1"
  local needle="$2"

  if command -v rg >/dev/null 2>&1; then
    rg -l -a -i --hidden --no-ignore --no-messages --glob '!.git/**' -- "$needle" "$path"
    return
  fi

  python3 - "$needle" "$path" <<'PY'
import os
import sys

needle = sys.argv[1].encode("utf-8").lower()
root = sys.argv[2]
matches = []

def contains_needle(path):
    try:
        with open(path, "rb") as fh:
            return needle in fh.read().lower()
    except OSError:
        return False

if os.path.isdir(root):
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [name for name in dirnames if name != ".git"]
        for filename in filenames:
            path = os.path.join(dirpath, filename)
            if contains_needle(path):
                matches.append(path)
else:
    if contains_needle(root):
        matches.append(root)

for match in matches:
    print(match)
sys.exit(0 if matches else 1)
PY
}

release_list_json() {
  local repo="$1"
  local json
  if command -v gh >/dev/null 2>&1 \
    && json="$(gh release list --repo "$repo" --limit 100 --json tagName,isDraft,isPrerelease,isLatest 2>/dev/null)" \
    && printf '%s' "$json" | json_valid; then
    printf '%s\n' "$json"
    return 0
  fi

  release_list_rest_json "$repo"
}

json_valid() {
  python3 -c 'import json, sys; json.load(sys.stdin)' >/dev/null 2>&1
}

github_api_get() {
  local url="$1"
  local token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
  local args=(-fsSL -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28")
  if [[ -n "$token" ]]; then
    if curl "${args[@]}" -H "Authorization: Bearer $token" "$url"; then
      return 0
    fi
  fi
  curl "${args[@]}" "$url"
}

github_repo_api_url() {
  local repo="$1"
  [[ "$repo" == */* ]] || return 2
  printf 'https://api.github.com/repos/%s' "$repo"
}

url_encode() {
  python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"
}

release_list_rest_json() {
  local repo="$1"
  local api
  api="$(github_repo_api_url "$repo")" || return $?
  github_api_get "$api/releases?per_page=100" | python3 -c '
import json
import sys

releases = json.load(sys.stdin)
print(json.dumps([
    {
        "tagName": release.get("tag_name", ""),
        "isDraft": bool(release.get("draft")),
        "isPrerelease": bool(release.get("prerelease")),
        "isLatest": False,
    }
    for release in releases
]))
'
}

first_stable_release_tag() {
  python3 -c '
import json
import sys

for release in json.load(sys.stdin):
    if not release.get("isDraft") and not release.get("isPrerelease"):
        print(release.get("tagName", ""))
        sys.exit(0)
' 
}

release_list_has_tag() {
  local tag="$1"
  python3 -c '
import json
import sys

tag = sys.argv[1]
for release in json.load(sys.stdin):
    # A draft is what a publish that was stopped partway leaves behind, not a release.
    if release.get("tagName") == tag and not release.get("isDraft"):
        sys.exit(0)
sys.exit(1)
' "$tag"
}

release_view_json() {
  local repo="$1"
  local tag="$2"
  local json
  if command -v gh >/dev/null 2>&1 \
    && json="$(gh release view "$tag" --repo "$repo" --json tagName,targetCommitish,url 2>/dev/null)" \
    && printf '%s' "$json" | json_valid; then
    printf '%s\n' "$json"
    return 0
  fi

  release_view_rest_json "$repo" "$tag"
}

release_view_rest_json() {
  local repo="$1"
  local tag="$2"
  local api encoded_tag
  api="$(github_repo_api_url "$repo")" || return $?
  encoded_tag="$(url_encode "$tag")"
  github_api_get "$api/releases/tags/$encoded_tag" | python3 -c '
import json
import sys

release = json.load(sys.stdin)
print(json.dumps({
    "tagName": release.get("tag_name", ""),
    "targetCommitish": release.get("target_commitish", ""),
    "url": release.get("html_url", ""),
    "isPrerelease": bool(release.get("prerelease")),
}))
'
}

latest_release_json() {
  local repo="$1"
  local list_json tag
  list_json="$(release_list_json "$repo")" || return $?
  tag="$(printf '%s' "$list_json" | first_stable_release_tag)"
  [[ -n "$tag" ]] || return 3
  release_view_json "$repo" "$tag"
}

release_json_for_version() {
  local repo="$1"
  local version="$2"
  release_view_json "$repo" "v${version}"
}

resolve_commit() {
  git rev-parse --verify --quiet "$1" 2>/dev/null \
    || git rev-parse --verify --quiet "$1^{commit}" 2>/dev/null \
    || printf '%s\n' "$1"
}

resolve_pr_base_ref() {
  local base_ref="$1"
  local candidate="$base_ref"
  local fetch_branch=""

  case "$base_ref" in
    origin/*)
      candidate="$base_ref"
      fetch_branch="${base_ref#origin/}"
      ;;
    refs/remotes/origin/*)
      candidate="$base_ref"
      fetch_branch="${base_ref#refs/remotes/origin/}"
      ;;
    refs/heads/*)
      fetch_branch="${base_ref#refs/heads/}"
      candidate="origin/$fetch_branch"
      ;;
    refs/*)
      candidate="$base_ref"
      ;;
    *)
      if [[ "$base_ref" =~ ^[0-9a-fA-F]{7,40}$ ]]; then
        candidate="$base_ref"
      else
        fetch_branch="$base_ref"
        candidate="origin/$fetch_branch"
      fi
      ;;
  esac

  if [[ -n "$fetch_branch" ]]; then
    git fetch --no-tags origin "$fetch_branch" >/dev/null 2>&1 || true
  fi

  if git rev-parse --verify --quiet "$candidate^{commit}" >/dev/null; then
    printf '%s\n' "$candidate"
    return 0
  fi
  if [[ "$candidate" != "$base_ref" ]] && git rev-parse --verify --quiet "$base_ref^{commit}" >/dev/null; then
    printf '%s\n' "$base_ref"
    return 0
  fi

  fail "could not resolve PR base ref '$base_ref' (tried '$candidate')"
}

# Prints the version where this branch left its base. In CI that is the main the pull request was merged with for the run.
version_before_pr() {
  local resolved_base fork
  resolved_base="$(resolve_pr_base_ref "$1")" || return 1
  fork="$(git merge-base "$resolved_base" HEAD)" || return 1
  git show "$fork:Sources/OuroMDCore/OuroMDRelease.swift" | sed -n 's/.*static let version = "\([^"]*\)".*/\1/p' | head -1
}

changed_files_for_pr() {
  local base_ref="$1"
  local resolved_base committed
  if ! resolved_base="$(resolve_pr_base_ref "$base_ref")"; then
    return 1
  fi
  if ! git merge-base "$resolved_base" HEAD >/dev/null 2>&1; then
    echo "error: could not compute merge base between '$resolved_base' and HEAD" >&2
    return 1
  fi
  if ! committed="$(git diff --name-only "$resolved_base"...HEAD)"; then
    echo "error: could not diff PR base '$resolved_base' against HEAD" >&2
    return 1
  fi
  {
    printf '%s\n' "$committed"
    git diff --name-only
    git diff --cached --name-only
  } | sort -u
}

changed_files_since() {
  local base="$1"
  {
    git diff --name-only "$base"...HEAD 2>/dev/null || git diff --name-only "$base" HEAD
    git diff --name-only
    git diff --cached --name-only
  } | sort -u
}

# --allow-overtaken is for main's CI only: it passes a commit that a newer release already contains (#444). Never give it
# to release.yml, where this check stops an old run from publishing over a newer release.
freshness_mode() {
  local allow_overtaken=false
  local mode="auto"
  local base_ref="${GITHUB_BASE_REF:-main}"
  local repo="${GITHUB_REPOSITORY:-$repo_default}"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --mode) mode="${2:-}"; shift 2 ;;
      --base-ref) base_ref="${2:-}"; shift 2 ;;
      --repo) repo="${2:-}"; shift 2 ;;
      --allow-overtaken) allow_overtaken=true; shift ;;
      *) usage ;;
    esac
  done

  [[ "$mode" =~ ^(auto|pr|main)$ ]] || usage
  [[ -n "$base_ref" ]] || fail "--base-ref must not be empty"

  if [[ "$mode" == "auto" ]]; then
    case "${GITHUB_EVENT_NAME:-}" in
      pull_request|pull_request_target) mode="pr" ;;
      push) mode="main" ;;
      *) mode="pr" ;;
    esac
  fi

  local version
  version="$(current_version)"

  local latest_json latest_status latest_tag latest_version
  set +e
  latest_json="$(latest_release_json "$repo")"
  latest_status=$?
  set -e
  if [[ "$latest_status" != "0" ]]; then
    if [[ "$latest_status" != "3" ]]; then
      fail "could not read latest release for $repo"
    fi
    echo "release freshness: no published releases found for $repo; allowing $version"
    return 0
  fi
  latest_tag="$(printf '%s' "$latest_json" | json_get tagName)"
  latest_version="$(strip_v "$latest_tag")"

  if semver_lt "$version" "$latest_version"; then
    if [[ "$mode" == "main" && "$allow_overtaken" == "true" ]]; then
      # The release can come out just after this checkout, so fetch its tag if it isn't here.
      git rev-parse --verify --quiet "refs/tags/${latest_tag}" >/dev/null \
        || git fetch --quiet origin "refs/tags/${latest_tag}:refs/tags/${latest_tag}" || true
      local release_sha shallow ancestry_status
      release_sha="$(git rev-parse --verify --quiet "refs/tags/${latest_tag}^{commit}")" \
        || fail "could not resolve latest release tag $latest_tag to a commit"
      shallow="$(git rev-parse --is-shallow-repository)" \
        || fail "could not determine whether release history is shallow"
      [[ "$shallow" == "false" ]] || fail "cannot check release ancestry with shallow history"
      if git merge-base --is-ancestor HEAD "$release_sha"; then
        echo "release freshness: latest release $latest_tag already contains this commit"
        return 0
      else
        ancestry_status=$?
        [[ "$ancestry_status" == "1" ]] || fail "could not check ancestry of latest release $latest_tag"
      fi
    fi
    if [[ "$mode" == "pr" ]]; then
      # A release came out while this pull request waited for its checks (#528). It has to catch up with main before it
      # merges, and that brings main's version. One that lowers the version itself still stops here.
      local before
      before="$(version_before_pr "$base_ref")" || fail "could not read the version this pull request started from"
      if [[ "$version" == "$before" ]]; then
        echo "release freshness: $latest_tag came out while this waited; catching up with $base_ref brings its version"
        return 0
      fi
    fi
    fail "source version $version is older than latest published release $latest_tag"
  fi

  if [[ "$mode" == "pr" ]]; then
    local changed relevant
    if ! changed="$(changed_files_for_pr "$base_ref")"; then
      exit 1
    fi
    relevant="$(printf '%s\n' "$changed" | filter_release_relevant || true)"
    if [[ -z "$relevant" ]]; then
      echo "release freshness: no app/release-affecting paths changed"
      return 0
    fi
    if semver_gt "$version" "$latest_version"; then
      echo "release freshness: $version is newer than latest release $latest_tag"
      return 0
    fi
    local app_store_resubmission_evidence
    if app_store_resubmission_evidence="$(app_store_resubmission_evidence_allows_same_version "$version" "$mode" "$base_ref" "$relevant")"; then
      echo "release freshness: $version matches latest release $latest_tag, allowed by App Store resubmission evidence $app_store_resubmission_evidence"
      return 0
    fi
    # Not a failure either: another change can release under this number while a pull request waits for its checks
    # (#344). Once this merges, .github/workflows/next-version.yml gives it the next version, as it does on main.
    echo "release freshness: $latest_tag is already out, so once this merges the Next version workflow gives it the next version"
    return 0
  fi

  local release_list current_json
  release_list="$(release_list_json "$repo")" || fail "could not list releases for $repo"
  if ! printf '%s' "$release_list" | release_list_has_tag "v${version}"; then
    echo "release freshness: v$version does not exist yet; release workflow may publish it"
    return 0
  fi
  current_json="$(release_json_for_version "$repo" "$version")" || fail "could not read release v$version for $repo"

  local target target_sha head_sha changed relevant
  target="$(printf '%s' "$current_json" | json_get targetCommitish)"
  target_sha="$(resolve_commit "$target")"
  head_sha="$(git rev-parse HEAD)"
  if [[ "$target_sha" == "$head_sha" ]]; then
    echo "release freshness: v$version already points at this commit"
    return 0
  fi

  changed="$(changed_files_since "$target_sha")"
  relevant="$(printf '%s\n' "$changed" | filter_release_relevant || true)"
  if [[ -z "$relevant" ]]; then
    echo "release freshness: v$version exists at $target_sha, but no app/release-affecting paths changed"
    return 0
  fi
  local app_store_resubmission_evidence
  if app_store_resubmission_evidence="$(app_store_resubmission_evidence_allows_same_version "$version" "$mode" "$base_ref" "$relevant")"; then
    echo "release freshness: v$version exists at $target_sha, allowed by App Store resubmission evidence $app_store_resubmission_evidence"
    return 0
  fi

  # Not a failure: a change that merges while a release is running ends up here with nobody at fault, and
  # .github/workflows/next-version.yml opens the pull request that gives it the next version.
  main_needs_version=true
  printf '%s\n' "$relevant" >&2
  echo "release freshness: v$version already exists at $target_sha, so these changes wait for the next version; the Next version workflow opens its pull request"
}

# Prints true when main holds app changes under a version that is already released, and false otherwise.
needs_version_mode() {
  main_needs_version=false
  freshness_mode --mode main "$@" >&2
  printf '%s\n' "$main_needs_version"
}

next_patch() {
  local major minor patch
  IFS=. read -r major minor patch <<< "$1"
  printf '%s.%s.%s\n' "$major" "$minor" "$((patch + 1))"
}

# Replays #313 in a scratch copy: a release is published from one commit while an app change merges behind it.
selftest_needs_version_mode() {
  local tmp
  tmp="$(mktemp -d)"
  (
    trap 'rm -rf "$tmp"' EXIT
    # The checks below run what ci.yml runs, on pull requests and on main.
    grep -q 'run: ./scripts/release-policy.sh freshness --allow-overtaken$' .github/workflows/ci.yml \
      || fail "needs-version selftest: ci.yml must pass --allow-overtaken, or a newer release turns main red (#444)"
    version="$(current_version)"
    mkdir "$tmp/bin" "$tmp/repo"
    cp -R README.md make-app.sh scripts Sources distribution "$tmp/repo/"
    cd "$tmp/repo"
    git init -q
    commit() {
      git add -A
      git -c user.name=selftest -c user.email=selftest@example.test -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm "$1"
    }
    expect() {
      local got
      got="$(PATH="$tmp/bin:$PATH" ./scripts/release-policy.sh needs-version --repo ourostack/ouro-md 2>"$tmp/log")" \
        || { cat "$tmp/log" >&2; fail "needs-version selftest: $1: the command failed"; }
      [[ "$got" == "$2" ]] || { cat "$tmp/log" >&2; fail "needs-version selftest: $1: got '$got', want '$2'"; }
    }
    commit released
    released="$(git rev-parse HEAD)"
    cat > "$tmp/bin/gh" <<SH
#!/usr/bin/env bash
case "\$1 \$2" in
  "release list") cat "$tmp/releases.json" ;;
  "release view") printf '{"tagName":"%s","targetCommitish":"%s","url":"https://example.test"}\n' "\$3" "$released" ;;
  *) exit 1 ;;
esac
SH
    chmod +x "$tmp/bin/gh"

    # The app change merges first, while the release of the commit before it is still running.
    echo '// changed' >> Sources/OuroMD/main.swift
    commit "an app change"
    printf '[{"tagName":"v0.0.1","isDraft":false,"isPrerelease":false}]\n' > "$tmp/releases.json"
    expect "while the release is running" false

    # The release is published, so the app change has no version of its own.
    printf '[{"tagName":"v%s","isDraft":false,"isPrerelease":false}]\n' "$version" > "$tmp/releases.json"
    expect "an app change after the released commit" true
    PATH="$tmp/bin:$PATH" ./scripts/release-policy.sh freshness --mode main --repo ourostack/ouro-md >/dev/null 2>&1 \
      || fail "needs-version selftest: main must stay green while the next version is on its way"

    # A pull request whose number was released while it waited passes too (#344), and so does one that later releases have
    # passed (#528). One that goes back a version doesn't.
    pr_check() { PATH="$tmp/bin:$PATH" ./scripts/release-policy.sh freshness --mode pr --base-ref "$released" --allow-overtaken --repo ourostack/ouro-md >"$tmp/log" 2>&1; }
    pr_check || { cat "$tmp/log" >&2; fail "needs-version selftest: a pull request under the released version must pass"; }
    grep -q 'Next version workflow gives it' "$tmp/log" \
      || { cat "$tmp/log" >&2; fail "needs-version selftest: the pull request check must say who raises the version"; }
    printf '[{"tagName":"v999.0.0","isDraft":false,"isPrerelease":false}]\n' > "$tmp/releases.json"
    pr_check || { cat "$tmp/log" >&2; fail "needs-version selftest: a pull request that waited through a release must pass"; }
    grep -q 'came out while this waited' "$tmp/log" \
      || { cat "$tmp/log" >&2; fail "needs-version selftest: the pull request check must say a release came out meanwhile"; }
    waited="$(git rev-parse HEAD)"
    # README carries the version too, and the two have to match.
    lower="0.0.1"
    for file in Sources/OuroMDCore/OuroMDRelease.swift README.md distribution/apple-distribution.json; do
      LC_ALL=C sed "s/${version//./\\.}/$lower/g" "$file" > "$tmp/lowered" && cat "$tmp/lowered" > "$file"
    done
    commit "a pull request that lowers the version"
    if pr_check; then fail "needs-version selftest: a pull request that lowers the version must fail"; fi
    grep -q "source version $lower is older than latest published release" "$tmp/log" \
      || { cat "$tmp/log" >&2; fail "needs-version selftest: expected the lowered version's error"; }
    git checkout -q --detach "$waited"

    # What ci.yml runs on a push to main. The scratch repository has no Actions event of its own.
    main_check() { GITHUB_EVENT_NAME=push PATH="$tmp/bin:$PATH" ./scripts/release-policy.sh freshness --allow-overtaken --repo ourostack/ouro-md >"$tmp/log" 2>&1; }
    release_check() { PATH="$tmp/bin:$PATH" ./scripts/release-policy.sh freshness --mode main --repo ourostack/ouro-md >"$tmp/log" 2>&1; }
    older="$(git rev-parse HEAD)"
    git -c user.name=selftest -c user.email=selftest@example.test -c commit.gpgsign=false commit -q --allow-empty -m "later release"
    git -c user.name=selftest -c user.email=selftest@example.test tag -a v999.0.0 -m "later release"
    git checkout -q --detach "$older"
    main_check || { cat "$tmp/log" >&2; fail "needs-version selftest: a commit contained in a newer release must pass"; }
    if release_check; then fail "needs-version selftest: a release run must not publish over a newer release"; fi
    grep -q 'is older than latest published release' "$tmp/log" \
      || { cat "$tmp/log" >&2; fail "needs-version selftest: expected the release run's older-version error"; }
    git clone -q --no-tags "file://$tmp/repo" "$tmp/early"
    (cd "$tmp/early" && main_check) \
      || { cat "$tmp/log" >&2; fail "needs-version selftest: a release tagged after the checkout must be fetched"; }

    git checkout -q --detach v999.0.0
    git -c user.name=selftest -c user.email=selftest@example.test -c commit.gpgsign=false commit -q --allow-empty -m "after release"
    if main_check; then fail "needs-version selftest: an older version after the release must fail"; fi
    grep -q 'source version .* is older than latest published release' "$tmp/log" \
      || { cat "$tmp/log" >&2; fail "needs-version selftest: expected an older-version error"; }

    git tag -d v999.0.0 >/dev/null
    if main_check; then fail "needs-version selftest: a missing release tag must fail"; fi
    grep -q 'could not resolve latest release tag' "$tmp/log" \
      || { cat "$tmp/log" >&2; fail "needs-version selftest: expected a missing-tag error"; }

    git tag v999.0.0 HEAD^
    git clone -q --depth 1 --branch v999.0.0 "file://$tmp/repo" "$tmp/shallow"
    if (cd "$tmp/shallow" && main_check); then fail "needs-version selftest: shallow release history must fail"; fi
    grep -q 'shallow' "$tmp/log" \
      || { cat "$tmp/log" >&2; fail "needs-version selftest: expected a shallow-history error"; }

    git checkout -q --detach "$older"
    printf '[{"tagName":"v%s","isDraft":false,"isPrerelease":false}]\n' "$version" > "$tmp/releases.json"

    # The bump that Next version makes settles it.
    ./scripts/bump-version.sh "$(./scripts/release-policy.sh next-patch)" >/dev/null
    commit "next version"
    expect "after the bump" false

    git checkout -q "$released"
    echo changed >> README.md
    commit "a change to docs"
    expect "docs only after the released commit" false
  )
  echo "needs-version selftest ok"
}

scan_path() {
  local path="$1"
  local needle
  needle="$(printf '\x74\x79\x70\x6f\x72\x61')"

  [[ -e "$path" ]] || fail "scan path not found: $path"

  local failed=0
  if [[ -f "$path" && "$path" == *.zip ]]; then
    if ! unzip -tqq "$path" >/dev/null 2>&1; then
      echo "zip archive is unreadable or malformed: $path" >&2
      failed=1
    fi
    if unzip -p "$path" 2>/dev/null | stream_has_needle "$needle"; then
      echo "forbidden legacy brand token found inside zip: $path" >&2
      failed=1
    fi
    if unzip -Z1 "$path" 2>/dev/null | stream_has_needle "$needle"; then
      echo "forbidden legacy brand token found in zip filename: $path" >&2
      failed=1
    fi
  else
    if content_paths_with_needle "$path" "$needle"; then
      failed=1
    fi
  fi

  if [[ -d "$path" ]]; then
    if find "$path" -path '*/.git' -prune -o -iname "*$needle*" -print | grep -q .; then
      find "$path" -path '*/.git' -prune -o -iname "*$needle*" -print >&2
      failed=1
    fi
  else
    local name
    name="$(basename "$path")"
    if printf '%s\n' "$name" | stream_has_needle "$needle"; then
      echo "forbidden legacy brand token found in filename: $path" >&2
      failed=1
    fi
  fi

  return "$failed"
}

scan_mode() {
  local paths=("$@")
  if [[ "${#paths[@]}" -eq 0 ]]; then
    paths=(".")
  fi

  local failed=0
  local path
  for path in "${paths[@]}"; do
    if ! scan_path "$path"; then
      failed=1
    fi
  done

  if [[ "$failed" == "1" ]]; then
    fail "artifact policy scan failed"
  fi
  echo "release policy scan ok"
}

selftest_pr_base_mode() {
  mkdir -p .build

  local ref
  for ref in main origin/main refs/heads/main refs/remotes/origin/main; do
    changed_files_for_pr "$ref" >/dev/null \
      || fail "PR base selftest failed to resolve '$ref'"
  done

  local missing="origin/__ouro-md-missing-pr-base"
  if changed_files_for_pr "$missing" >/dev/null 2>.build/ouro-release-policy-selftest.err; then
    fail "PR base selftest unexpectedly resolved missing ref '$missing'"
  fi

  echo "release policy PR base selftest ok"
}

selftest_release_api_fallback_mode() {
  local tmp old_path release_list release_json target
  tmp="$(mktemp -d /tmp/ouro-md-release-api-fallback.XXXXXX)"
  old_path="$PATH"
  trap 'PATH="$old_path"; rm -rf "$tmp"' RETURN

  cat > "$tmp/gh" <<'SH'
#!/usr/bin/env bash
printf 'invalid character '\''d'\'' after object key\n' >&2
exit 1
SH
  cat > "$tmp/curl" <<'SH'
#!/usr/bin/env bash
url=""
had_auth=0
for arg in "$@"; do
  case "$arg" in
    "Authorization: Bearer stale-token") had_auth=1 ;;
    https://api.github.com/*) url="$arg" ;;
  esac
done
if [[ "$had_auth" == "1" ]]; then
  exit 22
fi

case "$url" in
  https://api.github.com/repos/ourostack/ouro-md/releases?per_page=100)
    cat <<'JSON'
[
  {"tag_name":"v9.9.9","draft":false,"prerelease":false,"target_commitish":"stable-sha","html_url":"https://example.test/stable"},
  {"tag_name":"v9.9.10-beta.1","draft":false,"prerelease":true,"target_commitish":"beta-sha","html_url":"https://example.test/beta"}
]
JSON
    ;;
  https://api.github.com/repos/ourostack/ouro-md/releases/tags/v9.9.9)
    cat <<'JSON'
{"tag_name":"v9.9.9","draft":false,"prerelease":false,"target_commitish":"stable-sha","html_url":"https://example.test/stable"}
JSON
    ;;
  *)
    printf 'unexpected curl URL: %s\n' "$url" >&2
    exit 22
    ;;
esac
SH
  chmod +x "$tmp/gh" "$tmp/curl"
  PATH="$tmp:$PATH"
  GH_TOKEN=stale-token

  release_list="$(release_list_json "ourostack/ouro-md")" \
    || fail "release API fallback selftest could not list releases"
  printf '%s' "$release_list" | release_list_has_tag "v9.9.9" \
    || fail "release API fallback selftest did not surface v9.9.9"
  [[ "$(printf '%s' "$release_list" | first_stable_release_tag)" == "v9.9.9" ]] \
    || fail "release API fallback selftest did not preserve stable release ordering"

  release_json="$(release_view_json "ourostack/ouro-md" "v9.9.9")" \
    || fail "release API fallback selftest could not view release"
  target="$(printf '%s' "$release_json" | json_get targetCommitish)"
  [[ "$target" == "stable-sha" ]] \
    || fail "release API fallback selftest targetCommitish was $target"

  echo "release API fallback selftest ok"
}

# Locks the release_relevant_path classifier so the "test-only changes don't gate
# a release" narrowing can't silently regress (e.g. a reordered case statement, or
# a dropped exclusion, would quietly bring the churn back).
selftest_paths_mode() {
  local must_gate=(
    Sources/OuroMD/Themes.swift
    Sources/OuroMD/AppDelegate.swift
    Sources/OuroMD/main.swift
    Sources/OuroMDCore/OuroMDRelease.swift
    Sources/OuroMD/web/bridge.js
    make-app.sh
    scripts/lib/app-version.sh
    scripts/check-shell-dependency.sh
    scripts/check-shell-boundary.sh
    scripts/shell-boundary-allowlist.txt
    scripts/prepare-ci-signing-assets.sh
    scripts/sign-notarize-app.sh
    scripts/verify-release-version.sh
    scripts/release-policy.sh
  )
  local must_skip=(
    Sources/OuroMD/TableWrapTest.swift
    Sources/OuroMD/RenderProbe.swift
    Sources/OuroMD/PerformanceProbe.swift
    Sources/OuroMD/Snapshot.swift
    Sources/OuroMD/RoundTrip.swift
    Sources/OuroMD/HeadlessHarness.swift
    scripts/run-native-scenarios.sh
    scripts/swift-test-budget.sh
    Tests/OuroMDTests/Example.swift
    README.md
  )
  local p
  for p in "${must_gate[@]}"; do
    release_relevant_path "$p" || fail "paths selftest: '$p' should gate a release but doesn't"
  done
  for p in "${must_skip[@]}"; do
    ! release_relevant_path "$p" || fail "paths selftest: '$p' should NOT gate a release but does"
  done
  echo "release policy paths selftest ok"
}

selftest_app_store_resubmission_mode() {
  local expected_relevant missing_relevant extra_relevant selftest_now
  expected_relevant="$(cat <<'EOF'
Sources/OuroMD/AppInfoView.swift
Sources/OuroMD/CLI.swift
Sources/OuroMD/OuroMDShellContract.swift
Sources/OuroMD/Welcome.swift
Sources/OuroMDCore/OuroMDRelease.swift
scripts/package-app-store.sh
scripts/pr-preflight.sh
scripts/release-policy.sh
EOF
)"
  missing_relevant="$(printf '%s\n' "$expected_relevant" | grep -v '^scripts/package-app-store.sh$')"
  extra_relevant="$(printf '%s\nResources/Fake.swift\n' "$expected_relevant")"
  selftest_now="2026-07-09T12:00:00Z"
  # The waiver's hashes were pinned at the v0.9.84 baseline. Read that immutable
  # tree so later legitimate release bumps do not invalidate the selftest.
  waiver_source_commit="c6d3bca7e2e5bcde79d24dc4c229fe05e0cdd691"

  OURO_APP_STORE_WAIVER_SOURCE_COMMIT="$waiver_source_commit" GITHUB_REPOSITORY="ourostack/ouro-md" \
    GITHUB_EVENT_NAME="pull_request" \
    GITHUB_HEAD_REF="worker/app-store-spam-rejection" \
    GITHUB_REF="refs/pull/103/merge" \
    app_store_resubmission_evidence_allows_same_version "0.9.80" "pr" "origin/main" "$expected_relevant" "$selftest_now" >/dev/null \
    || fail "app store resubmission selftest did not accept the exact PR #103 waiver"

  local unavailable_output
  if unavailable_output="$(OURO_APP_STORE_WAIVER_SOURCE_COMMIT="missing-baseline" GITHUB_REPOSITORY="ourostack/ouro-md" \
    GITHUB_EVENT_NAME="pull_request" \
    GITHUB_HEAD_REF="worker/app-store-spam-rejection" \
    GITHUB_REF="refs/pull/103/merge" \
    app_store_resubmission_evidence_allows_same_version "0.9.80" "pr" "origin/main" "$expected_relevant" "$selftest_now" 2>&1)"; then
    fail "app store resubmission selftest accepted an unavailable baseline"
  fi
  printf '%s' "$unavailable_output" | grep -q "app store waiver policy source unavailable: missing-baseline:" \
    || fail "app store resubmission selftest did not distinguish an unavailable baseline"

  OURO_APP_STORE_WAIVER_SOURCE_COMMIT="$waiver_source_commit" GITHUB_REPOSITORY="ourostack/ouro-md" \
    GITHUB_EVENT_NAME="push" \
    GITHUB_REF_NAME="main" \
    app_store_resubmission_evidence_allows_same_version "0.9.80" "main" "main" "$expected_relevant" "$selftest_now" >/dev/null \
    || fail "app store resubmission selftest did not accept the exact main merge waiver"

  if OURO_APP_STORE_WAIVER_SOURCE_COMMIT="$waiver_source_commit" GITHUB_REPOSITORY="ourostack/ouro-md" GITHUB_EVENT_NAME="pull_request" GITHUB_HEAD_REF="worker/app-store-spam-rejection" GITHUB_REF="refs/pull/103/merge" \
    app_store_resubmission_evidence_allows_same_version "0.9.81" "pr" "origin/main" "$expected_relevant" "$selftest_now" >/dev/null; then
    fail "app store resubmission selftest accepted the wrong version"
  fi
  if OURO_APP_STORE_WAIVER_SOURCE_COMMIT="$waiver_source_commit" GITHUB_REPOSITORY="ourostack/ouro-md" GITHUB_EVENT_NAME="pull_request" GITHUB_HEAD_REF="worker/app-store-spam-rejection" GITHUB_REF="refs/pull/103/merge" \
    app_store_resubmission_evidence_allows_same_version "0.9.80" "pr" "origin/main" "$missing_relevant" "$selftest_now" >/dev/null; then
    fail "app store resubmission selftest accepted a missing relevant path"
  fi
  if OURO_APP_STORE_WAIVER_SOURCE_COMMIT="$waiver_source_commit" GITHUB_REPOSITORY="ourostack/ouro-md" GITHUB_EVENT_NAME="pull_request" GITHUB_HEAD_REF="worker/app-store-spam-rejection" GITHUB_REF="refs/pull/103/merge" \
    app_store_resubmission_evidence_allows_same_version "0.9.80" "pr" "origin/main" "$extra_relevant" "$selftest_now" >/dev/null; then
    fail "app store resubmission selftest accepted an extra relevant path"
  fi
  if OURO_APP_STORE_WAIVER_SOURCE_COMMIT="$waiver_source_commit" GITHUB_REPOSITORY="ourostack/ouro-md" GITHUB_EVENT_NAME="pull_request" GITHUB_HEAD_REF="worker/other" GITHUB_REF="refs/pull/103/merge" \
    app_store_resubmission_evidence_allows_same_version "0.9.80" "pr" "origin/main" "$expected_relevant" "$selftest_now" >/dev/null; then
    fail "app store resubmission selftest accepted the wrong branch"
  fi
  if OURO_APP_STORE_WAIVER_SOURCE_COMMIT="$waiver_source_commit" GITHUB_REPOSITORY="someone/fork" GITHUB_EVENT_NAME="pull_request" GITHUB_HEAD_REF="worker/app-store-spam-rejection" GITHUB_REF="refs/pull/103/merge" \
    app_store_resubmission_evidence_allows_same_version "0.9.80" "pr" "origin/main" "$expected_relevant" "$selftest_now" >/dev/null; then
    fail "app store resubmission selftest accepted the wrong repository"
  fi
  if OURO_APP_STORE_WAIVER_SOURCE_COMMIT="$waiver_source_commit" GITHUB_REPOSITORY="ourostack/ouro-md" GITHUB_EVENT_NAME="pull_request" GITHUB_HEAD_REF="worker/app-store-spam-rejection" GITHUB_REF="refs/pull/103/merge" \
    app_store_resubmission_evidence_allows_same_version "0.9.80" "pr" "origin/main" "$expected_relevant" "2026-07-24T12:00:00Z" >/dev/null; then
    fail "app store resubmission selftest accepted expired evidence"
  fi

  echo "app store resubmission selftest ok"
}

selftest_package_guards_mode() {
  python3 <<'PY'
from pathlib import Path

package = Path("scripts/package-release.sh").read_text(encoding="utf-8")
app_store_package = Path("scripts/package-app-store.sh").read_text(encoding="utf-8")
make_app = Path("make-app.sh").read_text(encoding="utf-8")
app_store_check = Path("scripts/check-app-store-build.sh").read_text(encoding="utf-8")
checker = Path("scripts/check-shell-dependency.sh").read_text(encoding="utf-8")
signer = Path("scripts/sign-notarize-app.sh").read_text(encoding="utf-8")
ci_signing = Path("scripts/prepare-ci-signing-assets.sh").read_text(encoding="utf-8")
guard = "./scripts/check-shell-dependency.sh"
build = "./make-app.sh"

if guard not in package:
    raise SystemExit("package-release.sh must run scripts/check-shell-dependency.sh")
if build not in package:
    raise SystemExit("package-release.sh no longer runs make-app.sh; update this selftest")
if package.index(guard) > package.index(build):
    raise SystemExit("package-release.sh must run scripts/check-shell-dependency.sh before make-app.sh")
for needle in (
    "OURO_RELEASE_SIGNING_MODE",
    "OURO_REQUIRE_NOTARIZATION",
    "./scripts/sign-notarize-app.sh",
    '"signingMode": "${release_signing_mode}"',
    '"notarized": ${notarized}',
):
    if needle not in package:
        raise SystemExit(f"package-release.sh must contain {needle!r}")
for needle in (
    "APPLE_DEVELOPER_ID_CERTIFICATE_BASE64",
    "security import",
    "APP_STORE_CONNECT_API_KEY_BASE64",
    "GITHUB_ENV",
):
    if needle not in ci_signing:
        raise SystemExit(f"prepare-ci-signing-assets.sh must contain {needle!r}")
for needle in (
    "--options runtime",
    "xcrun notarytool submit",
    "xcrun stapler staple",
    "spctl --assess",
):
    if needle not in signer:
        raise SystemExit(f"sign-notarize-app.sh must contain {needle!r}")
for needle in (
    "--readiness",
    "OURO_APP_STORE_APP_IDENTITY",
    "OURO_APP_STORE_INSTALLER_IDENTITY",
    "APP_STORE_CONNECT_API_KEY_PATH",
    "OURO_MD_APP_STORE_ENABLE_TELEMETRY",
    "OURO_MD_TELEMETRY_DISABLED=1",
    "--p8-file-path",
    "3rd Party Mac Developer Installer: Ari Mendelow (743GT2AJ24)",
    "ITSAppUsesNonExemptEncryption",
    "bot.ouro.md",
    "app-store",
):
    if needle not in app_store_package:
        raise SystemExit(f"package-app-store.sh must contain {needle!r}")
if "ITSAppUsesNonExemptEncryption" not in make_app:
    raise SystemExit("make-app.sh must declare ITSAppUsesNonExemptEncryption")
for needle in (
    "ITSAppUsesNonExemptEncryption",
    "OuroMDPostHogHost",
):
    if needle not in app_store_check:
        raise SystemExit(f"check-app-store-build.sh must contain {needle!r}")
if "git ls-remote" in checker:
    raise SystemExit("check-shell-dependency.sh must not require every shell main commit to be pinned")
for needle in (
    "Shell CI/contract-only commits are intentionally ignored",
    "git clone --quiet --filter=blob:none --no-checkout --single-branch --branch main",
    "git -C \"$tmp\" log -n 1 --format=%H HEAD -- Package.swift Sources ':(exclude)Sources/OuroAppShellUISurfaceProbe'",
    "git -C \"$tmp\" merge-base --is-ancestor \"$package_revision\" \"$resolved_revision\"",
    "latest package-relevant",
    "has no newer package-relevant shell changes",
):
    if needle not in checker:
        raise SystemExit(f"check-shell-dependency.sh must contain {needle!r}")

workflow = Path(".github/workflows/release.yml").read_text(encoding="utf-8")
for path in (
    "scripts/check-shell-dependency.sh",
    "scripts/check-shell-boundary.sh",
    "scripts/shell-boundary-allowlist.txt",
    "scripts/lib/app-version.sh",
    "scripts/prepare-ci-signing-assets.sh",
    "scripts/sign-notarize-app.sh",
):
    if path not in workflow:
        raise SystemExit(f"release.yml must treat {path} as release-path input")

ci = Path(".github/workflows/ci.yml").read_text(encoding="utf-8")
preflight = Path("scripts/pr-preflight.sh").read_text(encoding="utf-8")
surfaces = (
    (
        "ci.yml",
        ci,
        "run: ./scripts/check-shell-boundary.sh --selftest",
        "run: ./scripts/check-shell-boundary.sh",
        "run: ./scripts/release-policy.sh selftest-release-api-fallback",
        "run: ./scripts/release-policy.sh selftest-app-store-resubmission",
    ),
    (
        "pr-preflight.sh",
        preflight,
        "./scripts/check-shell-boundary.sh --selftest",
        "./scripts/check-shell-boundary.sh",
        "./scripts/release-policy.sh selftest-release-api-fallback",
        "./scripts/release-policy.sh selftest-app-store-resubmission",
    ),
)
for surface, text, selftest_line, scan_line, release_api_line, app_store_resubmission_line in surfaces:
    lines = {line.strip() for line in text.splitlines()}
    if selftest_line not in lines:
        raise SystemExit(f"{surface} must run {selftest_line}")
    if scan_line not in lines:
        raise SystemExit(f"{surface} must run {scan_line}")
    if release_api_line not in lines:
        raise SystemExit(f"{surface} must run {release_api_line}")
    if app_store_resubmission_line not in lines:
        raise SystemExit(f"{surface} must run {app_store_resubmission_line}")
PY
  selftest_release_layout
  selftest_release_state
  echo "release package guard selftest ok"
}

selftest_harness_policy_mode() {
  bash -n scripts/check-shipped-harness-policy.sh
  ./scripts/check-shipped-harness-policy.sh
  echo "harness policy selftest ok"
}

selftest_vditor_vendor_mode() {
  bash -n scripts/check-vditor-vendor.sh
  ./scripts/check-vditor-vendor.sh
  echo "vditor vendor selftest ok"
}

selftest_shell_dependency_watch_mode() {
  bash -n scripts/refresh-shell-dependency.sh
  python3 <<'PY'
from pathlib import Path
import re

watch = Path(".github/workflows/shell-dependency-watch.yml").read_text(encoding="utf-8")
version = Path(".github/workflows/next-version.yml").read_text(encoding="utf-8")
refresh = Path("scripts/refresh-shell-dependency.sh").read_text(encoding="utf-8")

for name, workflow in (("shell-dependency-watch.yml", watch), ("next-version.yml", version)):
    for needle in (
        "actions/create-github-app-token@v2",
        "secrets.OURO_CURRENT_PRIVATE_KEY",
        "token: ${{ steps.app-token.outputs.token }}",
        "GH_TOKEN: ${{ steps.app-token.outputs.token }}",
        "./scripts/automation-pr.sh publish",
    ):
        if needle not in workflow:
            raise SystemExit(f"{name} must contain {needle!r}")
    if re.search(r"\bgh pr\b", workflow):
        raise SystemExit(f"{name} must reach pull requests through automation-pr.sh, which never touches a fork's")
for needle in (
    "schedule:",
    "./scripts/check-shell-dependency.sh",
    "./scripts/refresh-shell-dependency.sh",
    # bump-version.sh moves the version in the distribution manifest too; leaving it out fails the release checks.
    "git add Package.resolved README.md Sources/OuroMDCore/OuroMDRelease.swift distribution/apple-distribution.json",
):
    if needle not in watch:
        raise SystemExit(f"shell-dependency-watch.yml must contain {needle!r}")

refresh_needles = [
    "./scripts/check-shell-dependency.sh",
    "git status --porcelain",
    "non_shell_pin_snapshot",
    'swift package update "$identity"',
    "./scripts/bump-version.sh",
    "releaseHighlights",
    "./scripts/verify-release-version.sh",
]
for needle in refresh_needles:
    if needle not in refresh:
        raise SystemExit(f"refresh-shell-dependency.sh must contain {needle!r}")
# Replacing the highlights dropped the unreleased notes the positioning tests read (#183, #196).
if re.search(r"re\.subn?\(\s*r?['\"]public static let releaseHighlights", refresh):
    raise SystemExit("refresh-shell-dependency.sh must add its highlight, not replace releaseHighlights")
PY

  # A fork's pull request from a branch of the same name must never be the one that is edited and merged.
  local tmp
  tmp="$(mktemp -d)"
  (
    trap 'rm -rf "$tmp"' EXIT
    cat > "$tmp/gh" <<'SH'
#!/usr/bin/env bash
[[ "$2" == graphql ]] && answer="{\"data\":{\"repository\":{\"pullRequest\":$FAKE_PR}}}" || answer="$FAKE_PRS"
while [[ $# -gt 0 ]]; do [[ "$1" == --jq ]] && filter="$2"; shift; done
[[ -n "${filter:-}" ]] || exit 0
printf '%s' "$answer" | jq -r "$filter"
SH
    chmod +x "$tmp/gh"
    git init -q -b main --bare "$tmp/origin.git"
    git clone -q "$tmp/origin.git" "$tmp/clone" 2>/dev/null
    cp scripts/automation-pr.sh "$tmp/"
    cd "$tmp/clone"
    commit_as() { git -c user.name=t -c user.email="$1" -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m x; }
    commit_as a@example.test && git push -q origin HEAD:main
    commit_as "41898282+github-actions[bot]@users.noreply.github.com" && git push -q origin HEAD:x
    fork='{"number":7,"isCrossRepository":true}'
    ours='{"number":8,"isCrossRepository":false}'
    got="$(PATH="$tmp:$PATH" FAKE_PRS="[$fork]" "$tmp/automation-pr.sh" find x)"
    [[ -z "$got" ]] || fail "automation-pr selftest: took a fork's pull request #$got"
    got="$(PATH="$tmp:$PATH" FAKE_PRS="[$fork,$ours]" "$tmp/automation-pr.sh" find x)"
    [[ "$got" == 8 ]] || fail "automation-pr selftest: got '$got', want this repository's #8"
    current() {
      got="$(PATH="$tmp:$PATH" FAKE_PRS="[$ours]" FAKE_PR="$2" "$tmp/automation-pr.sh" current x)"
      [[ "$got" == "$3" ]] || fail "automation-pr selftest: $1: got '$got', want $3"
    }
    armed='{"autoMergeRequest":{},"mergeable":"MERGEABLE"}'
    queued='{"autoMergeRequest":null,"isInMergeQueue":true}'
    off='{"autoMergeRequest":null,"mergeable":"MERGEABLE"}'
    current "merging itself" "$armed" true
    current "in the merge queue" "$queued" true
    current "auto-merge never turned on" "$off" false
    current "in conflict with main" '{"autoMergeRequest":{},"mergeable":"CONFLICTING"}' false
    failed='{"autoMergeRequest":{},"mergeable":"MERGEABLE","commits":{"nodes":[{"commit":{"statusCheckRollup":{"state":"FAILURE"}}}]}}'
    # The queue's own notes, one of each kind.
    notes="$(python3 -I - "$ROOT/scripts/merge-queue.py" <<'NOTES'
import json, runpy, sys
queue = runpy.run_path(sys.argv[1])
for kind in queue["NOTES"]:
    body = queue["note"](1, "abc", kind, job="j", failures="twice", url="u", why="w", reason="r")
    print(json.dumps({"autoMergeRequest": None, "mergeable": "MERGEABLE", "headRefOid": "abc",
                      "timelineItems": {"nodes": [{"reason": "failed_checks"}]},
                      "comments": {"nodes": [{"author": {"login": "github-actions", "__typename": "Bot"}, "body": body}]}}))
NOTES
)"
    removed="$(head -1 <<<"$notes" | jq -c 'del(.timelineItems)')"
    judged='{"autoMergeRequest":null,"mergeable":"MERGEABLE","timelineItems":{"nodes":[{"reason":"failed_checks"}]}}'
    current "dropped, and not judged yet" "$judged" true
    current "taken out, and not judged yet" "$(sed 's/"failed_checks"/"manual","actor":{"login":"github-actions"}/' <<<"$judged")" true
    current "taken out by a person" "$(sed 's/"failed_checks"/"manual","actor":{"login":"someone"}/' <<<"$judged")" false
    current "a stranger wrote the queue's mark" "${removed/github-actions/stranger}" false
    current "a check failed on it" "$failed" true
    current "taken out of the merge queue" "$removed" true
    current "taken out before its last push" "${removed/\"abc\"/\"def\"}" false
    # What publish does to a branch that main has moved past: $1 is where its pull request stands, $2 what HEAD says.
    published() {
      local was
      was="$(git ls-remote origin x)"
      git checkout -q --detach origin/main
      echo "$2" > version && git add version && commit_as "41898282+github-actions[bot]@users.noreply.github.com"
      PATH="$tmp:$PATH" FAKE_PRS="[$ours]" FAKE_PR="$1" "$tmp/automation-pr.sh" publish x title /dev/null >/dev/null
      if [[ "$(git ls-remote origin x)" == "$was" ]]; then got=left; else got=pushed; fi
      [[ "$got" == "$3" ]] || fail "automation-pr selftest: publishing $2 over $1: $got, want $3"
    }
    published "$off" 2 pushed
    published "$failed" 2 left
    published "$removed" 2 left
    published "$removed" 3 pushed
    published "$judged" 3 left
    published "$judged" 2 pushed
    git checkout -q --detach origin/main && commit_as a@example.test && git push -q origin HEAD:main
    published "$armed" 2 left
    published "$queued" 3 left
    published "$armed" 3 pushed
    git checkout -q --detach origin/main && commit_as a@example.test && git push -q origin HEAD:main
    current "main moved since a check failed on it" "$failed" false
    current "main moved while it was judged" "$judged" true
    while read -r told; do current "main moved since the queue wrote on it" "$told" false; done <<<"$notes"
    published "$removed" 3 pushed
    git checkout -q --detach origin/x
    commit_as someone@example.test && git push -q origin HEAD:x
    current "a repair somebody pushed" "$off" true
    before="$(git ls-remote origin x)"
    git checkout -q --detach origin/main
    commit_as "41898282+github-actions[bot]@users.noreply.github.com"
    PATH="$tmp:$PATH" FAKE_PRS="[$ours]" "$tmp/automation-pr.sh" publish x title /dev/null >/dev/null
    [[ "$(git ls-remote origin x)" == "$before" ]] || fail "automation-pr selftest: overwrote somebody's repair"
  )
  echo "shell dependency watch selftest ok"
}

# Replays #310 with a scratch shell repository: what a newer shell stops, and what it doesn't.
selftest_shell_dependency_mode() {
  local tmp
  tmp="$(mktemp -d)"
  (
    trap 'rm -rf "$tmp"' EXIT
    mkdir -p "$tmp/app/scripts" "$tmp/shell"
    cp Package.swift Package.resolved "$tmp/app/"
    cp scripts/check-shell-dependency.sh "$tmp/app/scripts/"
    git -C "$tmp/shell" init -q -b main
    # Commits a change to one file of the scratch shell and prints the commit.
    shell_commit() {
      mkdir -p "$tmp/shell/$(dirname "$1")"
      echo "$2" >> "$tmp/shell/$1"
      git -C "$tmp/shell" add -A
      git -C "$tmp/shell" -c user.name=selftest -c user.email=selftest@example.test -c commit.gpgsign=false \
        -c core.hooksPath=/dev/null commit -qm "$2"
      git -C "$tmp/shell" rev-parse HEAD
    }
    pin() {
      python3 -c '
import json, sys
path, revision = sys.argv[1:]
data = json.load(open(path, encoding="utf-8"))
for pin in data["pins"]:
    if pin["identity"] == "ouro-native-apple-app-shell":
        pin["state"]["revision"] = revision
json.dump(data, open(path, "w", encoding="utf-8"))
' "$tmp/app/Package.resolved" "$1"
    }
    # expect WHAT pass|fail WORDS [flag]: the real shell's address reads the scratch one.
    expect() {
      local got=pass
      GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.file://$tmp/shell.insteadOf" \
        GIT_CONFIG_VALUE_0="https://github.com/ourostack/ouro-native-apple-app-shell.git" \
        "$tmp/app/scripts/check-shell-dependency.sh" ${4:+"$4"} > "$tmp/log" 2>&1 || got=fail
      if [[ "$got" != "$2" ]] || ! grep -Fq "$3" "$tmp/log"; then
        cat "$tmp/log" >&2
        fail "shell dependency selftest: $1: got $got, want $2 saying '$3'"
      fi
    }
    pin "$(shell_commit Sources/OuroAppShellCore/Core.swift one)"
    expect "a current pin" pass "fresh"
    shell_commit Sources/OuroAppShellUISurfaceProbe/main.swift two >/dev/null
    expect "a newer test probe, which no app ships" pass "no newer package-relevant"
    shell_commit Sources/OuroAppShellCore/Core.swift three >/dev/null
    expect "a newer shell, on a pull request" fail "is stale in Package.resolved"
    expect "a newer shell, on main or in a release" pass "is behind" --allow-newer
    pin 0123456789012345678901234567890123456789
    expect "a pin that isn't on the shell's main" fail "isn't a commit of" --allow-newer
  )
  echo "shell dependency selftest ok"
}

selftest_live_update_runner_mode() {
  python3 <<'PY'
from pathlib import Path

script = Path("scripts/check-live-update-path.sh").read_text(encoding="utf-8")
for forbidden in ("OURO_MD_EXE", ".build/debug/ouro-md"):
    if forbidden in script:
        raise SystemExit(f"check-live-update-path.sh must not run current-source {forbidden} as the updater under test")

required = [
    'runner_app="$tmp/runner/Ouro MD.app"',
    'runner_exe="$runner_app/Contents/MacOS/ouro-md"',
    'runner_version="$(exe_version "$runner_exe" || true)"',
    '"$runner_exe" \\',
    '--liveupdatetest',
    '--live-update-destination "$dest"',
]
for needle in required:
    if needle not in script:
        raise SystemExit(f"check-live-update-path.sh must contain {needle!r}")
PY
  echo "live update runner selftest ok"
}

release_exists_mode() {
  local repo="${GITHUB_REPOSITORY:-$repo_default}"
  local version=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --repo) repo="${2:-}"; shift 2 ;;
      --version) version="${2:-}"; shift 2 ;;
      *) usage ;;
    esac
  done

  [[ -n "$version" ]] || fail "--version is required"

  local release_list
  release_list="$(release_list_json "$repo")" || fail "could not list releases for $repo"
  if printf '%s' "$release_list" | release_list_has_tag "v${version}"; then
    printf 'true\n'
  else
    printf 'false\n'
  fi
}

verify_manifest() {
  local manifest="$1"
  local version="$2"
  local sha="$3"
  local zip="$4"
  local dmg="${5:-}"

  python3 - "$manifest" "$version" "$sha" "$zip" "$dmg" <<'PY'
import hashlib
import json
import os
import sys

manifest_path, expected_version, expected_sha, zip_path, dmg_path = sys.argv[1:6]
with open(manifest_path, "r", encoding="utf-8") as fh:
    manifest = json.load(fh)

errors = []
if manifest.get("version") != expected_version:
    errors.append(f"version {manifest.get('version')!r} != {expected_version!r}")
if manifest.get("build") != expected_version:
    errors.append(f"build {manifest.get('build')!r} != {expected_version!r}")
if manifest.get("bundleIdentifier") != "bot.ouro.md":
    errors.append(f"bundleIdentifier {manifest.get('bundleIdentifier')!r}")
if manifest.get("gitSha") != expected_sha:
    errors.append(f"gitSha {manifest.get('gitSha')!r} != {expected_sha!r}")
if manifest.get("signingMode") not in {"ad-hoc", "developer-id"}:
    errors.append(f"signingMode {manifest.get('signingMode')!r}")
if not isinstance(manifest.get("notarized"), bool):
    errors.append(f"notarized {manifest.get('notarized')!r}")
if manifest.get("signingMode") == "developer-id" and manifest.get("notarized") is not True:
    errors.append("developer-id artifacts must be notarized")
if manifest.get("archive") != os.path.basename(zip_path):
    errors.append(f"archive {manifest.get('archive')!r} != {os.path.basename(zip_path)!r}")
downloads = manifest.get("downloads")
if downloads is not None:
    if not isinstance(downloads, dict):
        errors.append("downloads must be an object when present")
    else:
        zip_download = downloads.get("zip")
        if not isinstance(zip_download, dict):
            errors.append("downloads.zip must be an object")
        else:
            if zip_download.get("name") != os.path.basename(zip_path):
                errors.append("downloads.zip.name mismatch")
            if zip_download.get("role") != "auto-update":
                errors.append("downloads.zip.role must be auto-update")
        dmg_download = downloads.get("dmg")
        if dmg_path:
            if not isinstance(dmg_download, dict):
                errors.append("downloads.dmg must be an object when --dmg is provided")
            else:
                if dmg_download.get("name") != os.path.basename(dmg_path):
                    errors.append("downloads.dmg.name mismatch")
                if dmg_download.get("role") != "interactive-install":
                    errors.append("downloads.dmg.role must be interactive-install")

with open(zip_path, "rb") as fh:
    data = fh.read()
actual_sha = hashlib.sha256(data).hexdigest()
actual_bytes = len(data)
if manifest.get("sha256") != actual_sha:
    errors.append("sha256 mismatch")
if manifest.get("bytes") != actual_bytes:
    errors.append(f"bytes {manifest.get('bytes')!r} != {actual_bytes!r}")
if isinstance(downloads, dict) and isinstance(downloads.get("zip"), dict):
    if downloads["zip"].get("sha256") != actual_sha:
        errors.append("downloads.zip.sha256 mismatch")
    if downloads["zip"].get("bytes") != actual_bytes:
        errors.append("downloads.zip.bytes mismatch")
if dmg_path:
    with open(dmg_path, "rb") as fh:
        dmg_data = fh.read()
    dmg_sha = hashlib.sha256(dmg_data).hexdigest()
    dmg_bytes = len(dmg_data)
    if isinstance(downloads, dict) and isinstance(downloads.get("dmg"), dict):
        if downloads["dmg"].get("sha256") != dmg_sha:
            errors.append("downloads.dmg.sha256 mismatch")
        if downloads["dmg"].get("bytes") != dmg_bytes:
            errors.append("downloads.dmg.bytes mismatch")

if errors:
    for error in errors:
        print(f"manifest verification failed: {error}", file=sys.stderr)
    sys.exit(1)
PY
}

# Something outside the probe (Spotlight, Gatekeeper scans, a lingering helper)
# can hold a just-copied-from volume open. Retry, stop whatever still holds it,
# then force. Failure is the caller's call.
dmg_holder_pids() {
  lsof -t +f -- "$1" 2>/dev/null | grep -vx "$$" || true
}

# hdiutil can report a failed detach for a volume that is already unmounted
# (run 45172651469: no image listed, lsof "not a file system"), so judge by the
# mount table, not the exit status.
dmg_is_mounted() {
  local real
  real="$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")"
  mount | grep -qF " on $real ("
}

detach_dmg() {
  local mount="$1"
  local attempt pid
  sync
  mdutil -i off "$mount" >/dev/null 2>&1 || true
  for attempt in 1 2 3 4 5 6; do
    hdiutil detach "$mount" -quiet >/dev/null 2>&1 && return 0
    dmg_is_mounted "$mount" || return 0
    if (( attempt >= 3 )); then
      for pid in $(dmg_holder_pids "$mount"); do
        echo "stopping pid $pid holding $mount: $(ps -o command= -p "$pid" 2>/dev/null)" >&2
        kill "$pid" 2>/dev/null || true
      done
    fi
    sleep "$attempt"
  done
  hdiutil detach "$mount" -force -quiet 2>/dev/null && return 0
  diskutil unmount force "$mount" >/dev/null 2>&1 || ! dmg_is_mounted "$mount"
}

dmg_busy_diagnostics() {
  local mount="$1"
  echo "--- DMG still busy: $mount" >&2
  hdiutil info >&2 || true
  lsof +f -- "$mount" >&2 || true
  ps -axo pid,ppid,etime,command >&2 || true
}

verify_dmg_contents() {
  local dmg="$1"
  local sha="$2"
  local tmp=""
  local mount=""
  local attached=0

  command -v hdiutil >/dev/null 2>&1 || fail "hdiutil is required to verify DMG contents"
  tmp="$(mktemp -d /tmp/ouro-md-dmg-verify.XXXXXX)"
  mount="$tmp/mount"
  mkdir -p "$mount"

  cleanup_dmg_verify() {
    if [[ "$attached" == "1" ]]; then
      hdiutil detach "$mount" -quiet >/dev/null 2>&1 || true
    fi
    rm -rf "$tmp"
  }
  trap cleanup_dmg_verify RETURN

  hdiutil attach "$dmg" -readonly -nobrowse -mountpoint "$mount" -quiet
  attached=1

  local app="$mount/Ouro MD.app"
  local installed="$tmp/installed/Ouro MD.app"
  [[ -d "$app" ]] || fail "DMG did not contain Ouro MD.app"
  [[ -L "$mount/Applications" ]] || fail "DMG did not contain an Applications shortcut"
  mkdir -p "$tmp/installed"
  ditto "$app" "$installed"
  OURO_MD_EXPECT_GIT_SHA="$sha" ./scripts/verify-packaged-app.sh "$installed"

  if detach_dmg "$mount"; then
    attached=0
  else
    dmg_busy_diagnostics "$mount"
    # Every check of the installer has passed by here. A throwaway CI runner
    # discards a stuck mount when the job ends, so it must not fail the verdict;
    # anywhere else a leaked mount is still an error.
    [[ "${GITHUB_ACTIONS:-}" == "true" ]] || fail "could not detach DMG mount $mount"
    echo "warning: could not detach DMG mount $mount; the runner discards it" >&2
    attached=0
  fi
  rm -rf "$tmp"
  trap - RETURN
}

verify_local_mode() {
  local version=""
  local sha=""
  local zip=""
  local dmg=""
  local manifest=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --version) version="${2:-}"; shift 2 ;;
      --sha) sha="${2:-}"; shift 2 ;;
      --zip) zip="${2:-}"; shift 2 ;;
      --dmg) dmg="${2:-}"; shift 2 ;;
      --manifest) manifest="${2:-}"; shift 2 ;;
      *) usage ;;
    esac
  done

  [[ -n "$version" ]] || fail "--version is required"
  [[ -n "$sha" ]] || fail "--sha is required"
  [[ -n "$zip" ]] || fail "--zip is required"
  [[ -n "$manifest" ]] || fail "--manifest is required"
  [[ -s "$zip" ]] || fail "zip missing or empty: $zip"
  if [[ -n "$dmg" ]]; then
    [[ -s "$dmg" ]] || fail "dmg missing or empty: $dmg"
  fi
  [[ -s "$manifest" ]] || fail "manifest missing or empty: $manifest"

  verify_manifest "$manifest" "$version" "$sha" "$zip" "$dmg"
  if [[ -n "$dmg" ]]; then
    verify_dmg_contents "$dmg" "$sha"
  fi
  if [[ -n "$dmg" ]]; then
    scan_mode "$manifest" "$zip" "$dmg"
  else
    scan_mode "$manifest" "$zip"
  fi

  local tmp app
  tmp="$(mktemp -d /tmp/ouro-md-local-release.XXXXXX)"
  mkdir -p "$tmp/extracted"
  ditto -x -k "$zip" "$tmp/extracted"
  app="$(find "$tmp/extracted" -maxdepth 2 -name '*.app' -type d | head -1)"
  [[ -n "$app" ]] || fail "release zip did not contain an app bundle"
  OURO_MD_EXPECT_GIT_SHA="$sha" ./scripts/verify-packaged-app.sh "$app"
  rm -rf "$tmp"

  echo "local release artifact verified: $zip ($sha)"
}

# Prints new when no release has this version, here when one points at this commit, and elsewhere otherwise.
release_state_mode() {
  local repo="${GITHUB_REPOSITORY:-$repo_default}" version="" sha="" release_list release_json target
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --repo) repo="${2:-}"; shift 2 ;;
      --version) version="${2:-}"; shift 2 ;;
      --sha) sha="${2:-}"; shift 2 ;;
      *) usage ;;
    esac
  done
  [[ -n "$version" && -n "$sha" ]] || fail "--version and --sha are required"

  release_list="$(release_list_json "$repo")" || fail "could not list releases for $repo"
  if ! printf '%s' "$release_list" | release_list_has_tag "v${version}"; then
    echo new
    return 0
  fi
  release_json="$(release_json_for_version "$repo" "$version")" || fail "could not read release v$version for $repo"
  target="$(printf '%s' "$release_json" | json_get targetCommitish)"
  [[ -n "$target" ]] || fail "release v$version names no commit"
  if [[ "$(resolve_commit "$target")" == "$sha" ]]; then echo here; else echo elsewhere; fi
}

# Removes the draft that a stopped publish of this version left. Only a draft, only this tag, and only one the
# workflow made: a person's draft stays.
discard_draft_mode() {
  local repo="${GITHUB_REPOSITORY:-$repo_default}" version="" releases ids id
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --repo) repo="${2:-}"; shift 2 ;;
      --version) version="${2:-}"; shift 2 ;;
      *) usage ;;
    esac
  done
  [[ -n "$version" ]] || fail "--version is required"

  releases="$(gh api "repos/$repo/releases?per_page=100")" || fail "could not list releases for $repo"
  ids="$(printf '%s' "$releases" | python3 -c '
import json
import sys

for release in json.load(sys.stdin):
    if (release.get("draft") is True and release.get("tag_name") == sys.argv[1]
            and (release.get("author") or {}).get("login") == "github-actions[bot]"):
        print(release["id"])
' "v$version")" || fail "could not read the releases of $repo"
  for id in $ids; do
    echo "Removing draft $id of v$version, which a stopped publish left."
    gh api --method DELETE "repos/$repo/releases/$id" || fail "could not remove draft $id"
  done
}

# The part of verify-local that needs no Mac: the three files are there, and the manifest describes them.
verify_files_mode() {
  local version="" sha="" zip="" dmg="" manifest="" file
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --version) version="${2:-}"; shift 2 ;;
      --sha) sha="${2:-}"; shift 2 ;;
      --zip) zip="${2:-}"; shift 2 ;;
      --dmg) dmg="${2:-}"; shift 2 ;;
      --manifest) manifest="${2:-}"; shift 2 ;;
      *) usage ;;
    esac
  done
  [[ -n "$version" && -n "$sha" ]] || fail "--version and --sha are required"
  for file in "$zip" "$dmg" "$manifest"; do
    [[ -s "$file" ]] || fail "missing or empty: ${file:-a file that was not named}"
  done
  verify_manifest "$manifest" "$version" "$sha" "$zip" "$dmg" || fail "the files don't match their manifest"
  echo "release files verified: v$version ($sha)"
}

# Release's jobs run side by side, so nothing but these rules keeps an unchecked build from going out.
selftest_release_layout() {
  python3 <<'PY'
from pathlib import Path
import re

text = Path(".github/workflows/release.yml").read_text(encoding="utf-8")
blocks = re.split(r"^  ([A-Za-z0-9_-]+):\n", text[text.index("\njobs:\n") + 7:], flags=re.MULTILINE)
jobs = dict(zip(blocks[1::2], blocks[2::2]))

def needs(job):
    match = re.search(r"^    needs: *(.+)$", jobs.get(job, ""), re.MULTILINE)
    return set(re.findall(r"[\w-]+", match[1])) if match else set()

def check(ok, message):
    if not ok:
        raise SystemExit(f"release.yml: {message}")

check(re.search(r"^name: Release$", text, re.MULTILINE), "it must be named Release, which the App Store upload waits for")
publishers = [name for name, body in jobs.items() if "gh release create" in body]
check(publishers == ["publish"], f"only publish may run gh release create, not {publishers}")
publish, verify = jobs["publish"], jobs.get("verify", "")
check(needs("publish") >= {"rendered-text-audit", "package"}, "publish must need rendered-text-audit and package")
check("harness" in needs("rendered-text-audit"), "rendered-text-audit must need harness")
check(needs("verify") >= {"rendered-text-audit", "package", "publish"}, "verify must need every job before it")
for name in ("rendered-text-audit", "package", "publish", "verify"):
    setup = jobs[name].split("\n    steps:", 1)[0]
    check(not re.search(r"\b(always|cancelled|failure)\(\)", setup), f"{name} must not run after a failure")
order = [publish.find(step) for step in ("release-policy.sh freshness --mode main", "release-policy.sh verify-files",
                                         "release-policy.sh discard-draft", "gh release create")]
check(-1 not in order and order == sorted(order), "publish must check freshness, then the files, then clear a leftover draft, then publish")
step = publish[publish.index("      - name: Publish release\n"):]
check("if: steps.state.outputs.state == 'new' && env.DRY_RUN != 'true' && github.ref == 'refs/heads/main'\n" in step
      and "\n      DRY_RUN: ${{ github.event_name == 'workflow_dispatch' && inputs.dry_run }}\n" in publish,
      "a dry run, or a run on another branch, must not publish")
check('if [ "$state" = elsewhere ]; then echo "nothing_new=yes"' in publish and publish.count("nothing_new=") == 1,
      "only a version that another commit released leaves nothing to verify")
condition = re.search(r"^    if: >-\n((?:      .+\n)+)", verify, re.MULTILINE)
check(condition and " ".join(condition[1].split()) ==
      "(github.event_name == 'workflow_dispatch' && !inputs.dry_run) || "
      "(github.event_name != 'workflow_dispatch' && needs.publish.outputs.nothing_new != 'yes')",
      "verify must run on every push that didn't find its version released from another commit")
check("--allow-overtaken" not in text, "an old run must not publish over a newer release")
check("continue-on-error" not in text, "a check that fails must stop the release")
check("discard-draft" not in publish[:publish.index(step)], "a dry run must not remove a draft")
# GitHub empties a job output that contains a secret's value. One of package's secrets is "1", so 0.9.186 never arrived.
crossing = re.findall(r"needs\.([\w-]+)\.outputs\.(\w+)", text)
check(set(crossing) <= {("publish", "nothing_new")}, f"a job must read what it needs itself, not from {crossing}")
check("\n    outputs:" not in jobs["package"], "package holds the signing secrets, so it must have no outputs")
names = [set(re.findall(r"^          name: (\S+)$", jobs[job], re.MULTILINE)) for job in ("package", "publish")]
check(names[0] == names[1] == {"ouro-md-release"}, f"package and publish must name the same artifact: {names}")
PY
}

# A stopped publish leaves a draft. It must not count as the release, and only the workflow's own is removed.
selftest_release_state() {
  local tmp
  tmp="$(mktemp -d)"
  (
    trap 'rm -rf "$tmp"' EXIT
    cat > "$tmp/gh" <<SH
#!/usr/bin/env bash
case "\$*" in
  "release list"*) printf '[{"tagName":"v9.9.9","isDraft":true},{"tagName":"v9.9.8","isDraft":false}]' ;;
  "release view v9.9.8"*) printf '{"tagName":"v9.9.8","targetCommitish":"stable-sha"}' ;;
  "api repos/o/r/releases?per_page=100") cat <<'JSON' ;;
[{"id":1,"draft":true,"tag_name":"v9.9.9","author":{"login":"github-actions[bot]"}},
 {"id":2,"draft":true,"tag_name":"v9.9.9","author":{"login":"a-person"}},
 {"id":3,"draft":true,"tag_name":"v9.9.7","author":{"login":"github-actions[bot]"}},
 {"id":4,"draft":false,"tag_name":"v9.9.9","author":{"login":"github-actions[bot]"}}]
JSON
  "api --method DELETE "*) echo "\$4" >> "$tmp/deleted" ;;
  *) echo "unexpected: gh \$*" >&2; exit 1 ;;
esac
SH
    chmod +x "$tmp/gh"
    PATH="$tmp:$PATH"
    expect() { [[ "$2" == "$3" ]] || fail "release state selftest: $1: got '$2', want '$3'"; }
    expect "a draft doesn't exist yet" "$(release_exists_mode --repo o/r --version 9.9.9)" false
    expect "a draft is new" "$(release_state_mode --repo o/r --version 9.9.9 --sha stable-sha)" new
    expect "this commit's release" "$(release_state_mode --repo o/r --version 9.9.8 --sha stable-sha)" here
    expect "another commit's release" "$(release_state_mode --repo o/r --version 9.9.8 --sha other-sha)" elsewhere
    discard_draft_mode --repo o/r --version 9.9.9 >/dev/null
    expect "what discard-draft removed" "$(cat "$tmp/deleted")" repos/o/r/releases/1
  )
}

verify_published_mode() {
  local repo="${GITHUB_REPOSITORY:-$repo_default}"
  local version=""
  local sha=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --repo) repo="${2:-}"; shift 2 ;;
      --version) version="${2:-}"; shift 2 ;;
      --sha) sha="${2:-}"; shift 2 ;;
      *) usage ;;
    esac
  done

  [[ -n "$version" ]] || version="$(current_version)"
  [[ -n "$sha" ]] || sha="$(git rev-parse HEAD)"

  local tag="v${version}"
  local zip_name="Ouro-MD-${version}.zip"
  local dmg_name="Ouro-MD-${version}.dmg"
  local manifest_name="Ouro-MD-${version}.manifest.json"
  local tmp
  tmp="$(mktemp -d /tmp/ouro-md-published.XXXXXX)"
  trap 'rm -rf "$tmp"' RETURN

  local release_json=""
  local attempt
  for attempt in $(seq 1 18); do
    if release_json="$(release_view_json "$repo" "$tag" 2>/dev/null)"; then
      break
    fi
    sleep 5
  done
  [[ -n "$release_json" ]] || fail "published release $tag was not visible"

  local latest_json latest_tag
  latest_json="$(latest_release_json "$repo")"
  latest_tag="$(printf '%s' "$latest_json" | json_get tagName)"
  [[ "$latest_tag" == "$tag" ]] || fail "latest release is $latest_tag, expected $tag"

  local target target_sha
  target="$(printf '%s' "$release_json" | json_get targetCommitish)"
  target_sha="$(resolve_commit "$target")"
  [[ "$target_sha" == "$sha" ]] || fail "$tag targets $target_sha, expected $sha"

  gh release download "$tag" --repo "$repo" --pattern "$zip_name" --dir "$tmp" >/dev/null
  gh release download "$tag" --repo "$repo" --pattern "$dmg_name" --dir "$tmp" >/dev/null
  gh release download "$tag" --repo "$repo" --pattern "$manifest_name" --dir "$tmp" >/dev/null
  [[ -s "$tmp/$zip_name" ]] || fail "downloaded zip missing: $zip_name"
  [[ -s "$tmp/$dmg_name" ]] || fail "downloaded dmg missing: $dmg_name"
  [[ -s "$tmp/$manifest_name" ]] || fail "downloaded manifest missing: $manifest_name"

  OURO_MD_EXPECT_TELEMETRY=1 verify_local_mode \
    --version "$version" \
    --sha "$sha" \
    --zip "$tmp/$zip_name" \
    --dmg "$tmp/$dmg_name" \
    --manifest "$tmp/$manifest_name"

  local install_dir="$tmp/install"
  mkdir -p "$install_dir"
  OURO_MD_INSTALL_DIR="$install_dir" OURO_MD_NO_OPEN=1 OURO_MD_NO_ALIAS=1 bash web/ouro-md-install.sh
  local installed="$install_dir/Ouro MD.app"
  [[ -d "$installed" ]] || fail "installer smoke did not install Ouro MD.app"
  local installed_version
  installed_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$installed/Contents/Info.plist")"
  [[ "$installed_version" == "$version" ]] || fail "installer installed $installed_version, expected $version"
  scan_mode "$installed"

  echo "published release verified: $tag ($sha)"
}

cmd="${1:-}"
[[ -n "$cmd" ]] || usage
shift

case "$cmd" in
  freshness) freshness_mode "$@" ;;
  needs-version) needs_version_mode "$@" ;;
  next-patch) next_patch "$(current_version)" ;;
  release-exists) release_exists_mode "$@" ;;
  release-state) release_state_mode "$@" ;;
  discard-draft) discard_draft_mode "$@" ;;
  verify-files) verify_files_mode "$@" ;;
  scan) scan_mode "$@" ;;
  selftest-pr-base) selftest_pr_base_mode "$@" ;;
  selftest-needs-version) selftest_needs_version_mode "$@" ;;
  selftest-release-api-fallback) selftest_release_api_fallback_mode "$@" ;;
  selftest-package-guards) selftest_package_guards_mode "$@" ;;
  selftest-harness-policy) selftest_harness_policy_mode "$@" ;;
  selftest-vditor-vendor) selftest_vditor_vendor_mode "$@" ;;
  selftest-shell-dependency) selftest_shell_dependency_mode "$@" ;;
  selftest-shell-dependency-watch) selftest_shell_dependency_watch_mode "$@" ;;
  selftest-live-update-runner) selftest_live_update_runner_mode "$@" ;;
  selftest-app-store-resubmission) selftest_app_store_resubmission_mode "$@" ;;
  selftest-paths) selftest_paths_mode "$@" ;;
  verify-local) verify_local_mode "$@" ;;
  verify-published) verify_published_mode "$@" ;;
  *) usage ;;
esac
