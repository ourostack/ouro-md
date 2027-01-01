#!/usr/bin/env python3
"""Finds which of ci.yml's Mac jobs the merge queue already passed on a Mac for this very commit, so a push to main skips them (#590).

    python3 -I scripts/queue-passes.py            # reads GITHUB_REPOSITORY and GITHUB_SHA, and writes the outputs
    python3 -I scripts/queue-passes.py --selftest

Outputs: `passed`, each such job's name with the page of the job that passed, and `harness`, the queue run that holds the build the
rendered text audit checks. A job counts only when its newest try passed. Whatever can't be read counts as not passed, so it runs.
"""
import contextlib
import io
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

JOBS = ("Swift tests", "App bundle", "Native scenario verifier", "Coverage")
VERIFIER, HARNESS = "Native scenario verifier", "ouro-md-harness"
# The queue lands a build in the same seconds its last job ends, and GitHub's list can lag behind that.
LOOKS, PAUSE = 4, 10


def gh(path):
    return json.loads(subprocess.run(["gh", "api", path], capture_output=True, text=True, check=True, timeout=30).stdout)


def look(api, repo, commit):
    """What passed, the run with the harness, and whether a job is still shown as going."""
    passed, harness, going = {}, "", False
    runs = api(f"repos/{repo}/actions/workflows/ci.yml/runs?event=merge_group&head_sha={commit}&per_page=100")["workflow_runs"]
    for run in runs:
        newest = {}
        for job in api(f"repos/{repo}/actions/runs/{run['id']}/jobs?filter=all&per_page=100")["jobs"]:
            if job["name"] in JOBS and job["run_attempt"] >= newest.get(job["name"], job)["run_attempt"]:
                newest[job["name"]] = job
        for name, job in newest.items():
            going |= job["status"] != "completed"
            # A build that needs no Mac runs "Swift tests" on Linux, without the tests.
            if job["conclusion"] != "success" or not any(label.startswith("macos") for label in job["labels"]):
                continue
            if name == VERIFIER:
                # Saving the harness never fails that job, so it can be missing. Then the job runs here and makes it again.
                found = api(f"repos/{repo}/actions/runs/{run['id']}/artifacts?name={HARNESS}")["artifacts"]
                if all(a["expired"] for a in found):
                    continue
                harness = str(run["id"])
            passed[name] = job["html_url"]
    return passed, harness, going


def find(api, repo, commit, sleep=time.sleep):
    for left in reversed(range(LOOKS)):
        try:
            passed, harness, going = look(api, repo, commit)
        except (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError) as error:
            print(f"::warning::Couldn't read what the merge queue passed: {error}")
            passed, harness, going = {}, "", True
        if not going or not left:
            return passed, harness
        sleep(PAUSE)


def main():
    passed, harness = find(gh, os.environ["GITHUB_REPOSITORY"], os.environ["GITHUB_SHA"])
    said = [f"- {name}: " + (f"skipped, [passed in the merge queue]({passed[name]}) on this commit" if name in passed
                             else "runs, no pass on a Mac for this commit in the merge queue") for name in JOBS]
    print("\n".join(said))
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
        print("\n".join(said), file=summary)
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        print(f"passed={json.dumps(passed)}\nharness={harness}", file=out)


def selftest():
    def job(name, conclusion="success", label="macos-26", attempt=1):
        return {"name": name, "status": "completed" if conclusion else "in_progress", "conclusion": conclusion, "labels": [label],
                "run_attempt": attempt, "html_url": f"{name}/{attempt}"}

    def case(*answers, harness=({"expired": False},), runs=({"id": 7},)):
        """answers: the run's jobs at each look, or an error. Returns the jobs that are skipped, the harness's run and the waits."""
        answers, waits, now = list(answers), [], []

        def api(path):
            if "/workflows/" in path:
                now[:] = [answers.pop(0) if len(answers) > 1 else answers[0]]
                if isinstance(now[0], Exception):
                    raise now[0]
                return {"workflow_runs": list(runs)}
            return {"artifacts": list(harness)} if "/artifacts" in path else {"jobs": now[0]}
        with contextlib.redirect_stdout(io.StringIO()):
            passed, run = find(api, "o/r", "c", waits.append)
        return sorted(passed), run, len(waits)

    every = [job(name) for name in JOBS]
    rest = sorted(set(JOBS) - {VERIFIER})
    down = subprocess.TimeoutExpired("gh", 30)
    cases = {
        "all passed": (case(every), (sorted(JOBS), "7", 0)),
        "never in the queue": (case(every, runs=()), ([], "", 0)),
        "no Mac was needed": (case([job("Swift tests", label="ubuntu-latest")] + [job(n, "skipped") for n in JOBS[1:]]), ([], "", 0)),
        "one failed": (case([job("Coverage", "failure")] + [j for j in every if j["name"] != "Coverage"]), (sorted(set(JOBS) - {"Coverage"}), "7", 0)),
        "failed, then passed": (case([job("Coverage", attempt=2), job("Coverage", "failure")]), (["Coverage"], "", 0)),
        "passed, then failed": (case([job("Coverage"), job("Coverage", "failure", attempt=2)]), ([], "", 0)),
        "harness wasn't saved": (case(every, harness=()), (rest, "", 0)),
        "harness has expired": (case(every, harness=({"expired": True},)), (rest, "", 0)),
        "the list lags": (case([job("Coverage", None)], [job("Coverage")]), (["Coverage"], "", 1)),
        "GitHub is down": (case(down), ([], "", LOOKS - 1)),
        "GitHub is down once": (case(down, every), (sorted(JOBS), "7", 1)),
    }
    wrong = [f"{name}: {got}, want {want}" for name, (got, want) in cases.items() if got != want]
    # A job that was renamed would quietly run twice again.
    ci = (Path(__file__).resolve().parent.parent / ".github/workflows/ci.yml").read_text(encoding="utf-8")
    for name in JOBS:
        block = re.search(rf"^    name: {name}\n(?:    .*\n|\n)*", ci, re.MULTILINE)
        if not block or not re.search(rf"^    if: .*!fromJSON\(needs\.needs-mac\.outputs\.passed \|\| '{{}}'\)\['{name}'\]", block[0], re.MULTILINE):
            wrong.append(f"ci.yml: the job `{name}` must skip itself when `passed` has its name")
    print("\n".join(wrong) or "queue-passes selftest ok")
    return bool(wrong)


if __name__ == "__main__":
    sys.exit(selftest() if sys.argv[1:] == ["--selftest"] else main())
