#!/usr/bin/env python3
"""Decides which published version app-store-upload.yml uploads, and keeps an issue open for one that didn't get there.

  python3 -I scripts/app-store-upload-due.py              reads the variables the workflow sets, and writes its outputs
  python3 -I scripts/app-store-upload-due.py --still-due  fails if $VERSION is uploaded, or a newer one is or is about to be
  python3 -I scripts/app-store-upload-due.py --selftest

What started the run doesn't matter: each one looks at every version newer than the last one uploaded, and picks the newest
that is ready. The commit statuses named STATUS on a version's commit link every run that was started to upload it: "pending"
when it starts, and "success" once one of them has passed its upload step. Apple can accept a package and the step still
fail, so App Store Connect is asked about a version whose upload step may have run and didn't pass (#485).
"""
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime, timedelta, timezone
from functools import cached_property
from pathlib import Path

STATUS = "App Store upload"
PACKAGE = "Package for the Mac App Store"
UPLOADS = "Package, validate and upload"
WORKFLOWS = {"Release": "release.yml", "CI": "ci.yml"}
MISSING = "hasn't reached the App Store"
BOT = "github-actions[bot]"
STUCK = timedelta(minutes=90)
SHOWS = timedelta(minutes=30)  # How long an upload Apple has just accepted may be missing from its list.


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


def since(moment):
    return datetime.now(timezone.utc) - datetime.fromisoformat(moment.replace("Z", "+00:00"))


class Repository:
    def __init__(self, gh, env, apple):
        self.gh, self.env, self.apple, self.repo = gh, env, apple, env["GITHUB_REPOSITORY"]
        self.unclear = {}  # Why it can't be told whether App Store Connect has a version.

    def api(self, path, *more):
        return json.loads(self.gh("api", f"repos/{self.repo}/{path}", *more))

    def record(self, commit, state, url, description):
        self.api(f"statuses/{commit}", "-f", f"state={state}", "-f", f"context={STATUS}", "-f", f"target_url={url}", "-f", f"description={description}")

    def upload(self, version, commit):
        """How far this version's upload got: "none", "uploaded", "running", "stuck", "failed" or "unclear", the run that says so, and if success is recorded."""
        statuses = [s for s in self.api(f"commits/{commit}/statuses?per_page=100") if s["context"] == STATUS]
        for status in statuses:
            if status["state"] == "success":
                return "uploaded", status["target_url"], True
        found = "failed" if statuses else "none", statuses[0]["target_url"] if statuses else None
        tried = []
        for url in dict.fromkeys(s["target_url"] for s in statuses):
            number = url.rsplit("/", 1)[1]
            # The run is read before its jobs, so one that has ended has all its steps.
            started = self.api(f"actions/runs/{number}")
            jobs = self.api(f"actions/runs/{number}/jobs?filter=all&per_page=100")["jobs"]
            # Re-running all of a run can pick a newer version, so the job's name says which one each attempt uploaded.
            for job in jobs:
                if job["name"] != f"{PACKAGE} {name(version)}":
                    continue
                step = {step["name"]: step["conclusion"] for step in job.get("steps", [])}.get(UPLOADS)
                if step == "success":
                    return "uploaded", url, False
                # A machine that was lost leaves no result. Only a job that never got one, or skipped the step, surely sent nothing.
                if job["status"] == "completed" and job["runner_id"] and step != "skipped":
                    tried.append((job["completed_at"], job["started_at"], url))
            # Seen from the run itself, "running" is somebody re-running it.
            if started["status"] != "completed" and number != self.env["GITHUB_RUN_ID"]:
                found = ("stuck" if since(started["run_started_at"]) > STUCK else "running"), url
        if tried:
            ended, began, url = max(tried)
            has = self.has(version, began, ended)
            if has is True:
                return "uploaded", url, False
            if has and found[0] == "failed":
                self.unclear[version] = has
                found = "unclear", url
        return (*found, False)

    @cached_property
    def uploads(self):
        """What App Store Connect says of its uploads, as (version, state, how long ago), or None if that isn't clear. Asked once, however many versions failed."""
        try:
            found = [(upload["cfBundleVersion"], upload["state"]["state"], since(upload["uploadedDate"]) if upload.get("uploadedDate") else None)
                     for upload in (one["attributes"] for one in json.loads(self.apple())["data"])]
        except (OSError, subprocess.SubprocessError, ValueError, LookupError, TypeError, AttributeError):
            return None
        # A list without any finished upload can't show that one is missing, because this app has some.
        return found if any(state == "COMPLETE" for _, state, _ in found) else None

    def has(self, version, began, ended):
        """Whether App Store Connect has this version, whose last upload ran then: True, False, or why that can't be told."""
        if self.uploads is None:
            return "App Store Connect didn't say whether it has this version."
        states = {state for number, state, _ in self.uploads if number == name(version)}
        if "COMPLETE" in states:
            return True
        if states - {"FAILED", "AWAITING_UPLOAD"}:
            return "App Store Connect has it and is still processing it."
        # A failure from before the last upload says nothing of that one.
        if any(number == name(version) and state == "FAILED" and age and age <= since(began) for number, state, age in self.uploads):
            return False
        return since(ended) < SHOWS and "It ended less than 30 minutes ago, and App Store Connect may not show it yet."

    def result(self, file, commit):
        """The conclusion of a workflow's run on a push of this commit, "running", or None if it never ran."""
        runs = self.api(f"actions/workflows/{file}/runs?event=push&branch=main&head_sha={commit}&per_page=1")["workflow_runs"]
        if not runs:
            return None
        # The list can lag behind a run that has just ended.
        last = self.api(f"actions/runs/{runs[0]['id']}")
        return last["conclusion"] if last["status"] == "completed" else "running"

    def report(self, missing, uploaded):
        """One open issue that says what is missing and why, until that version or a newer one is uploaded."""
        ours = {}
        for issue in self.api("issues?creator=github-actions%5Bbot%5D&state=open&per_page=100"):
            title = re.fullmatch(rf"(\d+)\.(\d+)\.(\d+) {MISSING}", issue["title"])
            if title:
                ours[tuple(map(int, title.groups()))] = issue
        for version in [version for version in ours if uploaded and version <= uploaded]:
            self.gh("issue", "close", str(ours.pop(version)["number"]), "-R", self.repo, "--comment", f"{name(uploaded)} is in App Store Connect.")
        if not missing:
            return
        body = "\n\n".join(f"{name(version)}: {why}" for version, why in missing.items())
        if not ours:
            self.gh("issue", "create", "-R", self.repo, "--title", f"{name(max(missing))} {MISSING}", "--body", body)
        elif ours[max(ours)]["body"].strip() != body:
            self.gh("issue", "edit", str(ours[max(ours)]["number"]), "-R", self.repo, "--body", body)


def run(gh, refs, env, apple):
    """The workflow's outputs, and what to say about each version."""
    by_hand = env["GITHUB_EVENT_NAME"] == "workflow_dispatch"
    if by_hand and env["UPLOAD"] != "true":
        return {"go": "true", "commit": env["GITHUB_SHA"]}, ["This only validates main."]
    asked = by_hand or int(env["GITHUB_RUN_ATTEMPT"]) > 1
    repository = Repository(gh, env, apple)
    uploaded, waiting, missing, said = None, [], {}, []
    for version, commit in versions(refs):
        state, url, recorded = repository.upload(version, commit)
        if state == "uploaded":
            uploaded = version
            said.append(f"{name(version)} is in App Store Connect.")
            if not recorded:
                repository.record(commit, "success", url, f"{name(version)} is in App Store Connect")
            break
        waiting.append((version, commit, state, url))

    # Uploads run oldest first and a waiting one gives way to a newer one, so any that is stuck means that all are.
    for version, _, state, url in waiting:
        if state == "stuck":
            missing[version] = f"its upload started more than 90 minutes ago and hasn't ended: {url}. It may be waiting for a machine."
    due = None
    for version, commit, state, url in waiting:
        if state in ("running", "stuck"):
            said.append(f"{name(version)} is being uploaded: {url}")
            break
        if state == "unclear":
            missing[version] = f"its upload was started and didn't finish: {url}. {repository.unclear[version]} The hourly run asks again, and until that is clear nothing builds it again, or an older version."
            break
        if state == "failed" and not asked:
            missing[version] = (f"its upload was started and didn't finish: {url}. It isn't tried again by itself, and neither is an older version, "
                                "because the machine is billed. Once what stopped it is fixed, run the App Store upload workflow on main with upload=true.")
            break
        results = {workflow: repository.result(file, commit) for workflow, file in WORKFLOWS.items()}
        bad = [f"{workflow} hasn't passed on its commit ({result or 'it never ran'})." for workflow, result in results.items() if result not in ("success", "running")]
        if bad:
            missing[version] = " ".join(bad) + " It is uploaded by itself once that passes."
        elif "running" in results.values():
            said.append(f"{name(version)} waits for {' and '.join(w for w, r in results.items() if r == 'running')}.")
        else:
            due = version, commit
            said.append(f"{name(version)} is ready, so it goes to App Store Connect.")
            break
    repository.report(missing, uploaded)
    said += [f"{name(version)} {MISSING}: {why}" for version, why in missing.items()]
    if not due:
        return {}, said
    version, commit = due
    repository.record(commit, "pending", f"{env['GITHUB_SERVER_URL']}/{repository.repo}/actions/runs/{env['GITHUB_RUN_ID']}", f"{name(version)} is being uploaded")
    return {"go": "true", "commit": commit, "version": name(version)}, said


def still_due(gh, refs, env, apple):
    """Asked on the billed machine: it can have been waited for a long time, and "Re-run failed jobs" starts there without asking run()."""
    repository = Repository(gh, env, apple)
    for version, commit in versions(refs):
        state = repository.upload(version, commit)[0]
        if state in ("uploaded", "running", "stuck"):
            raise SystemExit(f"::error::{name(version)} is {'already in' if state == 'uploaded' else 'on its way to'} App Store Connect, so {env['VERSION']} isn't built.")
        if state == "unclear":
            raise SystemExit(f"::error::{env['VERSION']} isn't built, because of {name(version)}: {repository.unclear[version]}")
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
    apple = lambda: read("node", str(Path(__file__).with_name("app-store-uploads.mjs")), tries=3)
    refs = read("git", "ls-remote", "--tags", "origin")
    if sys.argv[1:] == ["--still-due"]:
        return still_due(gh, refs, os.environ, apple)
    outputs, said = run(gh, refs, os.environ, apple)
    print("\n".join(said))
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
        summary.writelines(f"- {line}\n" for line in said)
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        output.writelines(f"{key}={value}\n" for key, value in outputs.items())


def selftest():
    def upload(version, state, ago=None):
        date = {} if ago is None else {"uploadedDate": (datetime.now(timezone(timedelta(hours=-8))) - timedelta(minutes=ago)).isoformat(timespec="seconds")}
        return {"type": "buildUploads", "attributes": {"cfBundleVersion": version, "state": {"state": state, "errors": []}, **date}}

    class GitHub:
        """Versions 0.9.1 (uploaded), 0.9.2 and on, each at a commit of its own digit. `ends` maps (workflow, commit) to a conclusion."""

        def __init__(self):
            self.refs, self.ends, self.statuses, self.issues, self.runs, self.count = "", {}, {}, {}, {}, 0
            self.uploads, self.asked = {"0.9.1": "COMPLETE"}, 0
            self.tag(1)
            self.statuses["1" * 40] = [{"context": STATUS, "state": "success", "target_url": "https://github.com/o/r/actions/runs/1"}]

        def tag(self, n, ci="success", release="success"):
            self.refs += f"{'f' * 40}\trefs/tags/v0.9.{n}\n{str(n) * 40}\trefs/tags/v0.9.{n}^{{}}\n"
            self.ends.update({("ci", str(n) * 40): ci, ("release", str(n) * 40): release})
            return self

        def apple(self):
            """`uploads` maps a version to its state, or is a whole answer or an error."""
            self.asked += 1
            if isinstance(self.uploads, Exception):
                raise self.uploads
            return json.dumps({"data": [upload(*one) for one in self.uploads.items()]} if isinstance(self.uploads, dict) and "data" not in self.uploads else self.uploads)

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
                assert path[48:].startswith("/statuses?"), "every run that was started for it counts, not only the last"
                return json.dumps([{"context": "Another", "state": "success", "target_url": "x"}, *self.statuses.get(path[8:48], [])])
            if "/workflows/" in path:
                key = (re.search(r"workflows/(\w+)", path)[1], re.search(r"head_sha=(\w+)", path)[1])
                return json.dumps({"workflow_runs": [{"id": "-".join(key)}] if self.ends[key] else []})
            number, _, jobs = path.removeprefix("actions/runs/").partition("/")
            if jobs:
                assert "filter=all" in jobs, "an earlier attempt can have uploaded it"
                run = self.runs[number]
                began, ended = ((datetime.now(timezone.utc) - timedelta(minutes=run.get("ended", 60) + more)).strftime("%Y-%m-%dT%H:%M:%SZ") for more in (20, 0))
                return json.dumps({"jobs": [{"name": f"{PACKAGE} {version}", "status": status, "started_at": began, "completed_at": ended if status == "completed" else None, "runner_id": 0 if step == "no machine" else 7,
                                             "steps": [] if step in ("lost", "no machine") else [{"name": UPLOADS, "conclusion": step}]}
                                            for version, step, status in [(run["version"], run["step"], "queued" if run["result"] == "running" else "completed"),
                                                                          *((*one, "completed") for one in run["earlier"])]] + [{"name": "Another"}]})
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
                last = self.runs[self.number]
                last.update(result="running", version=None, step=None, earlier=[(last["version"], last["step"]), *last["earlier"]])
            self.outputs, self.said = run(self, self.refs, self.env(self.number, **({"GITHUB_RUN_ATTEMPT": "2"} if again else {}), **more), self.apple)
            if self.outputs.get("version"):
                last = self.runs.get(self.number)
                self.runs[self.number] = {"result": "running", "version": self.outputs["version"], "step": None,
                                          "earlier": last["earlier"] if last else []}
                assert self.outputs["commit"] == self.outputs["version"][-1] * 40, "the commit that was tagged and passed is the one uploaded"
            return self.outputs.get("version")

        def by_hand(self):
            return self.start(GITHUB_EVENT_NAME="workflow_dispatch", UPLOAD="true")

        def ends_with(self, step, result=None):
            self.runs[self.number].update(step=step, result=result or step)

        def allowed(self, version, number):
            try:
                still_due(self, self.refs, self.env(number, VERSION=version), self.apple)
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
    g.tag(3, ci="failure")
    g.start()
    assert g.open() == ["0.9.2"] and "0.9.2: its upload" in g.issues[1]["body"] and "0.9.3: CI" in g.issues[1]["body"], "one issue says all that is missing"
    for ci in ("running", "failure"):
        g.ends["ci", "3" * 40] = ci
        assert g.by_hand() == "0.9.2", f"what the issue advises never uploads a newer version whose CI is {ci}"
        g.ends_with("failure")
    second = g.number
    g.runs[failed]["result"] = "running"
    assert g.start() is None and not g.allowed("0.9.2", second), "one run at a time, whichever was started first"
    g.runs[failed].update(result="success", step="success")
    assert not g.allowed("0.9.2", second) and g.by_hand() is None and g.open() == ["0.9.3"], "an upload by an earlier run counts"
    g.ends["ci", "3" * 40] = "success"
    assert g.start() == "0.9.3"
    g.ends_with("success")
    g.start()
    assert not g.open()

    for ci in ("running", "failure"):
        g = GitHub().tag(2).tag(3, ci=ci)
        assert g.start() == "0.9.2", f"a newer version whose CI is {ci} doesn't hold back one that is ready"
        g.ends_with("success")
        g.start()
        assert g.open() == (["0.9.3"] if ci == "failure" else []), "and is still said to be missing once the older one is uploaded"
        g.ends["ci", "3" * 40] = "success"
        assert g.start() == "0.9.3"

    g = GitHub().tag(2).tag(3)
    assert g.start() == "0.9.3", "of two that are ready, only the newest is built"
    g.ends_with("failure")
    assert g.start() is None, "and what stopped it isn't billed again for an older one"

    for step in ("failure", "success"):
        g = GitHub().tag(2)
        g.start()
        older = g.number
        g.ends_with("success", result="failure")
        g.tag(3)
        assert g.start() == "0.9.3"
        g.ends_with("failure")
        g.start()
        assert g.open() == ["0.9.3"]
        assert g.start(again=older) == "0.9.3" and g.allowed("0.9.3", older), "a run that uploaded an older version can be re-run for a newer one"
        g.ends_with(step)
        g.start()
        assert (g.statuses["3" * 40][0]["state"] == "success") == (step == "success"), "and what it uploaded before doesn't count for the newer one"
        assert g.open() == ([] if step == "success" else ["0.9.3"])

    g = GitHub().tag(2)
    g.start()
    g.ends_with("failure")
    g.start()
    assert g.open() == ["0.9.2"]
    g.tag(3)
    assert g.start() == "0.9.3"
    g.ends_with("success")
    g.start()
    assert not g.open(), "a newer version's upload closes the issue of one that never got there"

    def failed_upload(step="failure", **run):
        g = GitHub().tag(2)
        g.start()
        assert g.allowed("0.9.2", g.number) and not g.asked, "a first upload doesn't depend on what App Store Connect says"
        g.ends_with(step, result="failure")
        g.runs[g.number].update(run)
        return g

    for step in ("failure", "cancelled", "lost"):
        g = failed_upload(step)
        g.start()
        assert g.open() == ["0.9.2"]
        g.uploads["0.9.2"] = "COMPLETE"
        assert not g.allowed("0.9.2", g.number), "re-running the job alone doesn't build what Apple has"
        assert g.by_hand() is None and not g.open() and g.statuses["2" * 40][0]["state"] == "success", f"an upload step that ended as {step} and that Apple accepted counts"
        asked = g.asked
        assert g.start() is None and g.asked == asked, "and Apple isn't asked again once that is recorded"

        for state in (None, "FAILED", "AWAITING_UPLOAD"):
            g = failed_upload(step)
            first = g.number
            if state:
                g.uploads["0.9.2"] = state
            assert g.start() is None and g.open() == ["0.9.2"] and "upload=true" in g.issues[1]["body"], "one Apple doesn't have isn't billed again by itself"
            assert g.allowed("0.9.2", first) and g.by_hand() == "0.9.2", f"and can be tried again when it is {state}"

    broken = [subprocess.CalledProcessError(1, "node"), subprocess.TimeoutExpired("node", 60), FileNotFoundError("node"), [], {"data": None}, {"data": {}}, {"data": []},
              {"data": [{}]}, {"data": [None]}, {"data": [{"attributes": None}]}, {"data": [upload("0.9.1", "COMPLETE"), {"attributes": {"cfBundleVersion": "0.9.2", "state": {"state": "FAILED"}, "uploadedDate": 5}}]}, {"data": [upload("0.9.1", "FAILED")]}, {"data": [upload("0.9.2", "COMPLETE"), {"attributes": {"cfBundleVersion": "0.9.1"}}]}]
    for answer in [*broken, *({"0.9.1": "COMPLETE", "0.9.2": state} for state in ("PROCESSING", "NEW_STATE"))]:
        g = failed_upload(ended=23 * 60)
        first, g.uploads = g.number, answer
        assert g.start() is None and g.by_hand() is None and g.start(again=first) is None and g.open() == ["0.9.2"], f"{answer} isn't taken for uploaded, and nothing is built on it"
        g.runs[first]["result"] = "failure"
        assert not g.allowed("0.9.2", first) and g.statuses["2" * 40][0]["state"] == "pending"
        g.start()
        assert "upload=true" not in g.issues[1]["body"], "and nobody is told to try again"
        g.uploads = {"0.9.2": "COMPLETE"}
        assert g.start() is None and not g.open(), "a clear answer later settles it"

    g = failed_upload(ended=5)
    first = g.number
    assert g.by_hand() is None and g.open() == ["0.9.2"], "an upload Apple has just accepted may be missing from its list"
    g.runs[first]["ended"] = 31
    assert g.by_hand() == "0.9.2"
    g.ends_with("failure")
    g.runs[g.number]["ended"] = 5
    assert g.by_hand() is None, "and the last attempt is the one that decides, not an older one"

    g = failed_upload(ended=5)
    first = g.number
    g.uploads = {"data": [upload("0.9.1", "COMPLETE"), upload("0.9.2", "FAILED", ago=10)]}
    assert g.start() is None and "upload=true" in g.issues[1]["body"] and g.allowed("0.9.2", first), "one Apple already says failed needs no wait"
    assert g.by_hand() == "0.9.2"
    g.ends_with("failure")
    g.runs[first]["ended"], g.runs[g.number]["ended"] = 40, 5
    g.uploads["data"][1] = upload("0.9.2", "FAILED", ago=45)
    assert g.by_hand() is None and "may not show it yet" in g.issues[1]["body"], "but a failure from before the last attempt says nothing of that one"

    for step in ("skipped", "no machine"):
        g = failed_upload(step, ended=5)
        g.uploads = broken[0]
        assert g.by_hand() == "0.9.2" and not g.asked, f"{step}: nothing was sent, so it is tried again without asking"
        g.runs[g.number]["earlier"].append(("0.9.2", "failure"))
        g.ends_with(step, result="failure")
        assert g.by_hand() is None and g.asked, "unless an earlier attempt can have sent it"

    g = failed_upload()
    g.uploads = broken[0]
    for n in range(3, 9):
        g.tag(n)
        assert g.start() == f"0.9.{n}", "a new version starts though Apple can't be asked"
        g.ends_with("failure")
    g.asked = 0
    assert g.start() is None and g.asked == 1 and "0.9.8: its upload" in g.issues[1]["body"], "one question, however many versions failed"
    g.uploads = {"0.9.4": "COMPLETE"}
    g.start()
    assert g.open() == ["0.9.8"] and g.statuses["4" * 40][0]["state"] == "success", "one Apple has counts while a newer one is missing"

    g, waiting = GitHub(), []
    for n in range(2, 6):
        g.tag(n)
        assert g.start() == f"0.9.{n}"
        waiting.append(g.number)
        for number in waiting:
            g.runs[number]["age"] = g.runs[number].get("age", -60) + 60
        g.start()
        assert g.open() == ([] if n < 4 else ["0.9.2"]), "a stuck machine is said once, though newer versions keep coming"
    assert [g.allowed(f"0.9.{n}", number) for n, number in zip(range(2, 6), waiting)] == [False, False, False, True], "and builds only the newest when it is back"
    assert [name(v) for v, _ in versions("a\trefs/tags/v0.9.99\nb\trefs/tags/v0.10.0\nc\trefs/tags/vendor\n")] == ["0.10.0", "0.9.99"]

    workflows = Path(__file__).resolve().parent.parent / ".github/workflows"
    workflow_text = (workflows / "app-store-upload.yml").read_text(encoding="utf-8")
    for workflow, file in WORKFLOWS.items():
        assert f"\nname: {workflow}\n" in "\n" + (workflows / file).read_text(encoding="utf-8"), f"{file} must be named {workflow}"
    ready, package = workflow_text.split("\n  package:\n")
    keys = "".join(f"          {key}: ${{{{ secrets.{secret} }}}}\n" for key, secret in (
        ("ASC_KEY_ID", "ASC_API_KEY_ID"), ("ASC_ISSUER_ID", "ASC_API_ISSUER_ID"), ("ASC_KEY_BASE64", "ASC_API_KEY_P8_BASE64")))
    for part, text in ((workflow_text, "  workflow_run: { workflows: [CI, Release], types: [completed], branches: [main] }\n"),
                       (workflow_text, '  schedule: [{ cron: "53 * * * *" }]\n'),
                       (ready, "    concurrency: { group: app-store-upload-decision, queue: max }\n"),
                       (ready, "    permissions: { contents: read, actions: read, statuses: write, issues: write }\n"),
                       (package, "    if: needs.ready.outputs.go == 'true'\n    concurrency: { group: app-store-upload, queue: max }\n"),
                       (package, f"    name: {PACKAGE} ${{{{ needs.ready.outputs.version }}}}\n"),
                       (package, "      VERSION: ${{ needs.ready.outputs.version }}"),
                       (package, "          ref: ${{ needs.ready.outputs.commit }}\n"),
                       (package, f"      - name: {UPLOADS}\n        if: env.VERSION\n        run: ./scripts/package-app-store.sh --upload\n"),
                       (ready, f"          UPLOAD: ${{{{ inputs.upload }}}}\n{keys}        run: python3 -I scripts/app-store-upload-due.py\n"),
                       (package.split("select -s")[0], f"        if: env.VERSION\n        env:\n          GH_TOKEN: ${{{{ github.token }}}}\n{keys}"
                                                       "        run: python3 -I .ci/decision/scripts/app-store-upload-due.py --still-due\n\n")):
        assert text in part, f"app-store-upload.yml needs: {text.strip()}"
    print("app-store-upload-due selftest passed")


if __name__ == "__main__":
    selftest() if sys.argv[1:] == ["--selftest"] else main()
