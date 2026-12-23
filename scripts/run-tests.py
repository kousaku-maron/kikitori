#!/usr/bin/env python3
"""Builds and runs the tests that a change needs, many at once (docs/testing.md).

    scripts/run-tests.py                    what this branch needs, as scripts/select-tests.py chooses
    scripts/run-tests.py --all              everything, as after a merge
    scripts/run-tests.py Kikitori cli       these suites
    scripts/run-tests.py --only Keyboard    the chosen suites' Swift tests whose name matches

Every test gets a process of its own, or one with the others of its class when they are quick. The
longest start first, so a test that waits holds up nobody.
Each must say that it ran: a name that XCTest does not know, or a build that lists no tests, fails.
--base, --event, and --paths choose as in scripts/select-tests.py. --jobs is how many run at once.
--failures <file> gets "<suite><TAB><name>" for each that failed. --build-only stops before the tests.
"""

import argparse
import importlib.util
import json
import os
import platform
import re
import signal
import subprocess
import sys
import tempfile
import threading
import time
import xml.etree.ElementTree as ElementTree
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TIMES = ROOT / ".build" / "test-times.json"
XCTEST = re.compile(r"^\w+\.\w+/\w+$")
# The tests of a class read the same recorded calls, which takes most of their time, so they share a process.
READS_ONCE = {"MeetingSpeakers"}
# How many of some tests run at once, by a part of their names.
AT_ONCE = {
    # They write small files all the time, and APFS lets only a few processes do that at once: 8 of
    # them at once take longer than 4 after 4, and twice the processor.
    "SyncSimulationTests": 4,
}
if platform.mac_ver()[0].startswith("15."):
    # Core ML of macOS 15 crashes now and then, in E5RT::AsyncEvent: in 3 of 60 runs with 5 of them at
    # once, in 2 of 75 one after another on a busy Mac, and in none of 60 on a quiet one. So this makes
    # it rarer at best, and a crash here is one that the app can have too.
    AT_ONCE["SceneReplayTests|VoiceSeparationTests"] = 1
# The tests of the app wait for the screen about half of their time, so they leave room for others.
APP, SHARE_OF_APP = "Kikitori", 0.6
QUICK = 1.5
# One that hangs is a failure with a name, long before CI stops the whole job.
TIMEOUT = 600
IS_MAC = sys.platform == "darwin"

spec = importlib.util.spec_from_file_location("select_tests", ROOT / "scripts" / "select-tests.py")
select_tests = importlib.util.module_from_spec(spec)
spec.loader.exec_module(select_tests)


class Failed(Exception):
    pass


def run(*command, cwd=ROOT, env=None, timeout=None):
    """(whether it ended well, all it wrote)"""
    process = subprocess.Popen([str(part) for part in command], cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
    try:
        log, late = process.communicate(timeout=timeout)[0], ""
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        log, late = process.communicate()[0], f"\nIt was stopped after {timeout} s."
    if process.returncode < 0 and not late:
        late = f"\nIt was ended by {signal.Signals(-process.returncode).name}."
        # Nobody writes a report of a process that was killed.
        late += "" if process.returncode == -signal.SIGKILL else "\n" + crash(process.pid)
    return process.returncode == 0, log.decode(errors="replace") + late


def crash(process):
    """Where a process crashed, from the report that macOS writes a moment later. Empty when there is none."""
    for _ in range(60 if IS_MAC else 0):
        for file in sorted((Path.home() / "Library/Logs/DiagnosticReports").glob("*.ips"), key=lambda file: -file.stat().st_mtime)[:20]:
            try:
                report = json.loads(file.read_text(errors="replace").split("\n", 1)[1])
                if report["pid"] != process:
                    continue
                frames = report["threads"][report["faultingThread"]]["frames"]
                places = [f"  {report['usedImages'][one['imageIndex']].get('name')}  {one.get('symbol', '?')}" for one in frames[:25]]
                return "\n".join([json.dumps(report.get("exception")), json.dumps(report.get("asi")), *places])
            except (ValueError, KeyError, IndexError, OSError):
                continue
        time.sleep(0.5)
    return ""


class Package:
    def __init__(self, name, folder):
        self.name, self.folder = name, ROOT / folder
        # What the tests of Linux read and write is in memory, where it is three times as fast.
        memory = Path("/dev/shm")
        self.scratch = memory / "kikitori-build" / name if not IS_MAC and memory.is_dir() else self.folder / ".build"
        self.options = ["--package-path", self.folder, "--scratch-path", self.scratch]
        self.env = os.environ | ({"TMPDIR": str(memory)} if not IS_MAC and memory.is_dir() else {})

    def build(self):
        ended, log = run("swift", "build", "--build-tests", *self.options, env=self.env)
        if not ended:
            raise Failed(log)

    def list(self):
        ended, log = run("swift", "test", "list", "--skip-build", *self.options, env=self.env)
        names = [line for line in log.split("\n") if re.match(r"^\w+\.\S", line)]
        if not ended or not names:
            raise Failed(f"{log}\n{self.name} lists no tests.")
        return names

    def bundle(self):
        ended, log = run("swift", "build", "--show-bin-path", *self.options, env=self.env)
        found = sorted(Path(log.strip().split("\n")[-1]).glob("*.xctest")) if ended else []
        if len(found) != 1:
            raise Failed(f"{log}\n{self.name} has {len(found)} test bundles, not one.")
        return found[0]


class Job:
    """One process with a number of tests. It must say `says`, or with `counts` that XCTest ran each of them."""

    def __init__(self, name, command, tests=1, says=None, counts=False, cwd=ROOT, env=None):
        self.counts = counts
        self.name, self.command, self.tests, self.says, self.cwd, self.env = name, command, tests, says, cwd, env
        self.suite = ""
        self.failed, self.log, self.seconds, self.skipped = [], "", 0, []

    def run(self):
        started = time.monotonic()
        ended, self.log = run(*self.command, cwd=self.cwd, env=self.env, timeout=TIMEOUT)
        self.seconds = time.monotonic() - started
        if not ended:
            self.failed = [self.name]
        elif self.says and not re.search(self.says, self.log):
            self.failed = [self.name]
            self.log += f"\n{self.name} did not run: the output does not say {self.says}"
        elif self.counts and (ran := len(re.findall(r"Test Case '.*' (?:passed|skipped) \(", self.log))) != self.tests:
            self.failed = [self.name]
            self.log += f"\n{self.name} ran {ran} of its {self.tests} tests."
        self.skipped = [f"{suite}/{test}: {why}" for suite, test, why in re.findall(r"-?\[?([\w.]+)[ .](\w+)\]? : Test skipped(?: -|:)? ?(.*)", self.log)]
        self.failed = sorted({f"{suite}/{test}" for suite, test in re.findall(r"Test Case '(?:-\[)?([\w.]+)[ .](\w+)\]?' failed", self.log)}) or self.failed


def mac_jobs(package, only, times):
    names = [name for name in package.list() if not only or re.search(only, name)]
    xctest = subprocess.run(["xcrun", "-f", "xctest"], capture_output=True, text=True, check=True).stdout.strip()
    bundle = package.bundle()
    classes = {}
    for name in filter(XCTEST.match, names):
        classes.setdefault(name.split("/")[0], []).append(name)
    groups = {}
    for one, tests in classes.items():
        # Starting a process takes longer than most tests, so a class that was quick the last time gets one.
        took = times.get(one, sum(times.get(test, QUICK) for test in tests))
        groups |= {one: tests} if package.name in READS_ONCE or took < QUICK else {test: [test] for test in tests}
    jobs = [Job(name, [xctest, "-XCTest", ",".join(tests), bundle], tests=len(tests), counts=True) for name, tests in groups.items()]
    # Swift Testing runs its tests side by side by itself.
    others = [name for name in names if not XCTEST.match(name)]
    if others:
        filters = [part for name in others for part in ("--filter", "^" + re.escape(name.split("(")[0]) + r"\b")] if only else []
        jobs.append(Job(f"{package.name} (Swift Testing)", ["swift", "test", "--skip-build", "--disable-xctest", *package.options, *filters],
                        tests=len(others), says=rf"Test run with {len(others)} tests?\b.* passed"))
    return jobs


class LinuxJob(Job):
    """All tests of a package, which `swift test` runs in a process each."""

    def __init__(self, package, only):
        names = [name for name in package.list() if not only or re.search(only, name)]
        self.xctests = [name for name in names if XCTEST.match(name)]
        others = len(names) - len(self.xctests)
        self.report = None if package.name in READS_ONCE else Path(tempfile.mkdtemp()) / "tests.xml"
        command = ["swift", "test", "--skip-build", *package.options, *(["--filter", only] if only else [])]
        super().__init__(package.name, command + (["--parallel", "--xunit-output", self.report] if self.report else []), tests=len(names), env=package.env,
                         says=rf"Test run with {others} tests?\b.* passed" if others else None, counts=not self.report)
        self.times = {}

    def run(self):
        super().run()
        if not self.report:
            return
        cases = list(ElementTree.parse(self.report).iter("testcase")) if self.report.exists() else []
        self.times = {f"{case.get('classname')}/{case.get('name')}": float(case.get("time")) for case in cases}
        self.failed = [f"{case.get('classname')}/{case.get('name')}" for case in cases if case.find("failure") is not None] or self.failed
        missing = set(self.xctests) - set(self.times)
        if missing and not self.failed:
            self.failed = sorted(missing)
            self.log += f"\n{len(missing)} of the {len(self.xctests)} tests that {self.name} lists did not run."


def run_all(jobs, count):
    """Runs `count` at once, in the order of the list, and more of APP, but no more of some than AT_ONCE says. Prints what fails."""
    waiting, running, changed = list(jobs), [], threading.Condition()

    def share(job):
        return SHARE_OF_APP if job.suite == APP else 1

    def fits(job):
        return (not running or sum(map(share, running)) + share(job) <= count) and all(
            sum(bool(re.search(some, other.name)) for other in running) < most for some, most in AT_ONCE.items() if re.search(some, job.name))

    def work():
        while True:
            with changed:
                while True:
                    if not waiting:
                        return
                    job = next(filter(fits, waiting), None)
                    if job:
                        break
                    changed.wait()
                waiting.remove(job)
                running.append(job)
            job.run()
            with changed:
                running.remove(job)
                changed.notify_all()
                if job.failed:
                    print(f"\n=== {job.name} failed\n{job.log}", flush=True)

    threads = [threading.Thread(target=work) for _ in range(int(count / SHARE_OF_APP) or 1)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()


def other_jobs(suite):
    if suite == select_tests.CLI:
        # -count=1: Go would take an old result when only a file outside cli/ changed, such as skills/.
        return [Job("cli (go vet)", ["go", "vet", "./..."], cwd=ROOT / "cli"),
                Job("cli (go test)", ["go", "test", "-count=1", *(["-race"] if os.environ.get("CI") else []), "./..."], says=r"(?m)^ok\s", cwd=ROOT / "cli")]
    jobs = []
    for file in sorted((ROOT / "scripts").glob("test-*.py")):
        for name, body in re.findall(r"(?ms)^class (\w+)\(.*?\n(.*?)(?=^\S|\Z)", file.read_text()):
            jobs += [Job(f"{file.name} {name}.{test}", [sys.executable, file, f"{name}.{test}"], says=r"Ran 1 test\b") for test in re.findall(r"^    def (test\w*)\(", body, re.M)]
    return jobs


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    select_tests.add_choices(parser)
    parser.add_argument("suites", nargs="*")
    parser.add_argument("--only", metavar="REGEX")
    parser.add_argument("--jobs", type=int, default=os.cpu_count())
    parser.add_argument("--slowest", type=int, default=10)
    parser.add_argument("--failures", type=Path)
    parser.add_argument("--build-only", action="store_true")
    options = parser.parse_args()
    began = time.monotonic()
    repository = select_tests.Repository()
    if unknown := set(options.suites) - set(repository.suites):
        sys.exit(f"error: there is no suite {', '.join(unknown)}; there are {', '.join(repository.suites)}")
    chosen = {suite: "asked for" for suite in options.suites} or select_tests.select(options, repository)
    for suite, reason in chosen.items():
        print(f"{suite}: {reason}", flush=True)
    if not chosen:
        print("The change needs no tests.")
        return

    times = json.loads(TIMES.read_text()) if TIMES.exists() else {}
    failed, jobs = [], []
    packages = [Package(name, repository.packages[name]) for name in chosen if name in repository.packages]
    lock = threading.Lock()

    def prepare(package):
        try:
            package.build()
            found = [] if options.build_only else mac_jobs(package, options.only, times) if IS_MAC else [LinuxJob(package, options.only)]
            for job in found:
                job.suite = package.name
            with lock:
                jobs.extend(found)
        except Failed as problem:
            with lock:
                failed.append((package.name, f"{package.name} (build)"))
                print(f"\n=== {package.name} does not build\n{problem}", flush=True)

    # Each build uses all processors, and the Mac of CI has 3 with 7 GB for them.
    with ThreadPoolExecutor(max(1, os.cpu_count() // 3)) as pool:
        list(pool.map(prepare, packages))
    built = time.monotonic()
    print(f"built in {built - began:.0f} s", flush=True)
    if options.build_only:
        sys.exit(1 if failed else 0)
    for suite in chosen:
        if suite not in repository.packages and not options.only:
            for job in other_jobs(suite):
                job.suite = suite
                jobs.append(job)
    if not jobs and not failed:
        sys.exit("error: no test has such a name")

    jobs.sort(key=lambda job: -times.get(job.name, float("inf")))
    run_all(jobs, options.jobs)
    ended = time.monotonic()

    took = {job.name: job.seconds for job in jobs}
    TIMES.parent.mkdir(exist_ok=True)
    TIMES.write_text(json.dumps(times | took, indent=0, sort_keys=True))
    for job in jobs:
        took.update(getattr(job, "times", {}))
    for name, seconds in sorted(took.items(), key=lambda item: -item[1])[: options.slowest]:
        print(f"{seconds:6.1f} s  {name}")
    failed += [(job.suite, name) for job in jobs for name in job.failed]
    skipped = [name for job in jobs for name in job.skipped]
    for name in skipped:
        print(f"skipped: {name}")
    print(f"{sum(job.tests for job in jobs)} tests, {len(skipped)} skipped, {len(failed)} failed; "
          f"build {built - began:.0f} s, tests {ended - built:.0f} s, together {ended - began:.0f} s")
    if options.failures:
        options.failures.write_text("".join(f"{suite}\t{name}\n" for suite, name in failed))
    for _, name in failed:
        print(f"failed: {name}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
