#!/usr/bin/env python3
"""Looks for the names and addresses that must never reach this public repository.

  scripts/check-names.py files [PATH...]   files, or folders with everything in them (default: every tracked file)
  scripts/check-names.py staged            what the next commit would add
  scripts/check-names.py message FILE      the message of the next commit
  scripts/check-names.py history [REV...]  every file and message of these commits (default: HEAD)

The list has one name or address per line; "#" starts a comment. It is read from $PII_DENYLIST (the
secret in GitHub Actions), or else from ~/.config/kikitori/denylist, and is never in the repository.
Letter case, full or half width, and white space between the characters make no difference.

It prints where something was found, never what. Exits 1 when it found something, and 2 when it
could not look. With --if-listed, having no list is not a problem.
"""
import os
import sys

sys.dont_write_bytecode = True

from leaks import repo  # noqa: E402
from leaks.names import Names  # noqa: E402

LOCAL_LIST = os.path.expanduser("~/.config/kikitori/denylist")


def stop(message):
    print(f"check-names: {message}", file=sys.stderr)
    sys.exit(2)


def read_list(optional):
    text = os.environ.get("PII_DENYLIST", "")
    if text.strip():
        return Names(text)
    path = os.environ.get("KIKITORI_DENYLIST", LOCAL_LIST)
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            return Names(f.read())
    if optional:
        print("check-names: skipped, because this machine has no list of names (README.md says where it goes)", file=sys.stderr)
        sys.exit(0)
    stop("no list of names: neither $PII_DENYLIST nor ~/.config/kikitori/denylist")


def in_files(names, paths):
    if not paths:
        top = repo.top()
        paths = [os.path.join(top, p) for p in repo.split(repo.git("ls-files", "-z", folder=top))]
    files = []
    for path in paths:
        if os.path.isdir(path):
            files += [os.path.join(folder, f) for folder, _, inside in os.walk(path) for f in inside]
        elif os.path.islink(path) or os.path.exists(path):
            files.append(path)
        else:
            stop("a file to look at does not exist")
    for path in sorted(files):
        if os.path.islink(path):
            data = os.readlink(path).encode()
        else:
            with open(path, "rb") as f:
                data = f.read()
        yield from names.places(os.path.relpath(path), data)


def in_changes(names, changes):
    # Once per version of a file, at the commit that brought it.
    files = {}
    for change in changes:
        files.setdefault((change.id, change.path), f"commit {change.commit[:10]} " if change.commit else "")
    contents = repo.blobs(id for id, _ in files)
    for (id, path), where in files.items():
        yield from names.places(path, contents[id], where)


def in_history(names, revisions):
    commits = repo.commits(revisions or ["HEAD"])
    for commit, message in commits:
        for line in names.lines(message):
            yield f"commit {commit[:10]} message:{line}"
    yield from in_changes(names, repo.changes([commit for commit, _ in commits]))


def main(args):
    optional = "--if-listed" in args
    args = [a for a in args if a != "--if-listed"]
    command, rest = (args[0], args[1:]) if args else ("", [])
    if command not in ("files", "staged", "message", "history") or (command == "staged" and rest) or (command == "message" and len(rest) != 1):
        stop("usage: check-names.py files [PATH...] | staged | message FILE | history [REV...]  [--if-listed]")
    names = read_list(optional)
    if command == "files":
        found = in_files(names, rest)
    elif command == "staged":
        found = in_changes(names, repo.staged())
    elif command == "message":
        with open(rest[0], "rb") as f:
            found = [f"message:{line}" for line in names.lines(f.read())]
    else:
        found = in_history(names, rest)
    count = 0
    for place in found:
        count += 1
        print(place)
    if count:
        print(f"check-names: {count} places hold a name or an address of the list. Look at them there; they are not printed here.", file=sys.stderr)
        sys.exit(1)
    print(f"check-names: nothing found ({command})")


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except repo.Stop as error:
        stop(error)
