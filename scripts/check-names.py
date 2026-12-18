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
import bisect
import os
import re
import subprocess
import sys
import unicodedata

LOCAL_LIST = os.path.expanduser("~/.config/kikitori/denylist")


def stop(message):
    print(f"check-names: {message}", file=sys.stderr)
    sys.exit(2)


def normal(text):
    """One way to write each character. Lines stay lines."""
    # JSON may write any character as \\uXXXX.
    text = re.sub(r"(?:\\u[0-9a-fA-F]{4})+", lambda m: bytes.fromhex(m[0].replace("\\u", "")).decode("utf-16-be", "replace"), text)
    text = unicodedata.normalize("NFKC", text).casefold()
    return "".join(c for c in text if unicodedata.category(c) != "Cf")


def pattern(entry):
    """The regular expression for one line of the list, or None when it is too short to mean anything."""
    letters = re.sub(r"\s", "", normal(entry))
    if len(letters) < 2:
        return None
    body = r"\s*".join(map(re.escape, letters))
    # A short word of Latin letters also sits inside other words.
    if letters.isascii() and len(letters) < 6:
        body = rf"(?<![a-z0-9]){body}(?![a-z0-9])"
    return body


class Names:
    def __init__(self, text):
        entries = [line.strip() for line in text.splitlines() if line.strip() and not line.strip().startswith("#")]
        patterns = [p for p in map(pattern, entries) if p]
        if not patterns:
            stop("the list is empty")
        if len(patterns) < len(entries):
            stop(f"{len(entries) - len(patterns)} lines of the list have fewer than 2 characters")
        self.found = [re.compile(p) for p in patterns]

    def lines(self, data):
        """The line numbers in `data` (bytes or text) that hold a name."""
        text = normal(data if isinstance(data, str) else data.decode("utf-8", "replace"))
        hits = [m.start() for p in self.found for m in p.finditer(text)]
        if not hits:
            return []
        breaks = [i for i, c in enumerate(text) if c == "\n"]
        return sorted({bisect.bisect_left(breaks, hit) + 1 for hit in hits})

    def places(self, path, data, where=""):
        """Where `path` and its contents hold a name. A path that holds one is not printed."""
        shown = path
        if self.lines(path):
            shown = "(a file whose path holds a name)"
            yield where + shown
        for line in self.lines(data):
            yield f"{where}{shown}:{line}"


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


def git(*args, data=None):
    run = subprocess.run(["git", *args], input=data, capture_output=True)
    if run.returncode:
        stop(f"git {args[0]} failed")
    return run.stdout


def split(data):
    return [part for part in data.decode("utf-8", "surrogateescape").split("\0") if part]


def blobs(ids):
    """The contents of git objects, by id."""
    out, at, found = git("cat-file", "--batch", data="\n".join(ids).encode()), 0, {}
    while at < len(out):
        end = out.index(b"\n", at)
        head = out[at:end].split()
        if len(head) != 3:
            stop("a file of a commit is missing; is this a shallow clone?")
        size = int(head[2])
        found[head[0].decode()] = out[end + 1:end + 1 + size]
        at = end + 1 + size + 1
    return found


def in_files(names, paths):
    if not paths:
        top = git("rev-parse", "--show-toplevel").decode().strip()
        paths = [os.path.join(top, p) for p in split(git("-C", top, "ls-files", "-z"))]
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


def changed(*args):
    """(id, path) of each file that a raw diff adds or changes."""
    parts = split(git(*args, "-r", "--raw", "-z", "--no-renames", "--no-abbrev", "--diff-filter=d"))
    for info, path in zip(parts[::2], parts[1::2]):
        fields = info.split()
        if fields[1] != "160000":  # a submodule has no contents here
            yield fields[3], path


def in_staged(names):
    base = "HEAD" if subprocess.run(["git", "rev-parse", "-q", "--verify", "HEAD"], capture_output=True).returncode == 0 \
        else git("hash-object", "-t", "tree", "/dev/null").decode().strip()
    files = list(changed("diff-index", "--cached", base))
    contents = blobs({id for id, _ in files}) if files else {}
    for id, path in files:
        yield from names.places(path, contents[id])


def in_history(names, revisions):
    files = {}
    for commit in git("rev-list", "--reverse", *(revisions or ["HEAD"])).decode().split():
        where = f"commit {commit[:10]} "
        for line in names.lines(git("show", "-s", "--format=%B", commit)):
            yield f"{where}message:{line}"
        # Once per version of a file, at the commit that brought it.
        for id, path in changed("diff-tree", "--root", "-m", "--no-commit-id", commit):
            files.setdefault((id, path), where)
    contents = blobs({id for id, _ in files}) if files else {}
    for (id, path), where in files.items():
        yield from names.places(path, contents[id], where)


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
        found = in_staged(names)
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
    main(sys.argv[1:])
