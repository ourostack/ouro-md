#!/usr/bin/env python3
"""Decides whether app-store-upload.yml has a version to upload. Release and CI on a commit end in either order, up to two
hours apart, so the workflow starts when each one passes, and uploads only when the other has passed too.

  python3 -I scripts/app-store-upload-due.py              reads the variables the workflow sets, and writes go= for it
  python3 -I scripts/app-store-upload-due.py --selftest
"""
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

RUN_NAME = "App Store upload "
UPLOAD_STEP = "Package, validate and upload"
WORKFLOWS = {"CI": "ci.yml", "Release": "release.yml"}


def decide(results, version, uploaded):
    """results: {"CI": ..., "Release": ...}, each a run's conclusion, "running", or None where it never ran."""
    if results["Release"] is None:
        return False, "This commit started no release."
    for name in ("Release", "CI"):
        if results[name] == "running":
            return False, f"{name} is still going on this commit. This starts again when it passes."
        if results[name] != "success":
            return False, f"{name} hasn't passed on this commit ({results[name] or 'it never ran'}). This starts again if it does."
    if not version:
        return False, "This commit published no new version."
    if uploaded:
        return False, f"{version} was already uploaded: {uploaded}"
    return True, f"{version} is published and CI passed, so it goes to App Store Connect."


def version_at(refs, commit):
    """The version tag at the commit, from `git ls-remote --tags`. An annotated tag's commit is on its ^{} line."""
    for line in refs.splitlines():
        sha, _, ref = line.partition("\t")
        found = re.fullmatch(r"refs/tags/v(\d+\.\d+\.\d+)(?:\^\{\})?", ref)
        if sha == commit and found:
            return found[1]
    return None


def upload_in(jobs):
    return any(step["name"] == UPLOAD_STEP and step["conclusion"] == "success" for job in jobs for step in job.get("steps") or [])


def read(*command, tries=4):
    """Nothing starts this again after GitHub fails to answer, so a short outage is waited out."""
    for left in reversed(range(tries)):
        try:
            return subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True, timeout=60).stdout
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            if not left:
                raise
            time.sleep(20)


def main():
    repo, commit, trigger = (os.environ[name] for name in ("GITHUB_REPOSITORY", "COMMIT", "TRIGGER"))

    def api(path):
        return json.loads(read("gh", "api", f"repos/{repo}/actions/{path}"))

    def result(name):
        if name == trigger:
            return "success"  # The workflow starts this only for a run that passed.
        runs = api(f"workflows/{WORKFLOWS[name]}/runs?event=push&branch=main&head_sha={commit}&per_page=1")["workflow_runs"]
        if not runs:
            return None
        # The list can lag behind a run that has just ended, and then neither start would upload.
        run = api(f"runs/{runs[0]['id']}")
        return run["conclusion"] if run["status"] == "completed" else "running"

    def earlier_upload():
        since = json.loads(read("gh", "api", f"repos/{repo}/commits/{commit}"))["commit"]["committer"]["date"]
        runs = json.loads(read("gh", "run", "list", "-R", repo, "--workflow", "app-store-upload.yml", "--created", f">={since}",
                               "--limit", "1000", "--json", "databaseId,displayTitle,url"))
        for run in runs:
            if run["displayTitle"] == RUN_NAME + commit and str(run["databaseId"]) != os.environ["GITHUB_RUN_ID"]:
                if upload_in(api(f"runs/{run['databaseId']}/jobs?filter=all&per_page=100")["jobs"]):
                    return run["url"]
        return None

    results = {name: result(name) for name in WORKFLOWS}
    passed = all(value == "success" for value in results.values())
    version = version_at(read("git", "ls-remote", "--tags", "origin"), commit) if passed else None
    go, why = decide(results, version, earlier_upload() if version else None)
    print(why)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
        summary.write(why + "\n")
    if go:
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
            output.write("go=true\n")


def selftest():
    def goes(ci, release, version="0.9.215", uploaded=None):
        return decide({"CI": ci, "Release": release}, version, uploaded)[0]

    assert goes("success", "success")
    assert not goes("running", "success"), "Release ended first: CI's own end starts the upload"
    assert not goes("success", "running"), "CI ended first: Release's own end starts the upload"
    for result in ("failure", "cancelled", "timed_out", None):
        assert not goes(result, "success"), f"CI {result}"
        assert not goes("success", result), f"Release {result}"
    assert not goes("success", "success", version=None), "a push that released nothing"
    assert not goes("success", "success", uploaded="https://example.com"), "Apple refuses a version twice"

    refs = f"{'a' * 40}\trefs/tags/v0.9.214\n{'b' * 40}\trefs/tags/v0.9.215\n{'c' * 40}\trefs/tags/v0.9.215^{{}}\n{'d' * 40}\trefs/tags/vendor\n"
    assert version_at(refs, "a" * 40) == "0.9.214"
    assert version_at(refs, "c" * 40) == "0.9.215"
    assert version_at(refs, "d" * 40) is None
    assert upload_in([{"steps": None}, {"steps": [{"name": UPLOAD_STEP, "conclusion": "success"}]}])
    assert not upload_in([{"steps": [{"name": UPLOAD_STEP, "conclusion": "failure"}, {"name": "Package and validate", "conclusion": "success"}]}])

    workflows = Path(__file__).resolve().parent.parent / ".github/workflows"
    upload = (workflows / "app-store-upload.yml").read_text(encoding="utf-8")
    report = (workflows / "app-store-upload-report.yml").read_text(encoding="utf-8")
    for name, file in WORKFLOWS.items():
        assert f"\nname: {name}\n" in "\n" + (workflows / file).read_text(encoding="utf-8"), f"{file} must be named {name}"
    assert "\n  workflow_run: { workflows: [CI, Release], types: [completed], branches: [main] }\n" in upload
    assert f"\nrun-name: {RUN_NAME}${{{{ github.event.workflow_run.head_sha || github.sha }}}}\n" in upload
    assert upload.count(f"\n      - name: {UPLOAD_STEP}\n") == 1
    assert f'\n      run-name-prefix: "{RUN_NAME}"\n' in report and f"\n      publish-step: {UPLOAD_STEP}\n" in report
    print("app-store-upload-due selftest passed")


if __name__ == "__main__":
    selftest() if sys.argv[1:] == ["--selftest"] else main()
