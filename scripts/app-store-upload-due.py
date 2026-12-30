#!/usr/bin/env python3
"""Decides which published version app-store-upload.yml uploads, and keeps an issue open for one that didn't get there.

  python3 -I scripts/app-store-upload-due.py              reads the variables the workflow sets, and writes its outputs
  python3 -I scripts/app-store-upload-due.py --still-due  fails if $VERSION or a newer version is already uploaded
  python3 -I scripts/app-store-upload-due.py --selftest

What started the run doesn't matter: each one looks at every version newer than the last one uploaded, and picks the newest
that is ready. A commit status named STATUS on a version's commit links the run that uploads it: "pending" once it is started,
and "success" once that run's upload step has passed.
"""
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

STATUS = "App Store upload"
UPLOADS = "Package, validate and upload"
WORKFLOWS = {"Release": "release.yml", "CI": "ci.yml"}
MISSING = "hasn't reached the App Store"
BOT = "github-actions[bot]"
STUCK = timedelta(minutes=90)


def versions(refs):
    """Each version tag's number and commit, newest first, from `git ls-remote --tags`. An annotated tag's commit is on its ^{} line."""
    found = {}
    for line in refs.splitlines():
        sha, _, ref = line.partition("\t")
        tag = re.fullmatch(r"refs/tags/v(\d+)\.(\d+)\.(\d+)(\^\{\})?", ref)
        if tag:
            version = tuple(int(tag[n]) for n in (1, 2, 3))
            if tag[4] or version not in found:
                found[version] = sha
    return sorted(found.items(), reverse=True)


def name(version):
    return ".".join(map(str, version))


class Repository:
    def __init__(self, gh, env):
        self.gh, self.env, self.repo = gh, env, env["GITHUB_REPOSITORY"]

    def api(self, path, *more):
        return json.loads(self.gh("api", f"repos/{self.repo}/{path}", *more))

    def record(self, commit, state, url, description):
        self.api(f"statuses/{commit}", "-f", f"state={state}", "-f", f"context={STATUS}", "-f", f"target_url={url}", "-f", f"description={description}")

    def upload(self, commit):
        """How far this commit's upload got ("none", "uploaded", "running", "stuck" or "failed"), its run's address, and if success is recorded."""
        statuses = self.api(f"commits/{commit}/status?per_page=100")["statuses"]
        status = next((s for s in statuses if s["context"] == STATUS), None)
        if not status:
            return "none", None, False
        url = status["target_url"]
        if status["state"] == "success":
            return "uploaded", url, True
        number = url.rsplit("/", 1)[1]
        # The run is read before its jobs, so one that has ended has all its steps.
        started = self.api(f"actions/runs/{number}")
        jobs = self.api(f"actions/runs/{number}/jobs?filter=all&per_page=100")["jobs"]
        if any(step["name"] == UPLOADS and step["conclusion"] == "success" for job in jobs for step in job.get("steps", [])):
            return "uploaded", url, False
        # Seen from the run itself, "running" is somebody re-running it.
        if started["status"] == "completed" or number == self.env["GITHUB_RUN_ID"]:
            return "failed", url, False
        age = datetime.now(timezone.utc) - datetime.fromisoformat(started["run_started_at"].replace("Z", "+00:00"))
        return ("stuck" if age > STUCK else "running"), url, False

    def result(self, file, commit):
        """The conclusion of a workflow's run on a push of this commit, "running", or None if it never ran."""
        runs = self.api(f"actions/workflows/{file}/runs?event=push&branch=main&head_sha={commit}&per_page=1")["workflow_runs"]
        if not runs:
            return None
        # The list can lag behind a run that has just ended.
        last = self.api(f"actions/runs/{runs[0]['id']}")
        return last["conclusion"] if last["status"] == "completed" else "running"

    def report(self, missing, uploaded):
        """One open issue for each version that is missing, until it or a newer one is uploaded."""
        ours = {}
        for issue in self.api("issues?creator=github-actions%5Bbot%5D&state=open&per_page=100"):
            title = re.fullmatch(rf"(\d+)\.(\d+)\.(\d+) {MISSING}", issue["title"])
            if title:
                ours[tuple(map(int, title.groups()))] = issue
        for version, issue in ours.items():
            if uploaded and version <= uploaded:
                self.gh("issue", "close", str(issue["number"]), "-R", self.repo, "--comment", f"{name(uploaded)} is in App Store Connect.")
        for version, why in missing.items():
            if version not in ours:
                self.gh("issue", "create", "-R", self.repo, "--title", f"{name(version)} {MISSING}", "--body", why)
            elif ours[version]["body"].strip() != why:
                self.gh("issue", "edit", str(ours[version]["number"]), "-R", self.repo, "--body", why)


def run(gh, refs, env):
    """The workflow's outputs, and what to say about each version."""
    by_hand = env["GITHUB_EVENT_NAME"] == "workflow_dispatch"
    if by_hand and env["UPLOAD"] != "true":
        return {"go": "true", "commit": env["GITHUB_SHA"]}, ["This only validates main."]
    asked = by_hand or int(env["GITHUB_RUN_ATTEMPT"]) > 1
    repository = Repository(gh, env)
    due = uploaded = None
    missing, said = {}, []
    for version, commit in versions(refs):
        state, url, recorded = repository.upload(commit)
        if state == "uploaded":
            uploaded = version
            said.append(f"{name(version)} is in App Store Connect.")
            if not recorded:
                repository.record(commit, "success", url, f"{name(version)} is in App Store Connect")
            break
        if state in ("running", "stuck"):
            said.append(f"{name(version)} is being uploaded: {url}")
            if state == "stuck":
                missing[version] = f"Its upload started more than 90 minutes ago and hasn't ended: {url}. It may be waiting for a machine."
            break
        if state == "failed" and not asked:
            missing[version] = (f"Its upload was started and didn't finish: {url}. It isn't tried again by itself, because its machine is billed. "
                                "Once what stopped it is fixed, run the App Store upload workflow on main with upload=true.")
            continue
        results = {workflow: repository.result(file, commit) for workflow, file in WORKFLOWS.items()}
        if by_hand:
            del results["CI"]  # Somebody who asks can decide that without it.
        if "running" in results.values():
            said.append(f"{name(version)} waits for {' and '.join(w for w, r in results.items() if r == 'running')}.")
            continue
        bad = [f"{workflow} hasn't passed on its commit ({result or 'it never ran'})." for workflow, result in results.items() if result != "success"]
        if bad:
            missing[version] = " ".join(bad) + " It is uploaded by itself once that passes."
            continue
        due = version, commit
        said.append(f"{name(version)} is ready, so it goes to App Store Connect.")
        break
    # Only the newest one missing gets an issue: uploading it replaces the ones before it.
    missing = dict(list(missing.items())[:1])
    repository.report(missing, uploaded)
    said += [f"{name(version)} {MISSING}. {why}" for version, why in missing.items()]
    if not due:
        return {}, said
    version, commit = due
    repository.record(commit, "pending", f"{env['GITHUB_SERVER_URL']}/{repository.repo}/actions/runs/{env['GITHUB_RUN_ID']}", f"{name(version)} is being uploaded")
    return {"go": "true", "commit": commit, "version": name(version)}, said


def still_due(gh, refs, env):
    """Asked on the billed machine, which "Re-run failed jobs" starts without asking run()."""
    repository = Repository(gh, env)
    for version, commit in versions(refs):
        if repository.upload(commit)[0] == "uploaded":
            raise SystemExit(f"::error::{name(version)} is already in App Store Connect, so {env['VERSION']} isn't uploaded.")
        if name(version) == env["VERSION"]:
            return


def read(*command, tries=4):
    for left in reversed(range(tries)):
        try:
            return subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True, timeout=60).stdout
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            if not left:
                raise
            time.sleep(20)


def main():
    gh = lambda *args: read("gh", *args, tries=1 if args[:2] == ("issue", "create") else 4)
    refs = read("git", "ls-remote", "--tags", "origin")
    if sys.argv[1:] == ["--still-due"]:
        return still_due(gh, refs, os.environ)
    outputs, said = run(gh, refs, os.environ)
    print("\n".join(said))
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
        summary.writelines(f"- {line}\n" for line in said)
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        output.writelines(f"{key}={value}\n" for key, value in outputs.items())


def selftest():
    class GitHub:
        """Versions 0.9.1 (uploaded), 0.9.2 and on, each at a commit of its own digit. `ends` maps (workflow, commit) to a conclusion."""

        def __init__(self):
            self.refs, self.ends, self.statuses, self.issues, self.runs, self.count = "", {}, {}, {}, {}, 0
            self.tag(1)
            self.statuses["1" * 40] = [{"context": STATUS, "state": "success", "target_url": "https://github.com/o/r/actions/runs/1"}]

        def tag(self, n, ci="success", release="success"):
            self.refs += f"{'f' * 40}\trefs/tags/v0.9.{n}\n{str(n) * 40}\trefs/tags/v0.9.{n}^{{}}\n"
            self.ends.update({("ci", str(n) * 40): ci, ("release", str(n) * 40): release})
            return self

        def __call__(self, *args):
            if args[0] == "issue":
                options = dict(zip(args, args[1:]))
                if args[1] == "create":
                    self.issues[len(self.issues) + 1] = {"title": options["--title"], "body": options["--body"], "state": "open", "by": BOT}
                elif args[1] == "edit":
                    self.issues[int(args[2])]["body"] = options["--body"]
                else:
                    self.issues[int(args[2])]["state"] = "closed"
                return ""
            path = args[1].removeprefix("repos/o/r/")
            if path.startswith("issues?"):
                assert "creator=github-actions%5Bbot%5D&state=open" in path
                return json.dumps([{"number": n, **issue} for n, issue in self.issues.items() if issue["state"] == "open" and issue["by"] == BOT])
            if path.startswith("statuses/"):
                self.statuses.setdefault(path[9:], []).insert(0, dict(pair.split("=", 1) for pair in args[3::2]))
                return "{}"
            if path.startswith("commits/"):
                return json.dumps({"statuses": self.statuses.get(path[8:48], []) and [{"context": "Another", "state": "success", "target_url": "x"}] + self.statuses[path[8:48]]})
            if "/workflows/" in path:
                key = (re.search(r"workflows/(\w+)", path)[1], re.search(r"head_sha=(\w+)", path)[1])
                return json.dumps({"workflow_runs": [{"id": "-".join(key)}] if self.ends[key] else []})
            number, _, jobs = path.removeprefix("actions/runs/").partition("/")
            if jobs:
                assert "filter=all" in jobs, "an earlier attempt can have uploaded it"
                return json.dumps({"jobs": [{"steps": [{"name": UPLOADS, "conclusion": self.runs[number]["step"]}]}, {}]})
            result = self.runs[number]["result"] if number in self.runs else self.ends[tuple(number.split("-"))]
            began = datetime.now(timezone.utc) - timedelta(minutes=self.runs.get(number, {}).get("age", 0))
            return json.dumps({"status": "queued" if result == "running" else "completed", "conclusion": result, "run_started_at": began.strftime("%Y-%m-%dT%H:%M:%SZ")})

        def env(self, number, **more):
            return {"GITHUB_REPOSITORY": "o/r", "GITHUB_EVENT_NAME": "workflow_run", "UPLOAD": "", "GITHUB_SHA": "main", "GITHUB_RUN_ATTEMPT": "1",
                    "GITHUB_SERVER_URL": "https://github.com", "GITHUB_RUN_ID": str(number), **more}

        def start(self, again=None, **more):
            """The version whose upload a start begins, or None. `again` re-runs all jobs of that run."""
            self.count += 1
            self.number = str(again or 100 + self.count)
            if again:
                self.runs[self.number]["result"] = "running"
            self.outputs, self.said = run(self, self.refs, self.env(self.number, **({"GITHUB_RUN_ATTEMPT": "2"} if again else {}), **more))
            if self.outputs.get("version"):
                self.runs[self.number] = {"result": "running", "step": None}
                assert self.outputs["commit"] == self.outputs["version"][-1] * 40, "the commit that was tagged and passed is the one uploaded"
            return self.outputs.get("version")

        def by_hand(self):
            return self.start(GITHUB_EVENT_NAME="workflow_dispatch", UPLOAD="true")

        def ends_with(self, step, result=None):
            self.runs[self.number].update(step=step, result=result or step)

        def allowed(self, version, number):
            try:
                still_due(self, self.refs, self.env(number, VERSION=version))
                return True
            except SystemExit:
                return False

        def open(self):
            return [issue["title"].split()[0] for issue in self.issues.values() if issue["state"] == "open"]

    g = GitHub().tag(2, ci="running")
    assert g.start() is None and not g.issues, "CI can take two hours, and nothing is wrong meanwhile"
    g.ends["ci", "2" * 40] = "success"
    assert g.start() == "0.9.2", "the end of CI starts the upload"
    first = g.number
    assert g.start() is None and g.by_hand() is None and not g.issues, "one upload of a version at a time"
    g.runs[first]["age"] = 91
    assert g.start() is None and g.open() == ["0.9.2"], "one that gets no machine is said while it waits"
    g.runs[first].update(step="success", result="failure")
    assert not g.allowed("0.9.2", first), "a re-run of the job alone sees that it was uploaded, though nothing recorded it"
    assert g.start() is None and not g.open() and g.statuses["2" * 40][0]["state"] == "success", "and so does the next start, which records it"
    assert g.start(again=first) is None and g.by_hand() is None, "never twice, however it is started"
    assert len(g.statuses["2" * 40]) == 2, "and success is recorded once"
    assert GitHub().tag(2, release="running").start() is None

    for ci in ("failure", "cancelled", None):
        g = GitHub().tag(2, ci=ci)
        g.issues[1] = {"title": "0.9.2 hasn't reached the App Store", "body": "", "state": "open", "by": "somebody"}
        assert g.start() is None and g.start() is None and g.open() == ["0.9.2"] * 2, f"CI {ci}: one issue, and nobody else's is taken for it"
        g.ends["ci", "2" * 40] = "success"
        assert g.start() == "0.9.2" and len(g.open()) == 2, "a CI that passes when it is re-run uploads it, and the issue waits for that"
        g.ends_with("success")
        g.start()
        assert g.issues[1]["state"] == "open" and g.issues[2]["state"] == "closed"

    g = GitHub().tag(2, ci="failure")
    g.start()
    before = g.issues[1]["body"]
    g.ends["ci", "2" * 40] = "success"
    g.start()
    failed = g.number
    g.ends_with("failure")
    assert g.start() is None and g.open() == ["0.9.2"], "an upload that failed isn't billed again by itself"
    assert g.issues[1]["body"] != before, "the issue says why it is missing now"
    assert g.start(GITHUB_EVENT_NAME="workflow_dispatch") is None and g.outputs == {"go": "true", "commit": "main"}, "validating uploads nothing"
    assert g.allowed("0.9.2", failed), "re-running the failed job tries again"
    assert g.start(again=failed) == "0.9.2", "so does re-running all of it"
    g.ends_with("failure")
    g.tag(3, ci="failure", release="failure")
    assert g.by_hand() == "0.9.2", "and the way the issue names, though a newer version failed to publish"
    g.ends_with("failure")
    g.tag(4)
    assert g.start() == "0.9.4"
    assert g.allowed("0.9.2", failed)
    g.ends_with("success")
    assert not g.allowed("0.9.2", failed), "until a newer version is uploaded"
    g.start()
    assert not g.open(), "which replaces every one that was missing"
    assert g.start(again=failed) is None and g.by_hand() is None

    for ci in ("running", "failure"):
        g = GitHub().tag(2).tag(3, ci=ci)
        assert g.start() == "0.9.2", f"a newer version whose CI is {ci} doesn't hold back one that is ready"
        g.ends_with("success")
        g.start()
        assert g.open() == (["0.9.3"] if ci == "failure" else []), "and is still said to be missing once the older one is uploaded"
        g.ends["ci", "3" * 40] = "success"
        assert g.start() == "0.9.3"
    assert GitHub().tag(2, ci="failure").by_hand() == "0.9.2", "somebody can decide that a failed CI doesn't matter"
    assert GitHub().tag(2, release="failure").by_hand() is None, "but not upload what isn't published"
    assert GitHub().tag(2).tag(3).start() == "0.9.3", "of two that are ready, only the newest is built"
    assert [name(v) for v, _ in versions("a\trefs/tags/v0.9.99\nb\trefs/tags/v0.10.0\nc\trefs/tags/vendor\n")] == ["0.10.0", "0.9.99"]

    workflows = Path(__file__).resolve().parent.parent / ".github/workflows"
    upload = (workflows / "app-store-upload.yml").read_text(encoding="utf-8")
    for workflow, file in WORKFLOWS.items():
        assert f"\nname: {workflow}\n" in "\n" + (workflows / file).read_text(encoding="utf-8"), f"{file} must be named {workflow}"
    ready, package = upload.split("\n  package:\n")
    for part, text in ((upload, "  workflow_run: { workflows: [CI, Release], types: [completed], branches: [main] }\n"),
                       (upload, '  schedule: [{ cron: "53 * * * *" }]\n'),
                       (ready, "    concurrency: { group: app-store-upload-decision, queue: max }\n"),
                       (package, "    concurrency: { group: app-store-upload, queue: max }\n"),
                       (package, "          ref: ${{ needs.ready.outputs.commit }}\n"),
                       (package, f"      - name: {UPLOADS}\n        if: env.VERSION\n"),
                       (package.split("select -s")[0], "python3 -I .ci/decision/scripts/app-store-upload-due.py --still-due\n")):
        assert text in part, f"app-store-upload.yml needs: {text.strip()}"
    print("app-store-upload-due selftest passed")


if __name__ == "__main__":
    selftest() if sys.argv[1:] == ["--selftest"] else main()
