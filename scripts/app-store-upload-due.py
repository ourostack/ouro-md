#!/usr/bin/env python3
"""Decides whether app-store-upload.yml uploads the newest published version, and keeps an issue open while it is missing.

  python3 -I scripts/app-store-upload-due.py              reads the variables the workflow sets, and writes its outputs
  python3 -I scripts/app-store-upload-due.py --selftest

What started the run doesn't matter: each one looks only at the newest version, because app-store.yml sends no other to App
Review. A commit status named STATUS on that version's commit records its upload: "pending" once it is started, and "success"
once App Store Connect has it. Runs take turns, so "pending" seen here is an upload that ended without getting there.
"""
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

STATUS = "App Store upload"
WORKFLOWS = {"Release": "release.yml", "CI": "ci.yml"}
MISSING = "hasn't reached the App Store"


def newest(refs):
    """The highest version tag and its commit, from `git ls-remote --tags`. An annotated tag's commit is on its ^{} line."""
    found = {}
    for line in refs.splitlines():
        sha, _, ref = line.partition("\t")
        tag = re.fullmatch(r"refs/tags/v(\d+)\.(\d+)\.(\d+)(\^\{\})?", ref)
        if tag:
            version = tuple(int(tag[n]) for n in (1, 2, 3))
            if tag[4] or version not in found:
                found[version] = sha
    version = max(found)
    return ".".join(map(str, version)), found[version]


def decide(version, status, results, by_hand, rerun):
    """What to do: "upload", "wait", "missing" or "done", and why. `results` gives each workflow's conclusion or "running"."""
    if status and status["state"] == "success":
        return "done", f"{version} is in App Store Connect."
    if by_hand:
        return "upload", f"{version} is uploaded because somebody asked for it."
    if status and not rerun:
        return "missing", (f"Its upload was started and didn't finish: {status['target_url']}. Once what stopped it is fixed, "
                           "run the App Store upload workflow on main with upload=true.")
    for name, result in results().items():
        if result == "running":
            return "wait", f"{version} waits for {name}. This looks again when that ends."
        if result != "success":
            return "missing", f"{name} hasn't passed on its commit ({result or 'it never ran'}). It is uploaded by itself once that passes."
    return "upload", f"{version} is published and CI passed, so it goes to App Store Connect."


def run(gh, refs, main_version, env):
    repo = env["GITHUB_REPOSITORY"]
    version, commit = newest(refs)
    by_hand = env["GITHUB_EVENT_NAME"] == "workflow_dispatch"
    if by_hand and env["UPLOAD"] != "true":
        return {"go": "true", "commit": env["GITHUB_SHA"]}, "This only validates main."
    if by_hand and main_version != version:
        raise SystemExit(f"::error::main is {main_version}, and the newest published version is {version}. "
                         f"{main_version} is uploaded by itself once Release has published it.")

    def api(path, *more):
        return json.loads(gh("api", f"repos/{repo}/{path}", *more))

    def results():
        found = {}
        for name, file in WORKFLOWS.items():
            runs = api(f"actions/workflows/{file}/runs?event=push&branch=main&head_sha={commit}&per_page=1")["workflow_runs"]
            # The list can lag behind a run that has just ended.
            last = api(f"actions/runs/{runs[0]['id']}") if runs else {"status": "completed", "conclusion": None}
            found[name] = last["conclusion"] if last["status"] == "completed" else "running"
        return found

    status = next((s for s in api(f"commits/{commit}/status?per_page=100")["statuses"] if s["context"] == STATUS), None)
    what, why = decide(version, status, results, by_hand, int(env["GITHUB_RUN_ATTEMPT"]) > 1)

    title = f"{version} {MISSING}"
    if what in ("missing", "done"):
        listed = json.loads(gh("issue", "list", "-R", repo, "--author", "app/github-actions", "--limit", "200", "--json", "number,title,body"))
        ours = [issue for issue in listed if issue["title"].endswith(MISSING)]
        same = next((issue for issue in ours if issue["title"] == title), None)
        if what == "done":
            for issue in ours:
                gh("issue", "close", str(issue["number"]), "-R", repo, "--comment", why)
        elif not same:
            gh("issue", "create", "-R", repo, "--title", title, "--body", why)
        elif same["body"].strip() != why:
            gh("issue", "edit", str(same["number"]), "-R", repo, "--body", why)
    if what != "upload":
        return {}, why if what != "missing" else f"{title}. {why}"

    url = f"{env['GITHUB_SERVER_URL']}/{repo}/actions/runs/{env['GITHUB_RUN_ID']}"
    api(f"statuses/{commit}", "-f", "state=pending", "-f", f"context={STATUS}", "-f", f"target_url={url}", "-f", f"description={version} is being uploaded")
    return {"go": "true", "commit": env["GITHUB_SHA"] if by_hand else commit, "version": version, "version-commit": commit}, why


def read(*command, tries=4):
    for left in reversed(range(tries)):
        try:
            return subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True, timeout=60).stdout
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            if not left:
                raise
            time.sleep(20)


def main():
    outputs, why = run(lambda *args: read("gh", *args, tries=1 if args[:2] == ("issue", "create") else 4),
                       read("git", "ls-remote", "--tags", "origin"), read("./scripts/verify-release-version.sh", "--print").strip(), os.environ)
    print(why)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
        summary.write(why + "\n")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        output.writelines(f"{name}={value}\n" for name, value in outputs.items())


def selftest():
    a, b, m = "a" * 40, "b" * 40, "m" * 40

    class GitHub:
        """v0.9.214 at a, and v0.9.215 at b once `tag` is called. `runs` maps (workflow, commit) to a conclusion or "running"."""

        def __init__(self, **runs):
            self.refs, self.runs = f"{a}\trefs/tags/v0.9.214\n{'c' * 40}\trefs/tags/vendor\n", {("ci", a): "success", ("release", a): "success"}
            self.runs.update({(name, a): result for name, result in runs.items()})
            self.statuses, self.issues = {}, {}

        def tag(self, ci="success", release="success"):
            self.refs += f"{'d' * 40}\trefs/tags/v0.9.215\n{b}\trefs/tags/v0.9.215^{{}}\n"
            self.runs.update({("ci", b): ci, ("release", b): release})

        def __call__(self, *args):
            if args[0] == "issue":
                options = dict(zip(args, args[1:]))
                if args[1] == "list":
                    return json.dumps([{"number": n, "title": t, "body": body} for n, (t, body) in self.issues.items()])
                if args[1] == "create":
                    self.issues[len(self.issues) + 1] = (options["--title"], options["--body"])
                elif args[1] == "edit":
                    self.issues[int(args[2])] = (self.issues[int(args[2])][0], options["--body"])
                else:
                    del self.issues[int(args[2])]
                return ""
            path = args[1].removeprefix("repos/o/r/")
            if path.startswith("statuses/"):
                self.statuses[path[9:]] = dict(pair.split("=", 1) for pair in args[3::2])
                return "{}"
            if path.startswith("commits/"):
                return json.dumps({"statuses": [self.statuses[path[8:48]]] if path[8:48] in self.statuses else []})
            if "/workflows/" in path:
                key = (re.search(r"workflows/(\w+)", path)[1], re.search(r"head_sha=(\w+)", path)[1])
                return json.dumps({"workflow_runs": [{"id": "/".join(key)}] if self.runs[key] else []})
            result = self.runs[tuple(path.removeprefix("actions/runs/").split("/"))]
            return json.dumps({"status": "in_progress", "conclusion": None} if result == "running" else {"status": "completed", "conclusion": result})

        def start(self, event="workflow_run", upload="", attempt="1", main_version="0.9.214"):
            """The version uploaded by a start, or None."""
            env = {"GITHUB_REPOSITORY": "o/r", "GITHUB_EVENT_NAME": event, "UPLOAD": upload, "GITHUB_SHA": m, "GITHUB_RUN_ATTEMPT": attempt,
                   "GITHUB_SERVER_URL": "https://github.com", "GITHUB_RUN_ID": "7"}
            self.outputs, self.why = run(self, self.refs, main_version, env)
            return self.outputs.get("version")

        def uploaded(self, commit=a):
            self.statuses[commit]["state"] = "success"

        def titles(self):
            return [title for title, _ in self.issues.values()]

    g = GitHub(ci="running")
    assert g.start() is None and not g.issues, "CI can take two hours, and nothing is wrong meanwhile"
    g.runs["ci", a] = "success"
    assert g.start() == "0.9.214" and g.outputs["commit"] == a, "the end of CI uploads the commit that was tagged"
    g.uploaded()
    assert g.start() is None and g.start(attempt="2") is None and g.start("workflow_dispatch", "true") is None, "never twice, however it is started"
    assert GitHub(release="running").start() is None

    for ci in ("failure", "cancelled", None):
        g = GitHub(ci=ci)
        assert g.start() is None and g.start() is None and g.titles() == ["0.9.214 hasn't reached the App Store"], f"CI {ci}: one issue"
        g.runs["ci", a] = "success"
        assert g.start() == "0.9.214" and g.issues, "a CI that passes when it is re-run uploads it, and the issue waits for that"
        g.uploaded()
        g.start()
        assert not g.issues

    g = GitHub()
    g.start()
    assert g.start() is None and g.issues, "an upload that failed, ran out of time or got no machine is said, and isn't billed again by itself"
    assert g.start("workflow_dispatch") is None and g.outputs == {"go": "true", "commit": m} and g.issues, "validating uploads nothing"
    assert g.start(attempt="2") == "0.9.214", "a person who re-runs it asks for another try"
    assert g.start("workflow_dispatch", "true") == "0.9.214" and g.outputs["commit"] == m and g.outputs["version-commit"] == a
    g.tag(ci="running")
    assert g.start() is None and g.titles() == ["0.9.214 hasn't reached the App Store"]
    g.runs["ci", b] = "success"
    assert g.start() == "0.9.215" and g.outputs["commit"] == b
    g.uploaded(b)
    g.start()
    assert not g.issues, "a newer version replaces the one that was missing"

    g = GitHub(ci="failure")
    g.tag()
    g.start()
    g.uploaded(b)
    g.runs["ci", a] = "success"
    assert g.start() is None, "an older version that passes late is not built"
    try:
        g.start("workflow_dispatch", "true", main_version="0.9.216")
        raise AssertionError("main's version isn't published yet")
    except SystemExit:
        pass
    assert newest(f"{a}\trefs/tags/v0.9.99\n{b}\trefs/tags/v0.10.0\n") == ("0.10.0", b)

    workflows = Path(__file__).resolve().parent.parent / ".github/workflows"
    upload = (workflows / "app-store-upload.yml").read_text(encoding="utf-8")
    for name, file in WORKFLOWS.items():
        assert f"\nname: {name}\n" in "\n" + (workflows / file).read_text(encoding="utf-8"), f"{file} must be named {name}"
    assert "workflow_run: { workflows: [CI, Release], types: [completed], branches: [main] }" in upload
    assert f"\n  STATUS: {STATUS}\n" in upload
    print("app-store-upload-due selftest passed")


if __name__ == "__main__":
    selftest() if sys.argv[1:] == ["--selftest"] else main()
