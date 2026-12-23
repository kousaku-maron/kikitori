#!/usr/bin/env python3
"""Tests scripts/select-tests.py and scripts/run-tests.py: python3 scripts/test-select-tests.py"""

import importlib.util
import json
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

SCRIPTS = Path(__file__).resolve().parent


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), SCRIPTS / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


selection = load("select-tests")
running = load("run-tests")

APP = '.package(path: "Packages/Top"), .package(url: "https://example.com/x.git", exact: "1.0.0")'
FILES = {
    "Package.swift": f"let package = Package(dependencies: [{APP}])",
    "Sources/App/Main.swift": "",
    "Tests/AppTests/MainTests.swift": 'let tool = root.appendingPathComponent("cli")',
    "Resources/Info.plist": "",
    "Packages/Top/Package.swift": 'let package = Package(dependencies: [ // .package(path: "../Alone")\n .package(path: "../Base")])',
    "Packages/Top/Sources/Top/Top.swift": "",
    "Packages/Top/Tests/TopTests/TopTests.swift": 'let rules = "cli/testdata/rules.json", page = "docs/format.md"',
    "Packages/Base/Package.swift": "let package = Package()",
    "Packages/Base/Sources/Base/Base.swift": "",
    "Packages/Base/Tests/BaseTests/BaseTests.swift": "",
    "Packages/Alone/Package.swift": "let package = Package()",
    "Packages/Alone/Sources/Alone/Alone.swift": "",
    "Packages/Alone/Tests/AloneTests/AloneTests.swift": "",
    "experiments/try/Package.swift": 'let package = Package(dependencies: [.package(path: "../../Packages/Base")])',
    "experiments/try/Sources/Try/main.swift": "",
    "cli/go.mod": "", "cli/main.go": "", "cli/testdata/rules.json": "{}",
    "scripts/check.py": "", "scripts/build.sh": "", ".githooks/pre-push": "",
    ".github/workflows/check.yml": "", "docs/format.md": "", "docs/other.md": "", "README.md": "",
}
EVERY = {"Kikitori", "Top", "Base", "Alone", "cli", "scripts"}


class Select(unittest.TestCase):
    """On a repository that is made up."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        for path, text in FILES.items():
            (self.root / path).parent.mkdir(parents=True, exist_ok=True)
            (self.root / path).write_text(text)
        self.repository = selection.Repository(self.root, list(FILES))

    def chosen(self, *paths):
        return set(self.repository.select(paths))

    def test_a_package_brings_all_that_are_built_from_it(self):
        self.assertEqual(self.chosen("Packages/Base/Sources/Base/Base.swift"), {"Base", "Top", "Kikitori"})
        self.assertEqual(self.chosen("Packages/Top/Sources/Top/Top.swift"), {"Top", "Kikitori"})
        self.assertEqual(self.chosen("Sources/App/Main.swift"), {"Kikitori"})
        self.assertEqual(self.chosen("Resources/Info.plist"), {"Kikitori"})

    def test_a_test_brings_only_its_own_package(self):
        self.assertEqual(self.chosen("Packages/Base/Tests/BaseTests/BaseTests.swift"), {"Base"})

    def test_a_dependency_in_a_comment_is_none(self):
        self.assertEqual(self.chosen("Packages/Alone/Tests/AloneTests/AloneTests.swift"), {"Alone"})

    def test_a_suite_that_reads_the_file_is_needed(self):
        self.assertEqual(self.chosen("cli/testdata/rules.json"), {"cli", "Top", "Kikitori"})
        self.assertEqual(self.chosen("cli/main.go"), {"cli", "Kikitori"})
        self.assertEqual(self.chosen("docs/format.md"), {"Top"})

    def test_prose_needs_nothing(self):
        self.assertEqual(self.chosen("README.md", "docs/other.md", "Packages/Base/README.md"), set())

    def test_what_is_shared_or_unknown_needs_everything(self):
        for path in ["Package.swift", "Package.resolved", "Packages/Alone/Package.swift", ".github/workflows/check.yml", "scripts/select-tests.py",
                     "scripts/run-tests.py", "scripts/test-select-tests.py", "scripts/build.sh", ".gitignore", "new/folder/file.swift", "file"]:
            self.assertEqual(self.chosen(path), EVERY, path)

    def test_scripts_need_only_their_own_tests(self):
        self.assertEqual(self.chosen("scripts/check.py", ".githooks/pre-push"), {"scripts"})

    def test_a_deleted_or_new_file_counts_like_a_changed_one(self):
        self.assertEqual(self.chosen("Packages/Alone/Sources/Alone/Gone.swift"), {"Alone"})

    def test_test_data_is_always_checked(self):
        self.repository.suites.append(selection.TEST_DATA_SUITE)
        self.assertEqual(self.chosen("Packages/Alone/Tests/AloneTests/Fixtures/a.json"), {"Alone", selection.TEST_DATA_SUITE})

    def test_every_choice_has_a_reason(self):
        reasons = self.repository.select(["Packages/Base/Sources/Base/Base.swift", "cli/main.go"])
        self.assertEqual(reasons["Base"], "Packages/Base/Sources/Base/Base.swift changed")
        self.assertIn("built from Base", reasons["Top"])
        self.assertEqual(reasons["cli"], "cli/main.go changed")


class Command(unittest.TestCase):
    """The commands, in a repository of git."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        for path, text in FILES.items():
            (self.root / path).parent.mkdir(parents=True, exist_ok=True)
            (self.root / path).write_text(text)
        shutil.copy(SCRIPTS / "select-tests.py", self.root / "scripts")
        self.git("init", "-q", "-b", "main")
        self.commit()

    def git(self, *arguments):
        subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "core.hooksPath=/dev/null", *arguments], cwd=self.root, check=True, capture_output=True)

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "-qm", "x")

    def select(self, *arguments, stdin=""):
        done = subprocess.run([sys.executable, "scripts/select-tests.py", *arguments], cwd=self.root, input=stdin, capture_output=True, text=True)
        self.assertEqual(done.returncode, 0, done.stderr)
        return done.stdout

    def suites(self, *arguments, **options):
        return {line.split("\t")[0] for line in self.select(*arguments, **options).splitlines()}

    def test_a_branch_counts_commits_edits_and_new_files(self):
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        self.assertEqual(self.suites(), set())
        (self.root / "Packages/Alone/new.swift").write_text("")
        self.assertEqual(self.suites(), {"Alone"})
        self.commit()
        (self.root / "cli/main.go").write_text("x")
        self.assertEqual(self.suites(), {"Alone", "cli", "Kikitori"})

    def test_a_moved_file_counts_in_both_places(self):
        self.git("mv", "Packages/Alone/Sources/Alone/Alone.swift", "Sources/App/Moved.swift")
        self.assertEqual(self.suites("--base", "HEAD"), {"Alone", "Kikitori"})

    def test_a_pull_request_reads_its_merge_and_other_events_take_all(self):
        (self.root / "Packages/Alone/new.swift").write_text("")
        self.commit()
        self.assertEqual(self.suites("--event", "pull_request"), {"Alone"})
        self.assertEqual(self.suites("--event", "push"), EVERY)
        self.assertEqual(self.select("--event", "pull_request", "--suite", "Alone"), "run=yes\n")
        self.assertEqual(self.select("--event", "pull_request", "--suite", "cli"), "run=no\n")

    def test_a_change_that_cannot_be_read_takes_all(self):
        self.assertEqual(self.suites("--event", "pull_request"), EVERY)
        self.assertEqual(self.suites(), EVERY)
        self.assertEqual(self.suites("--base", "no-such-commit"), EVERY)

    def test_a_suite_with_a_wrong_name_stops(self):
        done = subprocess.run([sys.executable, "scripts/select-tests.py", "--all", "--suite", "Alnoe"], cwd=self.root, capture_output=True, text=True)
        self.assertNotEqual(done.returncode, 0)


class Order(unittest.TestCase):
    def run_all(self, names, count):
        """The most that ran at once: of all, and of the ones that crowd each other."""
        now, most, ran, lock = [], [0, 0], [], threading.Lock()

        class Fake:
            failed = []

            def __init__(self, name):
                self.name, self.suite = name, name.split("/")[0]

            def run(self):
                with lock:
                    now.append(self.name)
                    most[0] = max(most[0], len(now))
                    most[1] = max(most[1], sum("Crowd" in name for name in now))
                time.sleep(0.01)
                with lock:
                    now.remove(self.name)
                    ran.append(self.name)

        with mock.patch.object(running, "AT_ONCE", {"Crowd|Other": 4}):
            running.run_all([Fake(name) for name in names], count)
        self.assertEqual(sorted(ran), sorted(names))
        return most

    def test_all_run_once_and_the_ones_that_crowd_each_other_only_a_few_at_once(self):
        most, few = self.run_all([f"Core/Crowd{n}" for n in range(12)] + [f"Core/{n}" for n in range(12)], 10)
        self.assertEqual(few, 4)
        self.assertGreater(most, 1)
        self.assertLessEqual(most, 10)

    def test_more_tests_of_the_app_run_at_once_because_they_wait(self):
        most, _ = self.run_all([f"{running.APP}/{n}" for n in range(40)], 6)
        self.assertGreater(most, 6)
        self.assertLessEqual(most, 10)
        self.assertEqual(self.run_all([f"{running.APP}/{n}" for n in range(3)], 1)[0], 1)


class ThisRepository(unittest.TestCase):
    def setUp(self):
        self.repository = selection.Repository()

    def test_the_dependencies_are_those_that_swift_sees(self):
        if not shutil.which("swift"):
            self.skipTest("no swift here")
        for name, folder in self.repository.packages.items():
            dump = subprocess.run(["swift", "package", "dump-package", "--package-path", selection.ROOT / folder], capture_output=True, text=True, check=True)
            seen = {Path(one["path"]).name for dependency in json.loads(dump.stdout)["dependencies"] for one in dependency.get("fileSystem", [])}
            self.assertEqual({(self.repository.packages[need].rstrip("/") or ".").rsplit("/", 1)[-1] for need in self.repository.needs[name]}, seen, name)

    def test_each_suite_runs_somewhere_in_a_pull_request_or_only_on_a_mac(self):
        workflow = (selection.ROOT / ".github/workflows/check.yml").read_text()
        listed = re.search(r"suite: \[(.*?)\]", workflow, re.S)
        self.assertEqual({name.strip() for name in listed[1].split(",")}, set(self.repository.suites) - {selection.APP})

    def test_what_a_suite_reads_outside_itself_is_known(self):
        for path, suites in {"cli/internal/auth/testdata/r2-key-rules.json": {"KikitoriR2", "MeetingCore", "cli", "Kikitori"},
                             "Packages/MeetingSpeakers/Scenes/turns/ax.jsonl": {"MeetingSpeakers", "MeetingCore", "Kikitori", "meet-speaker"},
                             "experiments/meet-speaker/scenes/turns.txt": {"meet-speaker", "MeetingCore"},
                             "scripts/check-leaks.py": {"scripts", "Kikitori"}, "skills/kikitori-r2/SKILL.md": {"cli"},
                             "Sources/Kikitori/KikitoriApp.swift": {"Kikitori"}}.items():
            self.assertLessEqual(suites, set(self.repository.select([path])), path)


class Run(unittest.TestCase):
    """What scripts/run-tests.py believes of a process."""

    def job(self, code, **options):
        job = running.Job("a test", [sys.executable, "-c", code], **options)
        job.run()
        return job

    def test_a_test_must_say_that_it_ran(self):
        self.assertEqual(self.job("print('ok 5')", says=r"^ok").failed, [])
        self.assertEqual(self.job("print('nothing')", says=r"^ok").failed, ["a test"])
        self.assertEqual(self.job("print('ok 5'); exit(1)", says=r"^ok").failed, ["a test"])
        self.assertEqual(self.job("print(\"Test Case '-[A.B c]' passed (0.1 seconds).\")", counts=True).failed, [])
        self.assertEqual(self.job("print(\"Test Case '-[A.B c]' passed (0.1 seconds).\")", tests=2, counts=True).failed, ["a test"])
        self.assertEqual(self.job("print('Executed 0 tests, with 0 failures')", counts=True).failed, ["a test"])

    def test_the_failed_tests_of_a_group_are_named(self):
        job = self.job("print(\"Test Case '-[A.B c]' failed (0.1 seconds).\\nTest Case '-[A.B d]' passed (0.1 seconds).\"); exit(1)", says="Executed")
        self.assertEqual(job.failed, ["A.B/c"])
        # As XCTest writes it on Linux.
        self.assertEqual(self.job("print(\"Test Case 'B.c' failed (0.1 seconds)\"); exit(1)").failed, ["B/c"])

    def test_a_crash_says_how_it_ended(self):
        job = self.job("import os, signal; os.kill(os.getpid(), signal.SIGKILL)")
        self.assertEqual(job.failed, ["a test"])
        self.assertIn("It was ended by SIGKILL.", job.log)

    def test_skipped_tests_are_named_with_the_reason(self):
        self.assertEqual(self.job("print('/a/B.swift:80: -[A.B c] : Test skipped - no model')").skipped, ["A.B/c: no model"])
        self.assertEqual(self.job("print('/a/B.swift:80: B.c : Test skipped: no model')").skipped, ["B/c: no model"])


if __name__ == "__main__":
    unittest.main()
