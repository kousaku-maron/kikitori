"""What git has or would send, and how a check says where it found something."""
import collections
import os
import pwd
import re
import subprocess
import sys

# `parents` are the ids of the versions that the commit started from.
Change = collections.namedtuple("Change", "commit path id parents")
NONE = "0" * 40


class Stop(Exception):
    """The check could not look, so nothing may pass."""


def home():
    """Not $HOME, which anybody could point somewhere else."""
    return pwd.getpwuid(os.getuid()).pw_dir


def git(*args, data=None, folder=None):
    # A replaced object would hide what is really sent.
    env = dict(os.environ, GIT_NO_REPLACE_OBJECTS="1")
    run = subprocess.run(["git", *(["-C", folder] if folder else []), *args], input=data, capture_output=True, env=env)
    if run.returncode:
        raise Stop(f"git {args[0]} failed")
    return run.stdout


def split(data):
    return [part for part in data.decode("utf-8", "surrogateescape").split("\0") if part]


def blobs(ids):
    """The contents of git objects, by id."""
    ids = set(ids) - {NONE}
    if not ids:
        return {}
    out, at, found = git("cat-file", "--batch", data="\n".join(ids).encode()), 0, {}
    while at < len(out):
        end = out.index(b"\n", at)
        head = out[at:end].split()
        if len(head) != 3:
            raise Stop("a file of a commit is missing; is this a shallow clone?")
        size = int(head[2])
        found[head[0].decode()] = out[end + 1:end + 1 + size]
        at = end + 1 + size + 1
    return found


def commits(revisions):
    """(id, message) of each commit, the oldest first. The arguments are those of `git rev-list`."""
    parts = git("log", "--reverse", "-z", "--no-show-signature", "--encoding=UTF-8", "--format=%H%n%B", *revisions, "--").decode("utf-8", "replace").split("\0")
    return [tuple(part.split("\n", 1)) for part in parts if part]


def changes(ids):
    """What each commit adds or changes. Of a merge, only what is in none of its parents."""
    if not ids:
        return
    parts = split(git("diff-tree", "--stdin", "--root", "-r", "-c", "--raw", "-z", "--no-renames", "--no-abbrev", data="\n".join(ids).encode() + b"\n"))
    commit, at = None, 0
    while at < len(parts):
        if not parts[at].startswith(":"):
            commit, at = parts[at].strip(), at + 1
            continue
        fields, path = parts[at].split(), parts[at + 1]
        count = len(parts[at]) - len(parts[at].lstrip(":"))
        at += 2
        mode, objects = fields[count], fields[count + 1:-1]
        # Not a removed file, nor a submodule, which has no contents here.
        if mode not in ("000000", "160000"):
            yield Change(commit, path, objects[-1], tuple(objects[:-1]))


def staged():
    """What the next commit would add or change."""
    base = "HEAD" if subprocess.run(["git", "rev-parse", "-q", "--verify", "HEAD"], capture_output=True).returncode == 0 \
        else git("hash-object", "-t", "tree", "/dev/null").decode().strip()
    parts = split(git("diff-index", "--cached", "-r", "--raw", "-z", "--no-renames", "--no-abbrev", "--diff-filter=d", base))
    for info, path in zip(parts[::2], parts[1::2]):
        fields = info.split()
        if fields[1] != "160000":
            yield Change("", path, fields[3], (fields[2],))


def published(path):
    """A file of origin/main, or None. What is there is public already."""
    run = subprocess.run(["git", "show", f"refs/remotes/origin/main:{path}"], capture_output=True)
    return run.stdout if run.returncode == 0 else None


def published_texts():
    if published("") is None:
        return
    rows = split(git("ls-tree", "-r", "-z", "--full-tree", "refs/remotes/origin/main"))
    for data in blobs(row.split()[2] for row in rows if row.split()[1] == "blob").values():
        if not is_binary(data):
            yield data.decode()


def top():
    return git("rev-parse", "--show-toplevel").decode().strip()


def is_binary(data):
    """Whether no check of texts could read it."""
    if b"\0" in data:
        return True
    try:
        data.decode("utf-8")
    except UnicodeDecodeError:
        return True
    return False
