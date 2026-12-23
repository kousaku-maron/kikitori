#!/usr/bin/env python3
"""Tests scripts/main-tests.py on a GitHub that is made up: python3 scripts/test-main-tests.py"""

import importlib.util
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

spec = importlib.util.spec_from_file_location("main_tests", Path(__file__).resolve().parent / "main-tests.py")
main_tests = importlib.util.module_from_spec(spec)
spec.loader.exec_module(main_tests)

SHA, OLD = "a" * 40, "b" * 40
NOW = datetime(2026, 12, 23, 12, tzinfo=timezone.utc)


def mac(tests, job=None, name="All tests (macOS)"):
    return main_tests.Job(name, job or tests, {"Get the parts": "success", "Run the tests": tests})


# As GitHub wrote them beside the jobs of real runs.
NOTES = {"no machine": "The job was not acquired by Runner of type hosted even after multiple attempts\nDue to capacity constraints, jobs may wait.",
         "by hand": "The run was canceled by @someone.\nDue to capacity constraints, jobs may wait."}
NO_MACHINE = main_tests.Job("All tests (macOS)", "cancelled", {}, "no machine")
BY_HAND = main_tests.Job("All tests (macOS)", "cancelled", {}, "by hand")
NO_DOWNLOAD = main_tests.Job("All tests (macOS)", "failure", {"Get the parts": "failure", "Run the tests": "skipped"})
LINUX = main_tests.Job("KikitoriR2", "success", {"Run the tests": "success"})


class FakeGitHub:
    def __init__(self, jobs=(), head=SHA, runs=()):
        self.now_at, self.past, self.started, self.opened, self.said = head, list(runs), [], [], []
        self.of_run = {1: list(jobs)}

    def head(self):
        return self.now_at

    def issues(self, title):
        return [number for number, open in enumerate(self.opened) if open == title]

    def open(self, title, body):
        self.opened.append(title)
        self.said.append(body)

    def comment(self, issue, body):
        self.said.append(body)

    def close(self, issue, body):
        self.opened[issue] = None
        self.said.append(body)

    def start(self, workflow, ref, attempt):
        self.started.append((workflow, ref, attempt))

    def notes(self, job):
        return NOTES.get(job, "")

    def runs(self, query):
        return [run for run in self.past if not query.startswith("head_sha=") or run["head_sha"] == query.removeprefix("head_sha=")]

    def jobs(self, run):
        return self.of_run[run]

    def add_run(self, days, *jobs, sha=OLD):
        number = len(self.of_run) + 1
        self.of_run[number] = list(jobs)
        self.past.append({"id": number, "head_sha": sha, "html_url": f"https://example.com/{number}", "created_at": (NOW - timedelta(days=days)).strftime("%Y-%m-%dT%H:%M:%SZ")})


def alert(github, mac="success", linux="success", failures="", attempt=1, chosen=None):
    return main_tests.alert(github, SHA, 1, "https://example.com/run", {"mac": mac, "linux": linux}, failures, attempt, chosen)


class Alert(unittest.TestCase):
    def test_a_failure_opens_one_issue_and_then_comments(self):
        github = FakeGitHub([mac("failure"), LINUX])
        for _ in range(2):
            alert(github, "failure", failures="Kikitori\tKikitoriTests.KeyboardTests/testA\n")
        self.assertEqual(github.opened, [main_tests.FAILING])
        self.assertEqual(len(github.said), 2)
        for body in github.said:
            self.assertIn(SHA, body)
            self.assertIn("KikitoriTests.KeyboardTests/testA", body)
            self.assertIn("https://example.com/run", body)
        self.assertEqual(github.started, [])

    def test_the_issue_closes_when_the_newest_main_passes(self):
        github = FakeGitHub([mac("success"), LINUX])
        github.opened = [main_tests.FAILING]
        alert(github)
        self.assertEqual(github.opened, [None])
        alert(github)
        self.assertEqual(len(github.said), 1, "nothing to close, nothing to say")

    def test_two_issues_that_opened_at_once_both_close(self):
        github = FakeGitHub([mac("success"), LINUX])
        github.opened = [main_tests.FAILING, "another", main_tests.FAILING]
        alert(github)
        self.assertEqual(github.opened, [None, "another", None])

    def test_a_run_of_an_older_commit_changes_nothing(self):
        for jobs, result in [([mac("failure")], "failure"), ([mac("success")], "success"), ([NO_MACHINE], "cancelled")]:
            github = FakeGitHub(jobs, head=OLD)
            github.opened = [main_tests.FAILING]
            alert(github, result, failures="Kikitori\tA.B/c\n")
            self.assertEqual((github.opened, github.said, github.started), ([main_tests.FAILING], [], []))

    def test_no_machine_or_no_download_starts_again_and_opens_nothing(self):
        for job, result in [(NO_MACHINE, "cancelled"), (NO_DOWNLOAD, "failure")]:
            github = FakeGitHub([job, LINUX])
            github.opened = [main_tests.FAILING]
            for attempt in range(1, main_tests.ATTEMPTS + 1):
                alert(github, result, attempt=attempt)
            self.assertEqual(github.started, [("main.yml", "main", attempt) for attempt in range(2, main_tests.ATTEMPTS + 1)])
            self.assertEqual((github.opened, github.said), ([main_tests.FAILING], []), "nothing showed that it is fixed")

    def test_what_someone_stopped_stays_stopped(self):
        github = FakeGitHub([BY_HAND, LINUX])
        alert(github, "cancelled")
        self.assertEqual((github.started, github.said), ([], []))

    def test_a_skipped_job_is_no_success(self):
        github = FakeGitHub([LINUX])
        github.opened = [main_tests.FAILING]
        alert(github, "skipped")
        self.assertEqual(github.opened, [main_tests.FAILING])

    def test_a_failure_on_linux_counts_too(self):
        github = FakeGitHub([mac("success"), main_tests.Job("KikitoriR2", "failure", {"Run the tests": "failure"})])
        alert(github, linux="failure")
        self.assertIn("KikitoriR2", github.said[0])

    def test_a_suite_that_the_pull_request_did_not_choose_is_pointed_out(self):
        github = FakeGitHub([mac("failure")])
        alert(github, "failure", failures="Kikitori\tA.B/c\nKikitoriR2\tD.E/f\n", chosen=["Kikitori"])
        self.assertIn("選ばれない組です：KikitoriR2。", github.said[0])
        alert(github, "failure", failures="Kikitori\tA.B/c\n", chosen=["Kikitori"])
        self.assertNotIn("選ばれない組", github.said[1])

    def test_only_names_of_tests_get_into_the_issue(self):
        text = "Kikitori\tA.B/c\nKikitori\tsaid 'something' to @someone\nno tab\nKikitori\t" + "x" * 300 + "\nHaasCoreML\tHaasCoreML (build)\n"
        self.assertEqual(main_tests.names(text), [("Kikitori", "A.B/c"), ("HaasCoreML", "HaasCoreML (build)")])

    def test_a_long_list_is_cut(self):
        github = FakeGitHub([mac("failure")])
        alert(github, "failure", failures="".join(f"Kikitori\tA.B/c{n}\n" for n in range(35)))
        self.assertIn("ほか 5 件", github.said[0])


class Again(unittest.TestCase):
    def again(self, *jobs, attempt=1):
        github = FakeGitHub(jobs)
        main_tests.again(github, "release.yml", "v1.2.3", 1, attempt)
        return github.started

    def test_a_release_without_a_machine_starts_again_from_its_tag(self):
        waiting, done = main_tests.Job("Publish the GitHub Release", "skipped", {}), main_tests.Job("Build CLI binaries", "success", {})
        itself = main_tests.Job("Start again without a machine", None, {})
        self.assertEqual(self.again(NO_MACHINE, waiting, done, itself), [("release.yml", "v1.2.3", 2)])
        self.assertEqual(self.again(NO_MACHINE, attempt=main_tests.ATTEMPTS), [])

    def test_nothing_else_starts_a_release_again(self):
        failed = main_tests.Job("Build, sign, and notarize", "failure", {"Sign": "failure"})
        for jobs in [[BY_HAND], [failed], [failed, NO_MACHINE], [NO_DOWNLOAD], [mac("failure")], [mac("success")], []]:
            self.assertEqual(self.again(*jobs), [], jobs)


class Fresh(unittest.TestCase):
    def test_days_without_a_whole_run_open_one_issue(self):
        github = FakeGitHub()
        github.add_run(0, NO_MACHINE)
        github.add_run(1, NO_DOWNLOAD)
        github.add_run(2, mac("success", name="Some tests (macOS)"))
        github.add_run(4, mac("success"))
        main_tests.fresh(github, NOW)
        main_tests.fresh(github, NOW)
        self.assertEqual((github.opened, len(github.said)), ([main_tests.STALE], 1))
        # A failure is a whole run too.
        github.add_run(0, mac("failure"))
        github.past.insert(0, github.past.pop())
        main_tests.fresh(github, NOW)
        self.assertEqual(github.opened, [None])

    def test_no_run_at_all_opens_it_too(self):
        github = FakeGitHub()
        main_tests.fresh(github, NOW)
        self.assertEqual(github.opened, [main_tests.STALE])


class Tested(unittest.TestCase):
    def test_only_all_tests_of_that_commit_count(self):
        for jobs, sha, passed in [([mac("success")], SHA, True), ([mac("success")], OLD, False), ([mac("failure")], SHA, False),
                                  ([NO_MACHINE], SHA, False), ([NO_DOWNLOAD], SHA, False), ([], SHA, False),
                                  ([mac("success", job="cancelled")], SHA, False), ([mac("success")._replace(conclusion=None)], SHA, False),
                                  ([mac("success", name="Some tests (macOS)")], SHA, False)]:
            github = FakeGitHub()
            github.add_run(0, *jobs, sha=sha)
            self.assertEqual(main_tests.tested(github, SHA), passed, (jobs, sha))

    def test_one_run_that_passed_is_enough(self):
        github = FakeGitHub()
        github.add_run(0, NO_MACHINE, sha=SHA)
        github.add_run(1, mac("success"), sha=SHA)
        self.assertTrue(main_tests.tested(github, SHA))

    def test_what_is_no_commit_stops(self):
        with self.assertRaises(SystemExit):
            main_tests.tested(FakeGitHub(), "main")


if __name__ == "__main__":
    unittest.main()
