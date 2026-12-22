"""What a worker of Claude Code is about to run, before it runs: posts to GitHub, and ways around the hooks."""
import os
import re
import subprocess

from leaks import repo
from leaks.shell import Shell, Unreadable, Word

HOOKS = ".githooks"
# These change nothing that others can read. Every other command of gh counts as a post.
READS = {
    "pr": {"list", "view", "diff", "checks", "status", "checkout", "ready", "update-branch", "lock", "unlock"},
    "issue": {"list", "view", "status", "lock", "unlock", "pin", "unpin", "delete", "develop"},
    "run": None, "auth": None, "search": None, "browse": None, "secret": None, "variable": {"list", "get"}, "cache": None, "status": None, "help": None,
    "extension": None, "completion": None, "config": None, "attestation": None, "ruleset": None, "ssh-key": None, "gpg-key": None, "org": None,
    "release": {"list", "view", "download", "delete", "delete-asset", "verify", "verify-asset"}, "workflow": {"list", "view", "enable", "disable"},
    "repo": {"list", "view", "clone", "sync", "set-default", "deploy-key"}, "label": {"list", "clone", "delete"}, "gist": {"list", "view", "clone", "delete"},
    "project": {"list", "view", "field-list", "item-list"},
}
# Flags with a text that people will read, and flags with a file that holds one.
TEXTS = {"-t", "--title", "-b", "--body", "-n", "--notes", "--subject", "-c", "--comment", "-d", "--description", "--desc", "-f", "--raw-field", "--field", "-m", "--message", "--homepage", "--name"}
FILES = {"-F", "--body-file", "--notes-file", "--input", "--template"}
# Settings of git that switch the hooks off, and lists that the checks of names read.
SWITCHES = re.compile(r"GIT_CONFIG_(?:COUNT|KEY_\d+|VALUE_\d+|PARAMETERS)|PII_DENYLIST|KIKITORI_DENYLIST")
HOOKS_PATH = "core.hookspath"
SEE = "the check cannot see {}. Write the text to a file in one command, and post it with --body-file in the next one"


def hooks_path(folder):
    """core.hooksPath as git sees it in `folder`, or None."""
    return subprocess.run(["git", "-C", folder, "config", "core.hooksPath"], capture_output=True, text=True).stdout.strip() or None


def hooks_problem(folder):
    """Why git would not run the hooks of this repository in `folder`, or None."""
    top, path = repo.git("rev-parse", "--show-toplevel", folder=folder).decode().strip(), hooks_path(folder)
    if path is None or os.path.realpath(os.path.join(top, path)) != os.path.realpath(os.path.join(top, HOOKS)):
        return "git does not run the hooks of this repository here"
    if not os.access(os.path.join(top, HOOKS, "pre-push"), os.X_OK):
        return "this branch is older than the check before a push; merge origin/main"
    return None


def unwrap(command):
    """The words of the command that really runs, without `env`, `timeout`, and the like."""
    words, sets = list(command.words), dict(command.sets)
    while words:
        name = os.path.basename(words[0].text)
        if name in ("command", "builtin", "exec", "nohup", "sudo", "nice", "time", "xargs", "caffeinate"):
            words.pop(0)
            while words and words[0].text.startswith("-"):
                words.pop(0)
            if name == "xargs":
                more = Word()
                more.unknown = True
                words.append(more)
        elif name in ("timeout", "gtimeout"):
            words.pop(0)
            while words and words[0].text.startswith("-"):
                words.pop(0)
            words = words[1:]
        elif name == "env":
            words.pop(0)
            while words and (words[0].text.startswith("-") or re.match(r"[A-Za-z_]\w*=", words[0].text)):
                word = words.pop(0)
                if word.text in ("-u", "-C", "-S") and words:
                    words.pop(0)
                elif not word.text.startswith("-"):
                    sets[word.text.partition("=")[0]] = word
        else:
            break
    return words, sets


def has_flag(args, letter, takes_value):
    """Whether a group of short flags, such as -am, has `letter` before one that takes a value."""
    for arg in args:
        if arg == "--":
            return False
        if re.match(r"-[A-Za-z]", arg):
            for c in arg[1:]:
                if c == letter:
                    return True
                if c in takes_value:
                    break
    return False


def shared_folder(folder):
    """What all worktrees of a repository have in common."""
    return subprocess.run(["git", "-C", folder, "rev-parse", "--path-format=absolute", "--git-common-dir"], capture_output=True, text=True).stdout


def git_problems(words, folder):
    args = [w.text for w in words[1:]]
    while args and args[0].startswith("-"):
        flag = args.pop(0)
        value = args.pop(0) if flag in ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env") and args else ""
        if (value or flag).lower().replace("--config-env=", "").startswith(HOOKS_PATH):
            yield "this turns the hooks off (core.hooksPath)"
        if flag == "-C":
            folder = os.path.join(folder or "/", os.path.expanduser(value))
    command, args = (args[0], args[1:]) if args else ("", [])
    if command == "config":
        keys = [i for i, a in enumerate(args) if a.lower() == HOOKS_PATH]
        reads = {"--get", "--get-all", "--get-regexp", "get", "list", "--list", "-l"} & set(args)
        if keys and not reads:
            value = args[keys[0] + 1:keys[0] + 2]
            right = value == [HOOKS] and not {"--global", "--system", "--file", "-f"} & set(args)
            if (value or {"unset", "--unset", "--unset-all"} & set(args)) and not right:
                yield f"core.hooksPath may only be {HOOKS}, in the settings of this repository"
        elif {"--remove-section", "--rename-section", "remove-section", "rename-section"} & set(args) and "core" in args:
            yield "this turns the hooks off (core.hooksPath)"
        return
    # git takes any beginning of a long flag that is clear.
    before = args[:args.index("--")] if "--" in args else args
    if any(a.startswith("--no-ver") and "--no-verify".startswith(a) for a in before) or (command == "commit" and has_flag(before, "n", "mFCctuS")) or (command == "am" and has_flag(before, "n", "CpS")):
        yield "this skips the hooks (--no-verify)"
    if command in ("add", "stage") and (any(len(a) > 3 and "--force".startswith(a) for a in before) or has_flag(before, "f", "")):
        yield "this adds a file that .gitignore keeps out (git add -f)"
    if command in ("push", "commit") and folder and os.path.isdir(folder):
        inside = shared_folder(folder)
        if inside and inside == shared_folder(os.path.dirname(os.path.abspath(__file__))):
            problem = hooks_problem(folder)
            if problem:
                yield f"{problem} (git config core.hooksPath {HOOKS})"


def is_read(args):
    """Whether this command of gh changes nothing."""
    names = [a for a in args if not a.startswith("-")]
    if not names or {"--help", "-h", "--version"} & set(args):
        return True
    if names[0] == "api":
        method = next((a.partition("=")[2] or (args[i + 1:] or [""])[0] for i, a in enumerate(args) if re.match(r"(-X|--method)(=|$)", a)), None) \
            or next((a[2:] for a in args if re.match(r"-X\w", a)), None)
        fields = any(re.match(r"(-f|-F|--field|--raw-field|--input)", a) for a in args)
        if "graphql" in names:
            return not re.search(r"\bmutation\b", " ".join(args)) and "--input" not in " ".join(args) and "=@" not in " ".join(args)
        return (method or ("POST" if fields else "GET")).upper() in ("GET", "HEAD")
    reads = READS.get(names[0], set())
    return reads is None or (len(names) > 1 and names[1] in reads) or len(names) == 1


def gh_texts(shell, command, words, source):
    """(where, text) of what a post would show. A path for a file that is added to it."""
    args = words[1:]
    names = [a.text for a in args if not a.text.startswith("-")]
    api, files = names[:1] == ["api"], names[:2] in (["gist", "create"], ["release", "create"], ["release", "upload"], ["gist", "edit"])
    i = 0
    while i < len(args):
        word, i = args[i], i + 1
        flag, sign, value = word.text.partition("=") if word.text.startswith("--") else (word.text, "", "")
        if re.match(r"-[a-zA-Z].", flag) and not flag.startswith("--"):
            flag, sign, value = flag[:2], "=", flag[2:].lstrip("=")
        if flag not in TEXTS | FILES or (names[:2] == ["pr", "review"] and flag in ("-c", "--comment")):
            if files and not word.text.startswith("-") and not word.unknown and os.path.isfile(shell.path(command.folder, word.text)):
                yield "a file of the post", None, shell.path(command.folder, word.text)
            continue
        unknown = word.unknown
        if not sign:
            if i >= len(args):
                continue
            value, unknown, i = args[i].text, args[i].unknown, i + 1
        if unknown:
            raise Unreadable(f"what {flag} holds")
        if api and flag in ("-F", "--field"):
            value = value.partition("=")[2]
            if not value.startswith("@"):
                continue
            value = value[1:]
        elif flag not in FILES:
            if value not in source:  # The command itself is looked at as a whole.
                yield f"the text of {flag}", value, None
            continue
        text = command.stdin if value == "-" else shell.read(command, value)
        if not isinstance(text, str):
            raise Unreadable(f"what {flag} reads")
        yield f"the file of {flag}", text, None


def in_command(source, folder):
    """(problems, texts to look at) of a command of the shell."""
    # Most commands have nothing to do with git.
    if not re.search(r"\b(?:git|gh|curl|wget|DENYLIST|GIT_CONFIG)|PII_|KIKITORI_|hooks", source):
        return [], []
    problems, texts, posting = [], [], False
    sources = [(source, folder)]
    while sources:
        source_now, folder_now = sources.pop()
        try:
            shell = Shell(source_now, folder_now)
        except (Unreadable, RecursionError) as error:
            if re.search(r"\bgh\b|\bgit\b[^\n]*(?:push|commit|add|config)|hooksPath|DENYLIST", source_now):
                problems.append(f"the check cannot read this command ({error}); write it in a simpler way")
            continue
        for command in shell.commands:
            words, sets = unwrap(command)
            exported = {w.text.partition("=")[0] for w in words[1:]} if words and words[0].text in ("export", "declare", "typeset", "readonly", "unset") else set()
            if any(SWITCHES.fullmatch(name) for name in {*sets, *exported}):
                problems.append("this changes what the checks look for (a variable of the environment)")
            if not words:
                continue
            name = os.path.basename(words[0].text)
            if name in ("sh", "bash", "zsh", "dash", "eval"):
                script = words[1:] if name == "eval" else [w for k, w in enumerate(words) if k > 1 and re.fullmatch(r"-[a-z]*c[a-z]*", words[k - 1].text)]
                sources += [(" ".join(w.text for w in script), command.folder)] if script else []
            elif name == "git":
                problems += git_problems(words, command.folder)
            elif name == "gh" and not is_read([w.text for w in words[1:]]):
                posting = True
                try:
                    texts += gh_texts(shell, command, words, source)
                except Unreadable as error:
                    problems.append(SEE.format(error))
            elif name in ("curl", "wget", "http", "https", "xh"):
                line = " ".join(w.text for w in words)
                if re.search(r"(?:api|uploads)\.github\.com", line) and re.search(r" (?:-X ?(?!GET)[A-Z]|--request|-d|--data|-F|--form|--json|-T|--upload|--post|--method)|\b(?:POST|PATCH|PUT)\b", line):
                    problems.append("post to GitHub with gh, whose text the check can read")
    if posting:
        texts.append(("the command", source, None))
    return problems, texts


def strings(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, (list, dict)):
        for part in value.values() if isinstance(value, dict) else value:
            yield from strings(part)


def in_call(call):
    """(problems, texts to look at) of the input that Claude Code gives a PreToolUse hook."""
    tool, given = call["tool_name"], call["tool_input"]
    if tool.startswith("mcp__"):
        if re.search(r"__(?:push_files|create_or_update_file)$", tool):
            return ["this writes files to GitHub past the hooks; use git push"], []
        return [], [("the post", "\n\n".join(strings(given)), None)]
    return in_command(given.get("command", ""), call.get("cwd") or os.getcwd())
