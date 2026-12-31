#!/usr/bin/env python3
"""Keeps the merge queue moving when a build in it fails (merge-queue.yml runs this).

    python3 -I scripts/merge-queue.py             # does what's needed, and says what
    python3 -I scripts/merge-queue.py --dry-run   # only says it
    python3 -I scripts/merge-queue.py --selftest

Each build in the queue holds its own pull request and everything ahead of it, and a build that passes lands them all. ci.yml
tests one queue build at a time, and of those waiting GitHub keeps only the newest. So finished pull requests land together on
one Mac run, and usually this has nothing to do (#433).

When a build fails, one of the changes in it may be at fault, or it was chance, or something outside the queue broke. This
tries the failed jobs once more. If they fail again it tests the build halfway to the failure, and so on, until the first build
that fails has nothing untested ahead of it. If that one fails twice it leaves the queue, so nothing waits for it, and is judged
outside: it's told to fix it only if the same job failed again while CI passed without it (this runs CI on main to find out, if
nothing else has). Otherwise it goes back in. GitHub drops a failed build from the front by itself, and those are judged alike.

It only ever starts CI's own runs, so every result is a real one, and it keeps no notes: it reads the runs, the queue and each
pull request's history afresh every time.
"""
import calendar
import json
import os
import subprocess
import sys
import time

WORKFLOW = "ci.yml"
TRIES = 2
# Failures further apart than this say nothing together: each may have been chance, or an outage of its own.
TOGETHER = 6 * 60 * 60
# A run this new can belong to a build the queue doesn't list yet.
SETTLED = 5 * 60
# How long after CI failed on main itself to try the same commit again, twice as long each time. An outage has to end.
BROKEN = 60 * 60
# A build that has had no run for this long won't get one: GitHub starts it within seconds.
LOST = 15 * 60
# GitHub refuses to put a pull request back for passing reasons too, so its author only hears of it after this long.
REFUSED = 2 * 60 * 60


def seconds(stamp):
    return calendar.timegm(time.strptime(stamp, "%Y-%m-%dT%H:%M:%SZ"))


def verdict(failed, on_main, now):
    """What a pull request that failed in the queue needs: retry, control (run CI on main), blame, or None to wait.

    failed: its tries that failed, oldest first. on_main: CI's runs without it, each with a state, when it began and ended,
    whether it was asked for (and so runs nothing but the required checks), and whether it's of main as it is now."""
    last = failed[-1]
    near = [t for t in failed if t["ended"] > last["ended"] - TOGETHER and set(t["jobs"]) & set(last["jobs"])]
    if len(near) < TRIES:
        return "retry"
    since = sorted((r for r in on_main if r["began"] >= near[0]["began"]), key=lambda r: r["began"])
    if any(r["state"] == "going" for r in on_main):
        return None
    if since and since[-1]["state"] == "passed":
        # One that passed only after the last failure doesn't tell it from an outage that has ended.
        return "blame" if since[-1]["began"] <= last["ended"] else "retry"
    broken = [r for r in since if r["state"] == "failed" and r["asked"]]
    if broken and broken[-1]["now"] and now - broken[-1]["ended"] <= BROKEN * 2 ** (len(broken) - 1):
        return None
    return "control"


def decide(builds):
    """What to do next, as (action, place) or None. builds, front first: `state` is passed, failed, going or none (its run
    was replaced before it started), and `failures` is how often it failed.

    The newest one waiting is replaced when a run is started again, which is what makes room for the one that's asked for."""
    good = max((i for i, b in enumerate(builds) if b["state"] == "passed"), default=-1)
    after = range(good + 1, len(builds))
    bad = next((i for i in after if builds[i]["state"] == "failed"), None)
    if bad is None:
        # GitHub starts the newest by itself. This is for when its run was lost.
        return None if not after or any(builds[i]["state"] == "going" for i in after) else ("test", after[-1])
    ahead, behind = range(good + 1, bad), builds[bad + 1:]
    if any(builds[i]["state"] == "going" for i in ahead):
        return None
    elsewhere = sum(b["failures"] for b in behind)
    if not elsewhere and any(b["state"] == "going" for b in behind):
        # It holds the same change, so it's a second try, and if it passes they all land.
        return None
    if builds[bad]["failures"] + (elsewhere if ahead else 0) < TRIES:
        return "retry", bad
    return ("test", ahead[(len(ahead) - 1) // 2]) if ahead else ("remove", bad)


def gh(*args):
    done = subprocess.run(["gh", *args], capture_output=True, text=True)
    if done.returncode:
        sys.exit(f"::error::gh {' '.join(args)[:200]}: {done.stderr.strip()}")
    return done.stdout


def api(path, *more):
    return json.loads(gh("api", path, *more) or "null")


REPO = os.environ.get("GITHUB_REPOSITORY", "")
QUEUE = """query($owner:String!,$name:String!){repository(owner:$owner,name:$name){
  defaultBranchRef{target{... on Commit{history(first:50){nodes{oid}}}}}
  mergeQueue{entries(first:50){nodes{position headCommit{oid committedDate} pullRequest{id number}}}}
  pullRequests(states:OPEN,first:100,orderBy:{field:UPDATED_AT,direction:DESC}){nodes{id number isDraft isInMergeQueue headRefOid
    comments(last:30){nodes{createdAt body author{login __typename}}}
    timelineItems(last:30,itemTypes:[ADDED_TO_MERGE_QUEUE_EVENT,REMOVED_FROM_MERGE_QUEUE_EVENT,PULL_REQUEST_COMMIT,HEAD_REF_FORCE_PUSHED_EVENT]){nodes{
      __typename ... on RemovedFromMergeQueueEvent{createdAt reason actor{login} beforeCommit{oid}}}}}}}}"""
QUEUED = "query($id:ID!){node(id:$id){... on PullRequest{mergeQueueEntry{headCommit{oid}}}}}"


def graphql(query, **fields):
    return api("graphql", "-f", f"query={query}", *(part for k, v in fields.items() for part in ("-f", f"{k}={v}")))["data"]


def broke(job):
    """Whether this job failed. GitHub calls one that ran out of time cancelled, and only its annotation says otherwise."""
    if job["conclusion"] != "cancelled":
        return job["conclusion"] in ("failure", "timed_out")
    return bool(job["steps"]) and any("exceeded the maximum execution time" in (note["message"] or "")
                                      for note in api(f"repos/{REPO}/check-runs/{job['id']}/annotations"))


def tries(run, jobs):
    """The tries of this run that failed, oldest first: when each began and ended, which jobs failed, its page and its number.
    One counts as soon as a job in it fails, whatever becomes of the rest: GitHub may drop the build and stop the run then."""
    found = []
    for attempt in sorted({j["run_attempt"] for j in jobs}):
        failed = [j for j in jobs if j["run_attempt"] == attempt and j["status"] == "completed" and broke(j)]
        if failed:
            found.append({"began": seconds(min(j["started_at"] for j in failed)), "ended": seconds(max(j["completed_at"] for j in failed)),
                          "jobs": [j["name"] for j in failed], "url": f"{run['html_url']}/attempts/{attempt}", "attempt": attempt})
    return found


def failed_tries(run):
    if not run or (run["conclusion"] == "success" and run["run_attempt"] == 1):
        return []
    return tries(run, api(f"repos/{REPO}/actions/runs/{run['id']}/jobs?filter=all&per_page=100")["jobs"])


def state(run, failed=()):
    if not run:
        return "none"
    if run["status"] != "completed":
        return "going"
    if run["conclusion"] == "success":
        return "passed"
    if run["conclusion"] in ("failure", "timed_out") or any(t["attempt"] == run["run_attempt"] for t in failed):
        return "failed"
    return "none"


def removals(pull):
    """This pull request's removals from the queue since its branch last changed, and whether the newest is where it stands."""
    since = []
    for item in pull["timelineItems"]["nodes"]:
        if item["__typename"] in ("PullRequestCommit", "HeadRefForcePushedEvent"):
            since = []
        else:
            since.append(item)
    out = bool(since) and since[-1]["__typename"] == "RemovedFromMergeQueueEvent" and not pull["isInMergeQueue"]
    return [i for i in since if i["__typename"] == "RemovedFromMergeQueueEvent"], out


def left_over(runs, builds, landed, now):
    """Runs of builds that left the queue, or landed with a newer one. They decide nothing any more, and would keep the next
    build waiting. main's tip stays: its run landed it, and may be a few seconds from done."""
    here = {b["commit"] for b in builds} | set(landed[:1])
    return [r for r in runs if r["status"] != "completed" and r["head_sha"] not in here and now - seconds(r["created_at"]) > SETTLED]


MARK = "<!-- ouro-merge-queue: {head} -->"
AGAIN = "Then queue it again with `gh ouro-pr merge {number}`."
NOTES = {
    "failed": """This left the merge queue because its checks fail there. They failed {failures} with this change in, and CI passed without it: [the failed run]({url}) shows what broke ({jobs}).

They may pass on this branch and fail only together with what merged since, so bring the branch up to date with `main`, then fix it. """ + AGAIN,
    "merge_conflict": """This left the merge queue because it conflicts with `main` or with a change ahead of it. The queue replays each commit by itself, so a branch can conflict here and still merge cleanly.

Bring the branch up to date with `main` and make it one commit: `git fetch origin && git merge origin/main && git reset --soft origin/main && git commit`, then push it with `--force-with-lease`. """ + AGAIN,
    "branch_protection_failure": """This left the merge queue because one of `main`'s rules refused it. The usual reason is a commit message that credits an AI (`Co-authored-by: Copilot`): the queue lands each commit with its own message.

Take that line out of the branch's commit messages and push it with `--force-with-lease`. """ + AGAIN,
    "refused": """The merge queue dropped this, and it doesn't look like its fault. This workflow couldn't put it back, because GitHub said: {why}

Queue it again with `gh ouro-pr merge {number}`. If GitHub refuses that too, settle what it says first.""",
    "norun": """This left the merge queue because its checks never finished there. It has left {left}. If it changes `ci.yml`, check that it still runs on `merge_group`.

Queue it again with `gh ouro-pr merge {number}`.""",
    "other": """GitHub took this out of the merge queue and gave `{reason}` as the reason.

Bring the branch up to date with `main` and settle whatever this page shows as unfinished. """ + AGAIN,
}
GITHUB, OURS = "github-merge-queue", "github-actions"


def note(pull, head, kind, **facts):
    return NOTES[kind].format(number=pull, **facts) + "\n\nWritten by `merge-queue.yml`.\n" + MARK.format(head=head)


def told(pull, since):
    return any(c["createdAt"] >= since and MARK.format(head=pull["headRefOid"]) in c["body"] and c["author"]
               and (c["author"]["login"], c["author"]["__typename"]) == (OURS, "Bot") for c in pull["comments"]["nodes"])


def times(count):
    return {0: "never", 1: "once"}.get(count, f"{count} times")


def left(gone, failed, on_main, now):
    """What a pull request that left the queue needs, as (what, note): retry, control, blame with the note to write, or None."""
    def undecided(removal):
        return removal["reason"] in ("failed_checks", "checks_timed_out") or by(removal) == OURS

    def by(removal):
        return (removal["actor"] or {}).get("login")
    last = gone[-1]
    if undecided(last):
        if failed:
            return verdict(failed, on_main, now), "failed"
        return ("retry" if sum(map(undecided, gone)) < TRIES else "blame"), "norun"
    if by(last) != GITHUB or last["reason"] == "merged":
        return None, None  # somebody's own choice
    return "blame", last["reason"] if last["reason"] in NOTES else "other"


class Doer:
    """Does each step, or only says it. One that fails doesn't stop the others, and turns the run red at the end."""

    def __init__(self, dry_run):
        self.dry_run, self.wrong, self.idle = dry_run, False, True

    def __call__(self, what, *args, token=None, refused=None):
        """refused: what to do with GitHub's answer when it says no."""
        print(what)
        self.idle = False
        if self.dry_run:
            return
        done = subprocess.run(["gh", *args], capture_output=True, text=True, env={**os.environ, **({"GH_TOKEN": token} if token else {})})
        if done.returncode and refused:
            refused(done.stderr.strip().removeprefix("gh: ") or "nothing")
        elif done.returncode:
            self.wrong = True
            print(f"::error::{what}: {done.stderr.strip()}")


def main(dry_run):
    wrong, removed = look(dry_run)
    if removed and not dry_run:
        # Nothing may happen in the queue for a while now, and the one that was removed still has to be judged.
        time.sleep(15)
        wrong = look(dry_run)[0] or wrong
    return wrong


def look(dry_run):
    owner, name = REPO.split("/")
    # The runs first: a build that joins in between then has no run here, and never the other way round.
    runs = api(f"repos/{REPO}/actions/workflows/{WORKFLOW}/runs?event=merge_group&per_page=100")["workflow_runs"]
    main_runs = api(f"repos/{REPO}/actions/workflows/{WORKFLOW}/runs?branch=main&per_page=30")["workflow_runs"]
    found = graphql(QUEUE, owner=owner, name=name)["repository"]
    landed = [c["oid"] for c in found["defaultBranchRef"]["target"]["history"]["nodes"]]
    pulls = {p["number"]: p for p in found["pullRequests"]["nodes"]}
    newest = {}
    for run in runs:
        newest.setdefault(run["head_sha"], run)
    now, do = time.time(), Doer(dry_run)

    def without(run):
        return {"state": state(run), "began": seconds(run["run_started_at"]), "ended": seconds(run["updated_at"]), "asked": run["event"] == "workflow_dispatch",
                "now": run["head_sha"] == landed[0]}

    def failed_before(number):
        gone = removals(pulls[number])[0] if number in pulls else []
        return [t for sha in dict.fromkeys(r["beforeCommit"]["oid"] for r in gone if r["beforeCommit"]) for t in failed_tries(newest.get(sha))]

    on_main = [without(r) for r in main_runs + [r for r in runs if r["head_sha"] in landed]]
    builds = []
    for entry in sorted((found["mergeQueue"] or {"entries": {"nodes": []}})["entries"]["nodes"], key=lambda e: e["position"]):
        if not entry["headCommit"]:
            continue
        number, commit = entry["pullRequest"]["number"], entry["headCommit"]["oid"]
        run = newest.get(commit)
        failed = failed_tries(run)
        builds.append({"number": number, "id": entry["pullRequest"]["id"], "commit": commit, "run": run, "state": state(run, failed),
                       "failures": len(failed), "made": seconds(entry["headCommit"]["committedDate"])})
        print(f"#{number} {commit[:9]} {builds[-1]['state']}, {times(len(failed))} failed")
    for run in left_over(runs, builds, landed, now):
        do(f"stopping {run['html_url']}: its build left the queue", "api", "-X", "POST", f"repos/{REPO}/actions/runs/{run['id']}/cancel")

    asked = False

    def control():
        nonlocal asked
        if not asked:
            do("asking CI to run on main", "workflow", "run", WORKFLOW, "--ref", "main", "--repo", REPO)
        asked = True

    removed = False
    todo = decide(builds)
    if todo:
        action, b = todo[0], builds[todo[1]]
        if action == "test" and not b["run"]:
            # Out and in again makes a new build, and GitHub starts that one.
            action = "remove" if now - b["made"] > LOST else "wait for"
        if action == "remove":
            entry = graphql(QUEUED, id=b["id"])["node"]["mergeQueueEntry"]
            if entry and entry["headCommit"] and entry["headCommit"]["oid"] == b["commit"]:
                removed = True
                do(f"removing #{b['number']}", "api", "graphql", "-f", f"id={b['id']}",
                   "-f", "query=mutation($id:ID!){dequeuePullRequest(input:{id:$id}){clientMutationId}}")
        elif action == "wait for":
            print(f"#{b['number']} has no run yet.")
        else:
            do(f"{action} #{b['number']}", "api", "-X", "POST",
               f"repos/{REPO}/actions/runs/{b['run']['id']}/{'rerun-failed-jobs' if action == 'retry' else 'rerun'}")

    # The ones that left: put back what GitHub dropped too early, and tell the rest why they left, once.
    for number, pull in pulls.items():
        gone, out = removals(pull)
        if not out or pull["isDraft"] or told(pull, gone[-1]["createdAt"]):
            continue
        failed = sorted(failed_before(number), key=lambda t: t["began"])
        said, kind = left(gone, failed, on_main, now)

        def tell(kind, **facts):
            do(f"telling #{number} why it left", "pr", "comment", str(number), "--repo", REPO, "--body", note(number, pull["headRefOid"], kind, **facts))

        def refused(why, pull=pull, since=seconds(gone[-1]["createdAt"])):
            print(f"::warning::GitHub said: {why}")
            # Its app may not queue a change to a workflow that main has changed too. Nothing else here is sure to last.
            if now - since > REFUSED or "`workflows` permission" in why:
                tell("refused", why=why.splitlines()[0])
        if said == "retry":
            # Not as GitHub Actions: GitHub starts no CI for what its token queues.
            do(f"putting #{number} back", "api", "graphql", "-f", f"id={pull['id']}", "-f", f"head={pull['headRefOid']}", "-f",
               "query=mutation($id:ID!,$head:GitObjectID!){enqueuePullRequest(input:{pullRequestId:$id,expectedHeadOid:$head}){clientMutationId}}",
               token=os.environ.get("QUEUE_TOKEN"), refused=refused)
        elif said == "control":
            control()
        elif said == "blame":
            tell(kind, reason=gone[-1]["reason"], left=times(len(gone)), failures=times(len(failed)),
                 **({"url": failed[-1]["url"], "jobs": ", ".join(failed[-1]["jobs"])} if failed else {}))
    if do.idle:
        print("Nothing to do.")
    return do.wrong, removed


def selftest():
    def queue(text):
        """A letter a build, front first: p passed, f failed once, F failed twice, g going, r going again after a failure, . no run."""
        states = {"p": ("passed", 0), "f": ("failed", 1), "F": ("failed", 2), "g": ("going", 0), "r": ("going", 1), ".": ("none", 0)}
        return [dict(zip(("state", "failures"), states[c])) for c in text]
    cases = {
        "": None, "g": None, "g...g": None, "p": None, "..p": None,
        "....": ("test", 3), "p..": ("test", 2),      # the newest one's run was lost
        "....f": ("retry", 4), "....fg": None, "....r": None,
        "....F": ("test", 1), "....ff": ("test", 1),  # a second failure, of its own or on top of it
        ".g..F": None, ".p..F": ("test", 2), ".pp.F": ("test", 3), ".pppF": ("remove", 4),
        ".f..F": ("test", 0), "gf..F": None, "f..p": None, "f..pf": ("retry", 4),
        "f": ("retry", 0), "F": ("remove", 0),
        "pf..F": ("retry", 1), "f...F": ("retry", 0), "F...F": ("remove", 0),  # only its own two failures count against it
        "F...g": None, "f...g": None, "F..Fg": ("remove", 0),                  # one behind it that may pass gets to finish
        "....Fg": None, "...FFg": ("test", 1),
    }
    wrong = [f"{text!r}: got {got}, want {want}" for text, want in cases.items() if (got := decide(queue(text))) != want]

    hour, now = 60 * 60, 100 * 60 * 60

    def ran(state, began, ended, asked=True, tip=True):
        return {"state": state, "began": now + began * hour, "ended": now + ended * hour, "asked": asked, "now": tip}

    def failed(*began, jobs=("Swift tests",)):
        return [{"began": now + b * hour, "ended": now + (b + .3) * hour, "jobs": list(jobs)} for b in began]
    for what, got, want in [
        ("one failure", verdict(failed(-1), [ran("passed", -.5, -.2)], now), "retry"),
        ("CI passed in between", verdict(failed(-3, -1), [ran("passed", -2, -1.5, False)], now), "blame"),
        ("CI passed alongside the second", verdict(failed(-3, -1), [ran("passed", -.9, -.1)], now), "blame"),
        ("CI passed only afterwards, so it may have been an outage", verdict(failed(-3, -2), [ran("passed", -1, -.5)], now), "retry"),
        ("CI last passed before both", verdict(failed(-3, -2), [ran("passed", -3.1, -2.9)], now), "control"),
        ("days apart", verdict(failed(-30, -1), [ran("passed", -29, -28)], now), "retry"),
        ("different jobs", verdict(failed(-3) + failed(-1, jobs=["Coverage"]), [ran("passed", -2, -1.5)], now), "retry"),
        ("chance, then an outage that main has too", verdict(failed(-3, -1), [ran("passed", -2.5, -2), ran("failed", -.9, -.5)], now), None),
        ("the same, while main's run is going", verdict(failed(-3, -1), [ran("passed", -2.5, -2), ran("going", -.9, 0)], now), None),
        ("nothing said about main yet", verdict(failed(-2, -1), [], now), "control"),
        ("main being tested, by its own push", verdict(failed(-2, -1), [ran("going", -5, 0, False)], now), None),
        ("main broken just now", verdict(failed(-3, -2), [ran("failed", -1, -.5)], now), None),
        ("main broken an hour ago", verdict(failed(-4, -3), [ran("failed", -2, -1.5)], now), "control"),
        ("main broken just now, and changed since", verdict(failed(-3, -2), [ran("failed", -1, -.5, tip=False)], now), "control"),
        ("main broken twice, an hour ago", verdict(failed(-6, -5), [ran("failed", -4, -3.5), ran("failed", -2, -1.5)], now), None),
        ("another check failed on main's push", verdict(failed(-2, -1), [ran("failed", -.9, -.5, False)], now), "control"),
    ]:
        if got != want:
            wrong.append(f"{what}: got {got}, want {want}")

    def job(conclusion, attempt=1, name="Swift tests"):
        return {"run_attempt": attempt, "status": "completed" if conclusion else "in_progress", "conclusion": conclusion, "steps": [],
                "started_at": "2026-01-01T00:00:00Z", "completed_at": "2026-01-01T00:20:00Z", "name": name}
    run = {"html_url": "run", "status": "completed", "conclusion": "cancelled", "run_attempt": 2}
    for what, jobs, want, stands in [
        ("one failed and the rest were stopped", [job("success"), job("failure", 2), job("cancelled", 2)], [2], "failed"),
        ("stopped with nothing failed", [job("failure"), job("cancelled", 2)], [1], "none"),
        ("still going with one failed", [job("failure"), job(None)], [1], "none"),
    ]:
        found = tries(run, jobs)
        if [t["attempt"] for t in found] != want or state(run, found) != stands:
            wrong.append(f"{what}: got {found}, {state(run, found)}")

    fine = [ran("passed", -2, -1.5)]
    for removed, tried, want in [
        ([(GITHUB, "failed_checks")], failed(-3, -1), ("blame", "failed")), ([(GITHUB, "failed_checks")], failed(-1), ("retry", "failed")),
        ([(OURS, "manual")], failed(-3, -1), ("blame", "failed")), ([(OURS, "manual")], failed(-4, -3), ("retry", "failed")),
        ([(OURS, "manual")], [], ("retry", "norun")), ([(OURS, "manual"), (GITHUB, "checks_timed_out")], [], ("blame", "norun")),
        ([(GITHUB, "checks_timed_out")], [], ("retry", "norun")), ([("somebody", "manual")], failed(-3, -1), (None, None)),
        ([(GITHUB, "merge_conflict")], [], ("blame", "merge_conflict")), ([(GITHUB, "invalid_merge_commit")], [], ("blame", "other")),
        ([(GITHUB, "something new")], [], ("blame", "other")),
    ]:
        if (got := left([{"actor": {"login": who}, "reason": reason} for who, reason in removed], tried, fine, now)) != want:
            wrong.append(f"removed {removed}: got {got}, want {want}")
    for kind in NOTES:
        note(1, "abc", kind, failures="twice", url="u", jobs="j", why="w", left="twice", reason="r")

    for who, kind, want in [(OURS, "Bot", True), ("stranger", "User", False), (OURS, "User", False)]:
        comment = {"createdAt": "2026-01-02T00:00:00Z", "body": note(1, "abc", "other", reason="x"), "author": {"login": who, "__typename": kind}}
        if told({"headRefOid": "abc", "comments": {"nodes": [comment]}}, "2026-01-01T00:00:00Z") != want:
            wrong.append(f"a note by {who} ({kind}): want {want}")

    push, add = {"__typename": "PullRequestCommit"}, {"__typename": "AddedToMergeQueueEvent"}
    drop = {"__typename": "RemovedFromMergeQueueEvent", "createdAt": "2026-01-01T00:00:00Z", "reason": "failed_checks"}
    for what, items, queued, want in [
        ("dropped", [push, add, drop], False, (1, True)), ("dropped twice", [push, add, drop, add, drop], False, (2, True)),
        ("back in", [push, add, drop, add], True, (1, False)), ("pushed since", [push, add, drop, push], False, (0, False)),
        ("never queued", [push], False, (0, False)),
    ]:
        gone, out = removals({"timelineItems": {"nodes": items}, "isInMergeQueue": queued})
        if (len(gone), out) != want:
            wrong.append(f"{what}: got {(len(gone), out)}, want {want}")

    old, new = "2026-01-01T00:00:00Z", "2026-01-01T00:59:00Z"
    runs = [{"head_sha": sha, "status": status, "created_at": at} for sha, status, at in
            [("queued", "in_progress", old), ("tip", "in_progress", old), ("landed", "in_progress", old),
             ("gone", "completed", old), ("gone", "pending", old), ("joining", "queued", new)]]
    stopped = left_over(runs, [{"commit": "queued"}], ["tip", "landed"], seconds("2026-01-01T01:00:00Z"))
    if stopped != [runs[2], runs[4]]:
        wrong.append(f"would stop {stopped}")
    print("\n".join(wrong) or "merge-queue selftest ok")
    return bool(wrong)


if __name__ == "__main__":
    sys.exit(selftest() if "--selftest" in sys.argv else main("--dry-run" in sys.argv))
