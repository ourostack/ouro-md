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
outside: each failure is compared with the same job on main, and main gets a run if it has none to compare with. It goes back
in until three failures count against it, and then it's told to fix it. While main fails that job too, nobody is at fault: the
queue holds still, and what left it goes back once main passes. GitHub drops a failed build from the front by itself, and those
are judged alike.

It only ever starts CI's own runs, so every result is a real one, and it keeps no notes: it reads the runs, the queue and each
pull request's history afresh every time.
"""
import calendar
import functools
import json
import os
import subprocess
import sys
import time

WORKFLOW = "ci.yml"
FIX = "fixes-the-queue"
TRIES = 2
# A failure counts against a pull request only if the job passed on main before and after it. This many, and it isn't chance.
BLAME = 3
# A run this new can belong to a build the queue doesn't list yet.
SETTLED = 5 * 60
# Once a job has failed on main twice running, how long until it's tried there again: twice as long each time, up to the most.
AGAIN_ON_MAIN, MOST = 60 * 60, 4 * 60 * 60
# GitHub starts a build's run within half a minute. One that has none after this long leaves the
# queue and goes back in, which makes a new build. (GitHub doesn't count a run started by hand for the queue.)
LOST = 90
# GitHub refuses to put a pull request back for passing reasons too, so its author only hears of it after this long.
REFUSED = 2 * 60 * 60


def seconds(stamp):
    return calendar.timegm(time.strptime(stamp, "%Y-%m-%dT%H:%M:%SZ"))


def control(results, going, now):
    """Whether main needs a run to say how a job does there now. results: how it went there, oldest first."""
    failing = 0
    for r in reversed(results):
        if r["ok"]:
            break
        failing += 1
    wait = 0 if failing < 2 else min(AGAIN_ON_MAIN * 2 ** (failing - 2), MOST)
    return not going and (not failing or now - results[-1]["ended"] >= wait)


def judge(failed, results, going, now, fix=False):
    """What a pull request needs that left the queue after failing one job: retry, control (run CI on main), blame, unfixed, or
    None to wait for main. fix: it says it repairs main, so it can't wait for that. failed: when each failure began and ended. results: that job on main, oldest first. going: it's running there."""
    good = not results or results[-1]["ok"]
    if len(failed) < TRIES:
        return "retry"
    if fix and not good:
        return "retry" if len(failed) < BLAME else "unfixed"
    if not good or not results or results[-1]["began"] < failed[-1]["ended"]:
        return "control" if control(results, going, now) else None

    def counts(t):
        before = [r["ok"] for r in results if r["began"] <= t["began"]]
        after = [r["ok"] for r in results if r["began"] >= t["ended"]]
        return after[0] and (not before or before[-1])
    return "blame" if sum(map(counts, failed)) >= BLAME else "retry"


def decide(builds, main_fails=False):
    """What to do next, as (action, place) or None. builds, front first: `state` is passed, failed, going or none (its run
    was replaced before it started), `failures` is how often it failed, and `fix` whether it says it repairs main. main_fails: what failed fails on main too.

    The newest one waiting is replaced when a run is started again, which is what makes room for the one that's asked for."""
    good = max((i for i, b in enumerate(builds) if b["state"] == "passed"), default=-1)
    after = range(good + 1, len(builds))
    bad = next((i for i in after if builds[i]["state"] == "failed"), None)
    if bad is None:
        # GitHub starts the newest by itself. This is for when its run was lost.
        return None if not after or any(builds[i]["state"] == "going" for i in after) else ("test", after[-1])
    if main_fails:
        # Only the newest is worth a run now: if a fix for main is queued, that build has it.
        last = builds[-1]
        if any(b["state"] == "going" for b in builds):
            return None
        if last["failures"] < TRIES:
            return "retry" if last["state"] == "failed" else "test", len(builds) - 1
        # Something else may be broken behind the fix, or ahead of it.
        fix = max((i for i, b in enumerate(builds) if b["fix"]), default=-1)
        if fix <= good or builds[fix]["failures"] >= TRIES:
            return None if fix <= good else decide(builds[:fix + 1])
        return "retry" if builds[fix]["state"] == "failed" else "test", fix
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
  mergeQueue{entries(first:50){nodes{position headCommit{oid} pullRequest{id number labels(first:20){nodes{name}}}}}}
  pullRequests(states:OPEN,first:100,orderBy:{field:UPDATED_AT,direction:DESC}){nodes{id number isDraft isInMergeQueue headRefOid labels(first:20){nodes{name}}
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


def tells_of_main(job):
    """A build that needs no Mac runs "Swift tests" on Linux, without the tests. Its pass says nothing about them. Any other job
    that runs on Linux always does."""
    return job["name"] != "Swift tests" or not any(label.startswith("ubuntu") for label in job["labels"])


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


RUN_JOBS = {}


def jobs_of(run):
    key = run["id"], run["run_attempt"], run["status"]
    if key not in RUN_JOBS:
        RUN_JOBS[key] = api(f"repos/{REPO}/actions/runs/{run['id']}/jobs?filter=all&per_page=100")["jobs"]
    return RUN_JOBS[key]


def unstarted(run, jobs):
    """Whether GitHub couldn't start this run, as when two changes are fine alone and make ci.yml invalid together."""
    return run["status"] == "completed" and run["conclusion"] in ("failure", "startup_failure") and not jobs


def failed_tries(run):
    if not run or (run["conclusion"] == "success" and run["run_attempt"] == 1):
        return []
    jobs = jobs_of(run)
    if unstarted(run, jobs):
        # GitHub refuses to run it again, and it would only fail the same way, so this settles it.
        at = seconds(run["created_at"])
        return [{"began": at, "ended": at, "jobs": [], "url": run["html_url"], "attempt": run["run_attempt"]}] * TRIES
    return tries(run, jobs)


def state(run, failed=()):
    if not run:
        return "none"
    if run["status"] != "completed":
        return "going"
    if run["conclusion"] == "success":
        return "passed"
    if run["conclusion"] in ("failure", "timed_out", "startup_failure") or any(t["attempt"] == run["run_attempt"] for t in failed):
        return "failed"
    return "none"


def removals(pull):
    """This pull request's removals from the queue since its branch last changed or this last wrote on it, and whether the newest
    is where it stands."""
    noted = max((c["createdAt"] for c in pull["comments"]["nodes"] if MARK.partition("{")[0] in c["body"] and c["author"]
                 and (c["author"]["login"], c["author"]["__typename"]) == (OURS, "Bot")), default="")
    since = []
    for item in pull["timelineItems"]["nodes"]:
        if item["__typename"] in ("PullRequestCommit", "HeadRefForcePushedEvent"):
            since = []
        else:
            since.append(item)
    gone = [i for i in since if i["__typename"] == "RemovedFromMergeQueueEvent" and i["createdAt"] > noted]
    return gone, bool(gone) and since[-1] is gone[-1] and not pull["isInMergeQueue"]


def left_over(runs, builds, landed, now):
    """Runs of builds that left the queue, or landed with a newer one. They decide nothing any more, and would keep the next
    build waiting. main's tip stays: its run landed it, and may be a few seconds from done."""
    here = {b["commit"] for b in builds} | set(landed[:1])
    return [r for r in runs if r["status"] != "completed" and r["head_sha"] not in here and now - seconds(r["created_at"]) > SETTLED]


# scripts/automation-pr.sh looks for this too.
MARK = "<!-- ouro-merge-queue: {head} -->"
AGAIN = "Then queue it again with `gh ouro-pr merge {number}`."
NOTES = {
    "failed": """This left the merge queue because its checks fail there. {job} failed {failures} with this change in, and passed on `main` before and after: [the last failed run]({url}) shows what broke.

They may pass on this branch and fail only together with what merged since, so bring the branch up to date with `main`, then fix it. """ + AGAIN,
    "unfixed": """This has the label `fixes-the-queue`, but {job} still fails on `main`, and it failed {failures} in the merge queue with this change in: [the last failed run]({url}) shows what's still broken.

Fix that here too. """ + AGAIN,
    "unstarted": """This left the merge queue because GitHub can't start CI with this change in: [the run]({url}) says why. Most often `.github/workflows/ci.yml` isn't valid, and it can be fine on this branch and broken only together with what merged since.

Bring the branch up to date with `main`, then fix it. """ + AGAIN,
    "merge_conflict": """This left the merge queue because it conflicts with `main` or with a change ahead of it. The queue replays each commit by itself, so a branch can conflict here and still merge cleanly.

Bring the branch up to date with `main` and make it one commit: `git fetch origin && git merge origin/main && git reset --soft origin/main && git commit`, then push it with `--force-with-lease`. """ + AGAIN,
    "branch_protection_failure": """This left the merge queue because one of `main`'s rules refused it. The usual reason is a commit message that credits an AI (`Co-authored-by: Copilot`): the queue lands each commit with its own message.

Take that line out of the branch's commit messages and push it with `--force-with-lease`. """ + AGAIN,
    "refused": """The merge queue dropped this, and it doesn't look like its fault. This workflow couldn't put it back, because GitHub said: {why}

Queue it again with `gh ouro-pr merge {number}`. If GitHub refuses that too, settle what it says first.""",
    "other": """GitHub took this out of the merge queue and gave `{reason}` as the reason.

Bring the branch up to date with `main` and settle whatever this page shows as unfinished. """ + AGAIN,
}
GITHUB, OURS = "github-merge-queue", "github-actions"


def note(pull, head, kind, **facts):
    return NOTES[kind].format(number=pull, **facts) + "\n\nWritten by `merge-queue.yml`.\n" + MARK.format(head=head)


def times(count):
    return {0: "never", 1: "once"}.get(count, f"{count} times")


def why_left(gone, failed):
    """Why a pull request left the queue: judge (a job failed there), again (put it back), a note to write, or None."""
    def by(removal):
        return (removal["actor"] or {}).get("login")

    last = gone[-1]
    if last["reason"] in ("failed_checks", "checks_timed_out") or by(last) == OURS:
        if failed and not failed[-1]["jobs"]:
            return "unstarted"
        return "judge" if failed else "again"  # with no failure of its own it only ran out of time, waiting for its turn
    if by(last) != GITHUB or last["reason"] == "merged":
        return None  # somebody's own choice
    return last["reason"] if last["reason"] in NOTES else "other"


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
    wrong, wait, lost = look(dry_run, set())
    # Nothing may happen in the queue for a while now, so what this started or found missing is looked at once more.
    if wait and not dry_run:
        time.sleep(wait)
        wrong = look(dry_run, lost)[0] or wrong
    return wrong


def look(dry_run, lost):
    """One look at everything. lost: the builds that had no run at the look before.
    Returns whether something went wrong, how long to wait before looking again (0: no need), and the builds with no run."""
    RUN_JOBS.clear()
    owner, name = REPO.split("/")
    # The runs first: a build that joins in between then has no run here, and never the other way round.
    runs = api(f"repos/{REPO}/actions/workflows/{WORKFLOW}/runs?event=merge_group&per_page=100")["workflow_runs"]
    # GitHub lists a run it couldn't start as a push to the build's branch.
    runs += [r for r in api(f"repos/{REPO}/actions/workflows/{WORKFLOW}/runs?event=push&status=failure&per_page=100")["workflow_runs"]
             if r["head_branch"].startswith("gh-readonly-queue/")]
    main_runs = api(f"repos/{REPO}/actions/workflows/{WORKFLOW}/runs?branch=main&per_page=30")["workflow_runs"]
    found = graphql(QUEUE, owner=owner, name=name)["repository"]
    landed = [c["oid"] for c in found["defaultBranchRef"]["target"]["history"]["nodes"]]
    now, do = time.time(), Doer(dry_run)
    newest = {}
    for run in runs:
        newest.setdefault(run["head_sha"], run)

    @functools.cache
    def jobs_on_main():
        return [j for r in main_runs + [r for r in runs if r["head_sha"] in landed] for j in jobs_of(r)]

    @functools.cache
    def on_main(job):
        """How this job went on main, oldest first, and whether it's running or waiting there."""
        here = [j for j in jobs_on_main() if j["name"] == job and tells_of_main(j)]
        done = [{"began": seconds(j["started_at"]), "ended": seconds(j["completed_at"]), "ok": j["conclusion"] == "success"}
                for j in here if j["status"] == "completed" and (j["conclusion"] == "success" or broke(j))]
        # A run that was only just asked for has no jobs yet.
        started = any(r["status"] != "completed" and not jobs_of(r) for r in main_runs)
        return sorted(done, key=lambda r: r["began"]), started or any(j["status"] != "completed" for j in here)

    def fixes(pull):
        return any(label["name"] == FIX for label in pull["labels"]["nodes"])

    asked = False

    def ask_main():
        nonlocal asked
        if not asked:
            do("asking CI to run on main", "workflow", "run", WORKFLOW, "--ref", "main", "--repo", REPO)
        asked = True

    builds, wait, no_run = [], 0, set()
    for entry in sorted((found["mergeQueue"] or {"entries": {"nodes": []}})["entries"]["nodes"], key=lambda e: e["position"]):
        if not entry["headCommit"]:
            continue
        pull, commit = entry["pullRequest"], entry["headCommit"]["oid"]
        run = newest.get(commit)
        failed = failed_tries(run)
        builds.append({"number": pull["number"], "id": pull["id"], "commit": commit, "run": run, "state": state(run, failed),
                       "failures": len(failed), "jobs": failed[-1]["jobs"] if failed else [],
                       "fix": fixes(pull)})
        print(f"#{pull['number']} {commit[:9]} {builds[-1]['state']}, {times(len(failed))} failed")
    for run in left_over(runs, builds, landed, now):
        do(f"stopping {run['html_url']}: its build left the queue", "api", "-X", "POST", f"repos/{REPO}/actions/runs/{run['id']}/cancel")

    broken = [job for job in dict.fromkeys(job for b in builds if b["state"] == "failed" for job in b["jobs"])
              if on_main(job)[0] and not on_main(job)[0][-1]["ok"]]
    if broken:
        print(f"{', '.join(broken)} fails on main too.")
        if any(control(*on_main(job), now) for job in broken):
            ask_main()
    todo = decide(builds, bool(broken))
    if todo:
        action, b = todo[0], builds[todo[1]]
        lost_run = action != "remove" and not b["run"]
        if lost_run and b["commit"] not in lost:
            print(f"#{b['number']} has no run yet.")
            wait = LOST
            no_run.add(b["commit"])
        elif lost_run or action == "remove":
            entry = graphql(QUEUED, id=b["id"])["node"]["mergeQueueEntry"]
            if entry and entry["headCommit"] and entry["headCommit"]["oid"] == b["commit"]:
                wait = LOST
                do(f"removing #{b['number']}{', which never got a run' if lost_run else ''}", "api", "graphql", "-f", f"id={b['id']}",
                   "-f", "query=mutation($id:ID!){dequeuePullRequest(input:{id:$id}){clientMutationId}}")
        else:
            do(f"{action} #{b['number']}", "api", "-X", "POST",
               f"repos/{REPO}/actions/runs/{b['run']['id']}/{'rerun-failed-jobs' if action == 'retry' else 'rerun'}")

    # The ones that left: put back what may not be at fault, and tell the rest why they left, once.
    for pull in found["pullRequests"]["nodes"]:
        number = pull["number"]
        gone, out = removals(pull)
        if not out or pull["isDraft"]:
            continue
        failed = sorted((t for sha in dict.fromkeys(r["beforeCommit"]["oid"] for r in gone if r["beforeCommit"]) for t in failed_tries(newest.get(sha))),
                        key=lambda t: t["began"])
        said, since, facts = why_left(gone, failed), seconds(gone[-1]["createdAt"]), {}
        if said == "unstarted":
            facts = {"url": failed[-1]["url"]}
        elif said == "judge":
            answers = {}
            for job in failed[-1]["jobs"]:
                mine = [t for t in failed if job in t["jobs"]]
                results, going = on_main(job)
                answers.setdefault(judge(mine, results, going, now, fixes(pull)), (job, mine))
                # It can go back since main first passed after it failed.
                since = max([since] + [r["ended"] for r in results if r["ok"] and r["began"] >= mine[-1]["ended"]][:1])
            said = next(a for a in ("blame", "unfixed", "control", None, "retry") if a in answers)
            if said in ("blame", "unfixed"):
                job, mine = answers[said]
                said, facts = "failed" if said == "blame" else said, {"job": job, "failures": times(len(mine)), "url": mine[-1]["url"]}

        def tell(kind, number=number, head=pull["headRefOid"], **facts):
            do(f"telling #{number} why it left", "pr", "comment", str(number), "--repo", REPO, "--body", note(number, head, kind, **facts))

        def refused(why, tell=tell, since=since):
            print(f"::warning::GitHub said: {why}")
            # Its app may not queue a change to a workflow that main has changed too. Nothing else here is sure to last.
            if now - since > REFUSED or "`workflows` permission" in why:
                tell("refused", why=why.splitlines()[0])
        if said in ("again", "retry"):
            # Not as GitHub Actions: GitHub starts no CI for what its token queues.
            do(f"putting #{number} back", "api", "graphql", "-f", f"id={pull['id']}", "-f", f"head={pull['headRefOid']}", "-f",
               "query=mutation($id:ID!,$head:GitObjectID!){enqueuePullRequest(input:{pullRequestId:$id,expectedHeadOid:$head}){clientMutationId}}",
               token=os.environ.get("QUEUE_TOKEN"), refused=refused)
        elif said == "control":
            ask_main()
        elif said:
            tell(said, **facts, **({} if facts else {"reason": gone[-1]["reason"]}))
    if do.idle:
        print("Nothing to do.")
    return do.wrong, wait, no_run


def selftest():
    def queue(text):
        """A letter a build, front first: p passed, f failed once, F failed twice, g going, r going again after a failure, . no run."""
        states = {"p": ("passed", 0), "f": ("failed", 1), "F": ("failed", 2), "g": ("going", 0), "r": ("going", 1), ".": ("none", 0)}
        return [{"state": states[c][0], "failures": states[c][1], "fix": False} for c in text]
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

    # With main failing the same job, only the newest is tried.
    for text, want in {"f": ("retry", 0), "F": None, "..F": None, "F..": ("test", 2), "F.g": None, "F.f": ("retry", 2), "F.F": None, "..": ("test", 1)}.items():
        if (got := decide(queue(text), True)) != want:
            wrong.append(f"{text!r} with main failing: got {got}, want {want}")
    for text, fix, want in [("..F", 1, ("test", 1)), (".fF", 1, ("retry", 1)), ("g.F", 1, None), (".FF", 1, ("test", 0)), ("FFF", 1, ("remove", 0)),
                            ("..F", 2, ("test", 0)), (".pF", 1, None), (".pF", 0, None), (".p.F", 2, ("test", 2)), ("FF", 0, ("remove", 0))]:
        builds = queue(text)
        builds[fix]["fix"] = True
        if (got := decide(builds, True)) != want:
            wrong.append(f"{text!r} with main failing and a fix at {fix}: got {got}, want {want}")

    hour, now = 60 * 60, 100 * 60 * 60

    def at(*spans):
        """When each began and ended, in tenths of an hour from the start; ok unless it's marked with a minus."""
        return [{"began": abs(b) * hour / 10, "ended": (abs(b) + 3) * hour / 10, "ok": b >= 0} for b in spans]
    now = 100 * hour / 10
    for what, failed, results, going, want in [
        ("one failure, with nothing said about main", [90], [], False, "retry"),
        ("one failure, main fine", [90], [80], False, "retry"),
        ("one failure, main failing", [90], [80, -85], False, "retry"),
        ("two, main not heard since", [80, 84], [70], False, "control"),
        ("two, main not heard since but running", [80, 84], [70], True, None),
        ("two, and main has passed since", [80, 84], [70, 90], False, "retry"),
        ("the same, with main running once more", [80, 84], [70, 90], True, "retry"),
        ("a third, main not heard since", [60, 64, 80], [50, 70], False, "control"),
        ("a third, main fine all along", [60, 64, 80], [50, 70, 90], False, "blame"),
        ("one by chance after main was broken", [60, 64, 90], [50, -68, 75, 94], False, "retry"),
        ("the same, with main broken before they failed", [60, 64, 90], [-55, 75, 94], False, "retry"),
        ("an outage that main's run waited out", [60, 64], [50, 70], False, "retry"),
        ("two, main failing", [86, 90], [80, -85], False, "control"),
        ("an outage now, after one failure by chance", [60, 90], [50, 70, -94], False, "control"),
        ("main failed twice just now", [60, 64], [50, -80, -95], False, None),
        ("main failed twice an hour ago", [60, 64], [50, -70, -80], False, "control"),
    ]:
        if (got := judge(at(*failed), at(*results), going, now)) != want:
            wrong.append(f"{what}: got {got}, want {want}")
    for failed, results, want in [([60, 64], [50, -70], "retry"), ([60, 64, 68], [50, -80], "unfixed"), ([60, 64, 68], [50, 80], "blame")]:
        if (got := judge(at(*failed), at(*results), True, now, True)) != want:
            wrong.append(f"a fix that failed at {failed}, main at {results}: got {got}, want {want}")
    if not control(at(*[-1] * 9), False, 5 * hour) or control(at(*[-1] * 9), False, 4 * hour):
        wrong.append("a main that keeps failing is tried again every four hours")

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

    RUN_JOBS.update({("bad", 1, "completed"): [], ("fine", 1, "completed"): [job("failure")]})
    for what, run_id, conclusion, want in [("a run that couldn't start", "bad", "failure", TRIES), ("one GitHub says didn't start", "bad", "startup_failure", TRIES),
                                           ("one stopped before it had jobs", "bad", "cancelled", 0), ("one with a failed job", "fine", "failure", 1)]:
        run = {"id": run_id, "html_url": "run", "status": "completed", "conclusion": conclusion, "run_attempt": 1, "created_at": "2026-01-01T00:00:00Z"}
        found = failed_tries(run)
        if len(found) != want or state(run, found) != ("failed" if want else "none"):
            wrong.append(f"{what}: got {found}, {state(run, found)}")
    if why_left([{"actor": {"login": OURS}, "reason": "manual"}], [{"jobs": []}]) != "unstarted":
        wrong.append("a build that couldn't start goes back in")

    for removed, failed, want in [
        ([(GITHUB, "failed_checks")], True, "judge"), ([(OURS, "manual")], True, "judge"), ([(OURS, "manual")], False, "again"),
        ([(GITHUB, "checks_timed_out")], False, "again"), ([(OURS, "manual"), (GITHUB, "checks_timed_out")], False, "again"),
        ([("somebody", "manual")], True, None), ([(GITHUB, "merge_conflict")], False, "merge_conflict"),
        ([(GITHUB, "invalid_merge_commit")], False, "other"), ([(GITHUB, "something new")], True, "other"),
    ]:
        if (got := why_left([{"actor": {"login": who}, "reason": reason} for who, reason in removed], [{"jobs": ["j"]}] if failed else [])) != want:
            wrong.append(f"removed {removed}: got {got}, want {want}")
    for kind in NOTES:
        note(1, "abc", kind, failures="twice", url="u", job="j", why="w", reason="r")

    push, add = {"__typename": "PullRequestCommit"}, {"__typename": "AddedToMergeQueueEvent"}
    drop, later = ({"__typename": "RemovedFromMergeQueueEvent", "createdAt": f"2026-01-0{day}T00:00:00Z"} for day in (1, 3))
    noted = lambda who, kind: [{"createdAt": "2026-01-02T00:00:00Z", "body": note(1, "abc", "other", reason="x"), "author": {"login": who, "__typename": kind}}]
    ours = noted(OURS, "Bot")
    for what, items, queued, comments, want in [
        ("dropped", [push, add, drop], False, [], (1, True)), ("dropped twice", [push, add, drop, add, later], False, [], (2, True)),
        ("back in", [push, add, drop, add], True, [], (1, False)), ("pushed since", [push, add, drop, push], False, [], (0, False)),
        ("never queued", [push], False, [], (0, False)), ("told", [push, add, drop], False, ours, (0, False)),
        ("told, and dropped again", [push, add, drop, add, later], False, ours, (1, True)),
        ("told by a stranger", [push, add, drop], False, noted("stranger", "User") + noted(OURS, "User"), (1, True)),
    ]:
        gone, out = removals({"timelineItems": {"nodes": items}, "isInMergeQueue": queued, "comments": {"nodes": comments}})
        if (len(gone), out) != want:
            wrong.append(f"{what}: got {(len(gone), out)}, want {want}")

    for name, label, want in [("Swift tests", "ubuntu-latest", False), ("Swift tests", "macos-26", True), ("Script checks", "ubuntu-latest", True)]:
        if tells_of_main({"name": name, "labels": [label]}) != want:
            wrong.append(f"whether {name} on {label} says how main does: want {want}")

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
