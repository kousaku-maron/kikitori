#!/usr/bin/env python3
"""Says which tests a change needs, and why (docs/testing.md).

    scripts/select-tests.py                     this branch against origin/main, with what is not committed
    scripts/select-tests.py --base <commit>     the same against another commit
    scripts/select-tests.py --event <event>     in CI: a pull_request reads its diff, any other event takes all
    scripts/select-tests.py --paths             reads the changed paths from stdin, one on a line
    scripts/select-tests.py --all

It prints "<suite><TAB><reason>" for each suite. With --suite <suite> after any of these it prints
run=yes or run=no, for GITHUB_OUTPUT.

A suite is a Swift package that has tests, the Go CLI, or the tests of the scripts. A change needs the
suite it is in, every package that depends on that one (unless only its tests changed), and every
suite that reads the changed file.
All of that is read from the repository: the dependencies from Package.swift, and the files that a
suite reads from the paths written in its code. What this script cannot place needs every suite.
"""

import argparse
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP, CLI, SCRIPTS = "Kikitori", "cli", "scripts"

# What the tests are built from, and what chooses and runs them.
SHARED = re.compile(r"(^|/)(Package\.swift|Package\.resolved|go\.mod)$|^\.github/|^scripts/(test-)?(select|run)-tests\.py$")
# The folders of the app. The rest of the root belongs to no package.
APP_FOLDERS = ("Sources/", "Tests/", "Resources/")
SCRIPT_FILES = re.compile(r"^scripts/.*\.py$|^scripts/allowed-files\.txt$|^\.githooks/")
# People read these. A suite that reads one too is found by the path in its code.
PROSE = re.compile(r"\.md$|^docs/|^skills/|(^|/)(LICENSE|NOTICE)$")
# TestDataTests looks at every folder with such a name.
TEST_DATA = re.compile(r"(^|/)(scenes|fixtures|fixture)/", re.IGNORECASE)
TEST_DATA_SUITE = "MeetingCore"
CODE = (".swift", ".go", ".py")


def git(*arguments, root=ROOT):
    done = subprocess.run(["git", "-c", "core.quotePath=false", *arguments], cwd=root, capture_output=True, text=True)
    if done.returncode:
        raise RuntimeError((done.stderr.strip() or f"git {arguments[0]} failed").split("\n")[0])
    return [line for line in done.stdout.split("\n") if line]


class Repository:
    """The suites of a checkout: their folders, what depends on what, and what each reads."""

    def __init__(self, root=ROOT, files=None):
        self.root = Path(root)
        self.files = files if files is not None else git("ls-files", "--cached", "--others", "--exclude-standard", root=root)
        self.packages = {}  # name: folder, "" for the app
        self.needs = {}  # name: names of the packages it is built from
        for file in self.files:
            if file.rsplit("/", 1)[-1] == "Package.swift" and (self.root / file).is_file():
                folder = file[: -len("Package.swift")]
                self.packages[folder.rstrip("/").rsplit("/", 1)[-1] or APP] = folder
        by_folder = {folder: name for name, folder in self.packages.items()}
        for name, folder in self.packages.items():
            manifest = re.sub(r"//.*", "", (self.root / folder / "Package.swift").read_text())
            paths = re.findall(r'\.package\(\s*(?:name:\s*"[^"]*",\s*)?path:\s*"([^"]+)"', manifest)
            self.needs[name] = {by_folder[self._joined(folder, path)] for path in paths}
        self.suites = [name for name, folder in self.packages.items() if any(self._is_test(file, name) for file in self.files)]
        self.suites += [CLI] if any(file.startswith("cli/") for file in self.files) else []
        self.suites += [SCRIPTS] if any(SCRIPT_FILES.match(file) for file in self.files) else []
        self.reads = self._find_reads()

    @staticmethod
    def _joined(folder, path):
        parts = folder.rstrip("/").split("/") if folder else []
        for part in path.split("/"):
            if part == "..":
                parts.pop()
            elif part not in ("", "."):
                parts.append(part)
        return "/".join(parts) + "/" if parts else ""

    def _is_test(self, file, name):
        return self.owner(file) == name and file.startswith(self.packages[name] + "Tests/") and file.endswith(".swift")

    def owner(self, file):
        """The package, the CLI, or the scripts that the file is a part of. None for a file of none."""
        if file.startswith("cli/"):
            return CLI
        if SCRIPT_FILES.match(file):
            return SCRIPTS
        inside = [name for name, folder in self.packages.items() if folder and file.startswith(folder)]
        if inside:
            return max(inside, key=lambda name: len(self.packages[name]))
        return APP if file.startswith(APP_FOLDERS) and APP in self.packages else None

    def _find_reads(self):
        """{path of a file or a folder: {suite: the file with the path in it}}, for paths outside the suite."""
        known, reads = set(), {}
        for file in self.files:
            parts = file.split("/")
            known.update("/".join(parts[:count]) for count in range(1, len(parts) + 1))
        for file in self.files:
            suite = self.owner(file)
            if suite not in self.suites or not file.endswith(CODE) or SHARED.search(file) or not (self.root / file).is_file():
                continue
            for text in re.findall(r'"([^"\n\\]+)"', (self.root / file).read_text(errors="ignore")):
                path = text.rstrip("/")
                # A word that is also a folder, such as "cli", counts: the code may join it to a path.
                if path in known and self.owner(path + "/") != suite and self.owner(path) != suite:
                    reads.setdefault(path, {}).setdefault(suite, file)
        return reads

    def users(self, package):
        """The package and all that are built from it."""
        found, more = {package}, [package]
        while more:
            one = more.pop()
            for name, needs in self.needs.items():
                if one in needs and name not in found:
                    found.add(name)
                    more.append(name)
        return found

    def select(self, changed):
        """{suite: reason}, in the order of the suites."""
        reasons = {}

        def need(suites, reason):
            for suite in suites:
                if suite in self.suites:
                    reasons.setdefault(suite, reason)

        for path in changed:
            owner = self.owner(path)
            if SHARED.search(path):
                need(self.suites, f"{path} is shared by all")
                continue
            for read, suites in self.reads.items():
                if path == read or path.startswith(read + "/"):
                    for suite, file in suites.items():
                        need([suite], f"{file} reads {path}")
            if TEST_DATA.search(path):
                need([TEST_DATA_SUITE], f"{path} is test data, which must name nobody")
            if PROSE.search(path):
                continue
            if owner is None:
                need(self.suites, f"{path} is in no package")
            elif owner in self.packages:
                need([owner], f"{path} changed")
                # No other package can be built from the tests of this one.
                if path.startswith(self.packages[owner] + "Tests/"):
                    continue
                need(self.users(owner), f"it is built from {owner}, where {path} changed")
            else:
                need([owner], f"{path} changed")
        return {suite: reasons[suite] for suite in self.suites if suite in reasons}

    def all(self, reason):
        return {suite: reason for suite in self.suites}


def changed_since(base, root=ROOT):
    """What the working tree changes since `base`. Both names of a renamed file."""
    return sorted(set(git("diff", "--name-only", "--no-renames", base, root=root) + git("ls-files", "--others", "--exclude-standard", root=root)))


def select(options, repository):
    if options.all:
        return repository.all("all were asked for")
    if options.paths:
        return repository.select([line.rstrip("\n") for line in sys.stdin if line.strip()])
    try:
        if options.event and options.event != "pull_request":
            return repository.all(f"a {options.event} run takes all")
        # A pull request checks out its merge commit, whose first parent is the base.
        if options.event:
            return repository.select(git("diff", "--name-only", "--no-renames", "HEAD^1", "HEAD"))
        return repository.select(changed_since(options.base or git("merge-base", "origin/main", "HEAD")[0]))
    except (RuntimeError, IndexError) as problem:
        return repository.all(f"the change cannot be read ({problem})")


def add_choices(parser):
    choice = parser.add_mutually_exclusive_group()
    choice.add_argument("--base", metavar="COMMIT")
    choice.add_argument("--event")
    choice.add_argument("--paths", action="store_true")
    choice.add_argument("--all", action="store_true")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    add_choices(parser)
    parser.add_argument("--suite")
    options = parser.parse_args()
    repository = Repository()
    chosen = select(options, repository)
    if options.suite:
        if options.suite not in repository.suites:
            sys.exit(f"error: there is no suite {options.suite}; there are {', '.join(repository.suites)}")
        print("run=yes" if options.suite in chosen else "run=no")
        print(f"{options.suite}: {chosen.get(options.suite, 'nothing that it depends on changed')}", file=sys.stderr)
        return
    for suite, reason in chosen.items():
        print(f"{suite}\t{reason}")


if __name__ == "__main__":
    main()
