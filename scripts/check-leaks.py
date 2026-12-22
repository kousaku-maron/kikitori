#!/usr/bin/env python3
"""Stops what a meeting said, files of meetings, and numbers of real meetings before they are public.

  scripts/check-leaks.py staged             what the next commit would add
  scripts/check-leaks.py message FILE       the message of the next commit
  scripts/check-leaks.py push REMOTE URL    every commit, branch, and tag that a push would send (from the pre-push hook)
  scripts/check-leaks.py history [REV...]   every commit of these (default: HEAD), as `git rev-list` takes them
  scripts/check-leaks.py text [FILE]        a text to post (default: the standard input)
  scripts/check-leaks.py claude             a call of a tool of Claude Code (from .claude/settings.json)
  scripts/check-leaks.py hooks [--install]  whether git runs the hooks here

`--only names,meetings,files,numbers` picks checks. docs/leak-checks.md describes them.

It prints where something was found and what kind it is, never what. Exits 1 when it found something,
and 2 when it could not look. No variable of the environment changes what it looks for.
"""
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True

from leaks import files, meetings, names, numbers, posts, repo  # noqa: E402
from leaks.text import Text  # noqa: E402

CHECKS = ("names", "meetings", "files", "numbers")


def say(message):
    print(f"check-leaks: {message}", file=sys.stderr)


def names_of_this_mac():
    """None without a list."""
    path = os.path.join(repo.home(), ".config/kikitori/denylist")
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8") as f:
        return names.Names(f.read())


class Checks:
    def __init__(self, only):
        self.names = names_of_this_mac() if "names" in only else None
        self.meetings = meetings.Meetings.on_this_mac() if "meetings" in only else None
        self.files = files.Files() if "files" in only else None
        self.numbers = "numbers" in only
        if "names" in only and not self.names:
            say("this Mac has no list of names, so names that are in no meeting are not looked for (README.md)")
        if "meetings" in only and not self.meetings:
            say("kikitori keeps no meetings on this Mac, so what was said in them is not looked for")

    def look(self, texts):
        """Reads the meetings once for many (text, old) at a time. Every text comes here before it goes to `text`."""
        if self.meetings:
            self.meetings.look(Text(added(text, old)) for text, old in texts)

    def text(self, text, old=frozenset()):
        """(line, kind) of what `text` holds in lines that are not in `old`."""
        found = set()
        if self.names:
            found |= {(line, "a name of the list") for line in self.names.lines(text)}
        if self.meetings:
            found |= set(self.meetings.find(Text(added(text, old))))
        if self.numbers:
            lines = text.split("\n")
            found |= {(line, "a number measured in a meeting") for line in numbers.lines(text) if lines[line - 1] not in old}
        return sorted(found)

    def texts(self, items):
        """`items` are (where, text)."""
        self.look((text, frozenset()) for _, text in items)
        for where, text in items:
            yield from (f"{where}:{line}: {kind}" for line, kind in self.text(text))

    def versions(self, versions):
        """New versions of files. `versions` are (where, path, contents, contents of the versions before)."""
        # None instead of a text for what is not one.
        texts = [None if repo.is_binary(data) else data.decode("utf-8") for _, _, data, _ in versions]
        olds = [{line for parent in parents for line in parent.decode("utf-8", "replace").split("\n")} for _, _, _, parents in versions]
        self.look([(path, frozenset()) for _, path, _, _ in versions] + [(text, old) for text, old in zip(texts, olds) if text])
        for (where, path, data, _), text, old in zip(versions, texts, olds):
            in_path = self.text(path)
            shown = where + ("(a file whose path holds something)" if in_path else path)
            yield from (f"{shown}: {kind}" for _, kind in in_path)
            problem = self.files and self.files.problem(path, data)
            if problem:
                yield f"{shown}: {problem}"
            yield from (f"{shown}:{line}: {kind}" for line, kind in (self.text(text, old) if text else []))


def added(text, old):
    """`text` with nothing in the lines that were there before."""
    return "\n".join("" if line in old else line for line in text.split("\n")) if old else text


def in_changes(checks, changes):
    # Once per version of a file, at the commit that brought it.
    changes = {(change.id, change.path): change for change in reversed(list(changes))}.values()
    contents = repo.blobs(id for change in changes for id in (change.id, *change.parents))
    yield from checks.versions([(f"commit {c.commit[:10]} " if c.commit else "", c.path, contents[c.id], [contents[p] for p in c.parents if p in contents]) for c in changes])


def in_commits(checks, revisions):
    commits = repo.commits(revisions)
    yield from checks.texts([(f"commit {id[:10]} message", message) for id, message in commits])
    yield from in_changes(checks, repo.changes([id for id, _ in commits]))


def in_push(checks, remote, updates):
    """`updates` are the lines that git gives to the pre-push hook."""
    for update in updates:
        _, local, ref, there = update.split()
        if local == repo.NONE:
            continue
        yield from checks.texts([("the name of the branch or the tag", ref.split("/", 2)[-1])])
        while repo.git("cat-file", "-t", local).strip() == b"tag":
            head, _, message = repo.git("cat-file", "tag", local).decode("utf-8", "replace").partition("\n\n")
            yield from checks.texts([("the message of the tag", message)])
            local = head.split("\n")[0].split()[1]
        if repo.git("cat-file", "-t", local).strip() != b"commit":
            raise repo.Stop("only commits and tags can be looked at")
        # What the remote has already is public.
        known = subprocess.run(["git", "cat-file", "-e", there + "^{commit}"], capture_output=True).returncode == 0
        yield from in_commits(checks, [local, "--not", *([there] if known else []), f"--remotes={remote}"])


def in_post(only, call):
    problems, texts = posts.in_call(call)
    yield from problems
    if texts:
        checks = Checks(only)
        yield from checks.texts([(where, text) for where, text, path in texts if not path])
        files_of_post = []
        for where, _, path in texts:
            if path:
                with open(path, "rb") as f:
                    files_of_post.append((f"{where}, ", os.path.basename(path), f.read(), []))
        yield from checks.versions(files_of_post)


def in_hooks(install):
    if subprocess.run(["git", "-C", HERE, "rev-parse"], capture_output=True).returncode:
        return  # Not a clone, so nothing is pushed from here.
    if install and posts.hooks_path(HERE) is None:
        repo.git("config", "--local", "core.hooksPath", posts.HOOKS, folder=HERE)
        say(f"set core.hooksPath to {posts.HOOKS} for this repository, so that git checks each commit and push")
    problem = posts.hooks_problem(HERE)
    if problem:
        yield f"{problem} (git config core.hooksPath {posts.HOOKS})"


def run(args):
    only = CHECKS
    if "--only" in args:
        at = args.index("--only")
        only, args = args[at + 1].split(","), args[:at] + args[at + 2:]
        if set(only) - set(CHECKS):
            raise repo.Stop("unknown check")
    command, rest = (args[0], args[1:]) if args else ("", [])
    if command == "staged" and not rest:
        return in_changes(Checks(only), repo.staged())
    if command == "message" and len(rest) == 1 or command == "text" and len(rest) <= 1:
        with open(rest[0] if rest else 0, encoding="utf-8", errors="replace") as f:
            return Checks(only).texts([(command, f.read())])
    if command == "push" and len(rest) == 2:
        return in_push(Checks(only), rest[0], sys.stdin.read().splitlines())
    if command == "history":
        return in_commits(Checks(only), rest or ["HEAD"])
    if command == "claude" and not rest:
        return in_post(only, json.load(sys.stdin))
    if command == "hooks" and rest in ([], ["--install"]):
        return in_hooks(bool(rest))
    raise repo.Stop("see the top of scripts/check-leaks.py for how to use it")


def main(args):
    claude = args[:1] == ["claude"]
    try:
        found = list(dict.fromkeys(run(args)))
    except repo.Stop as error:
        say(f"stopped, because {error}")
        return 2
    except Exception as error:  # Whatever went wrong, nothing may pass. The message of an error may hold what it read.
        say(f"stopped, because the check failed ({type(error).__name__})")
        return 2
    if not found:
        return 0
    # Claude Code shows the worker only the standard error, and only with the exit code 2.
    print("\n".join(found), file=sys.stderr if claude else sys.stdout)
    if claude:
        say("the command did not run. Do not go around this check: change the text or the command (docs/leak-checks.md)")
    elif args[0] != "hooks":
        say(f"{len(found)} places must not become public. Look at them there; what they hold is not printed. "
            "A commit that has it must be written again, not followed by another (docs/leak-checks.md)")
    return 2 if claude else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
