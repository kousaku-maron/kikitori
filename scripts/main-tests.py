#!/usr/bin/env python3
"""Watches the tests of main for .github/workflows/main.yml and release.yml (docs/testing.md).

    scripts/main-tests.py alert     after a run on main: opens, comments on, or closes the issue about failures,
                                    or starts the tests again when they never began
    scripts/main-tests.py fresh     opens an issue when all tests have not run for DAYS, and closes it when they have
    scripts/main-tests.py again <workflow>
                                    starts the workflow again when GitHub had no machine for a job of this run
    scripts/main-tests.py tested <commit>
                                    prints passed=yes when all tests on macOS passed for that very commit, else passed=no

They ask GitHub with gh, and end with an error when it does not answer. The issues are public and
name the commit, the tests, and the run, and nothing of the log.
"""

import json
import os
import re
import subprocess
import sys
from collections import namedtuple
from datetime import datetime, timedelta, timezone
from pathlib import Path

FAILING, STALE = "main のテストが落ちています", "main の全部のテストが流れていません"
WORKFLOW = "main.yml"
# The names in .github/workflows/mac-tests.yml. A run of only some tests has another name.
MAC_JOB, TEST_STEP = "All tests (macOS)", "Run the tests"
# A failure of these steps is one of the code. Before them, it is one of a machine or a download.
CODE_STEPS = {TEST_STEP, "Build the CLI for every system"}
DAYS, ATTEMPTS = 3, 6
# What GitHub writes beside a job that it gave no machine for 15 minutes, and one that someone stopped.
NO_MACHINE, BY_HAND = "was not acquired by Runner", "The run was canceled by"
UNFINISHED = ("failure", "cancelled", "timed_out")
SHOWN = 30
ROOT = Path(__file__).resolve().parent.parent

Job = namedtuple("Job", "name conclusion steps id", defaults=[None])


def gh(*arguments):
    return subprocess.run(["gh", *arguments], check=True, stdout=subprocess.PIPE, text=True).stdout


class GitHub:
    def __init__(self, repository):
        self.repository = repository

    def _all(self, path, key=None):
        pages = json.loads(gh("api", "--paginate", "--slurp", f"repos/{self.repository}/{path}"))
        return [item for page in pages for item in (page[key] if key else page)]

    def head(self):
        return json.loads(gh("api", f"repos/{self.repository}/commits/main"))["sha"]

    def issues(self, title):
        """The open ones, the oldest first. One that was opened a few seconds ago can be missing, so
        two runs that end together may open two."""
        found = self._all("issues?state=open&creator=github-actions%5Bbot%5D&per_page=100")
        return sorted(issue["number"] for issue in found if issue["title"] == title and "pull_request" not in issue)

    def open(self, title, body):
        gh("issue", "create", "--repo", self.repository, "--title", title, "--body", body)

    def comment(self, issue, body):
        gh("issue", "comment", str(issue), "--repo", self.repository, "--body", body)

    def close(self, issue, body):
        gh("issue", "close", str(issue), "--repo", self.repository, "--comment", body)

    def start(self, workflow, ref, attempt):
        gh("workflow", "run", workflow, "--repo", self.repository, "--ref", ref, "-f", f"attempt={attempt}")

    def runs(self, query):
        return json.loads(gh("api", f"repos/{self.repository}/actions/workflows/{WORKFLOW}/runs?per_page=50&{query}"))["workflow_runs"]

    def jobs(self, run):
        """[Job], with steps as {step: conclusion}, of the newest attempt of a run."""
        jobs = self._all(f"actions/runs/{run}/jobs?per_page=100", "jobs")
        return [Job(job["name"].split(" / ")[-1], job["conclusion"], {step["name"]: step["conclusion"] for step in job.get("steps") or []}, job["id"]) for job in jobs]

    def notes(self, job):
        """What GitHub wrote beside a job, as one text."""
        return "\n".join(note["message"] or "" for note in self._all(f"check-runs/{job}/annotations?per_page=100"))


def mac_result(github, run):
    """How the tests of the Mac job of a run ended: success, failure, or None when they did not run to the end."""
    for name, conclusion, steps, _ in github.jobs(run):
        if name == MAC_JOB and steps.get(TEST_STEP) == "failure":
            return "failure"
        if name == MAC_JOB and steps.get(TEST_STEP) == "success" and conclusion == "success":
            return "success"
    return None


def reported(github, title, body):
    """Opens the issue, or comments on the one that is open."""
    issues = github.issues(title)
    if issues:
        github.comment(issues[0], body)
    else:
        github.open(title, body)


def settled(github, title, body):
    for issue in github.issues(title):
        github.close(issue, body)


def names(text):
    """[(suite, name)] of the failures file. Only what looks like the name of a test gets into the issue."""
    found = []
    for line in text.splitlines():
        suite, _, name = line.partition("\t")
        if re.fullmatch(r"[\w-]+", suite) and re.fullmatch(r"[\w ./()-]{1,200}", name):
            found.append((suite, name))
    return found


def alert(github, sha, run, url, results, failures, attempt, chosen):
    """`results` are those of the jobs, {name: success, failure, cancelled, or skipped}. `failures` is what
    scripts/run-tests.py wrote. `chosen` are the suites that the pull request of this commit had to run."""
    head = github.head()
    if head != sha:
        return f"main is at {head} now, and its own run reports."
    if results and all(result == "success" for result in results.values()):
        settled(github, FAILING, f"`{sha}` で全部のテストが通りました：{url}")
        return "All passed."
    jobs = github.jobs(run)
    broken = [job.name for job in jobs if any(job.steps.get(step) == "failure" for step in CODE_STEPS)]
    if broken:
        failed = names(failures)
        lines = [f"コミット：`{sha}`", f"実行：{url}", f"落ちた job：{'、'.join(broken)}", ""]
        lines += [f"- {suite}：`{name}`" for suite, name in failed[:SHOWN]]
        lines += [f"- ほか {len(failed) - SHOWN} 件"] if len(failed) > SHOWN else []
        missed = sorted({suite for suite, _ in failed} - set(chosen)) if chosen is not None else []
        if missed:
            lines += ["", f"直前のマージの差分からは選ばれない組です：{'、'.join(missed)}。選び漏れか、前からの失敗です（docs/testing.md）。"]
        reported(github, FAILING, "\n".join(lines).rstrip())
        return f"Failed: {', '.join(broken)}."
    if any(BY_HAND in github.notes(job.id) for job in jobs if job.conclusion == "cancelled"):
        return "Someone stopped the tests."
    # The code did not fail, so something before it did: no machine, or a download.
    if attempt < ATTEMPTS:
        github.start(WORKFLOW, "main", attempt + 1)
        return f"The tests did not run to the end. Started them again ({attempt + 1} of {ATTEMPTS})."
    return f"The tests did not run to the end, {ATTEMPTS} times. The daily run tries again."


def again(github, workflow, ref, run, attempt):
    """Only for want of a machine: whatever else stopped a release is for a person to look at."""
    unfinished = [job for job in github.jobs(run) if job.conclusion in UNFINISHED]
    if not unfinished or not all(NO_MACHINE in github.notes(job.id) for job in unfinished):
        return "It did not end for want of a machine."
    if attempt >= ATTEMPTS:
        return f"GitHub had no machine, {ATTEMPTS} times."
    github.start(workflow, ref, attempt + 1)
    return f"GitHub had no machine. Started again ({attempt + 1} of {ATTEMPTS})."


def fresh(github, now):
    since = now - timedelta(days=DAYS)
    for run in github.runs("branch=main"):
        if datetime.fromisoformat(run["created_at"].replace("Z", "+00:00")) < since:
            break
        if mac_result(github, run["id"]):
            settled(github, STALE, f"全部のテストがまた流れました：{run['html_url']}")
            return f"All tests ran at {run['created_at']}: {run['html_url']}"
    if not github.issues(STALE):
        github.open(STALE, f"この{DAYS}日間、main で Mac の全部のテストが一度も最後まで流れていません。"
                           "GitHub の実行機と、`main` の workflow を見てください（docs/testing.md）。")
    return f"All tests have not run for {DAYS} days."


def tested(github, sha):
    if not re.fullmatch(r"[0-9a-f]{40}", sha):
        sys.exit("error: not a commit")
    return any(run["head_sha"] == sha and mac_result(github, run["id"]) == "success" for run in github.runs(f"head_sha={sha}"))


def chosen_suites():
    """The suites for what the newest merge changed, or None when that cannot be read."""
    done = subprocess.run([sys.executable, ROOT / "scripts/select-tests.py", "--event", "pull_request"], stdout=subprocess.PIPE, text=True)
    return [line.split("\t")[0] for line in done.stdout.splitlines()] if done.returncode == 0 else None


def main():
    command = sys.argv[1] if len(sys.argv) > 1 else ""
    github = GitHub(os.environ["GITHUB_REPOSITORY"])
    if command == "alert":
        results = dict(one.split("=", 1) for one in os.environ["RESULTS"].split())
        url = f"{os.environ['GITHUB_SERVER_URL']}/{github.repository}/actions/runs/{os.environ['GITHUB_RUN_ID']}"
        print(alert(github, os.environ["GITHUB_SHA"], os.environ["GITHUB_RUN_ID"], url, results, os.environ.get("FAILURES", ""), int(os.environ.get("ATTEMPT") or 1), chosen_suites()))
    elif command == "fresh":
        print(fresh(github, datetime.now(timezone.utc)))
    elif command == "again" and len(sys.argv) == 3:
        print(again(github, sys.argv[2], os.environ["GITHUB_REF_NAME"], os.environ["GITHUB_RUN_ID"], int(os.environ.get("ATTEMPT") or 1)))
    elif command == "tested" and len(sys.argv) == 3:
        print("passed=yes" if tested(github, sys.argv[2]) else "passed=no")
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
