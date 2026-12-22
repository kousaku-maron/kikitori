"""Reads a shell command well enough to say what git and gh would get. It runs nothing."""
import os
import re


class Unreadable(Exception):
    pass


class Word:
    """`unknown` when a part of it is known only when it runs."""

    def __init__(self):
        self.text, self.unknown, self.quoted = "", False, False


class Command:
    def __init__(self, folder):
        self.words, self.sets, self.writes = [], {}, []
        # What it reads: a text, None for nothing, or False for something only a run could tell.
        self.stdin, self.folder = None, folder

    @property
    def name(self):
        return os.path.basename(self.words[0].text) if self.words else ""

    def output(self, read):
        """What it prints, or False."""
        if self.name in ("cat", "") and not any(w.unknown or w.text.startswith("-") for w in self.words):
            files = [read(self, w.text) for w in self.words[1:]] or [self.stdin]
            return "\n".join(files) if all(isinstance(text, str) for text in files) else False
        if self.name in ("echo", "printf") and not any(w.unknown for w in self.words):
            return " ".join(w.text for w in self.words[1:])
        return False


KEYWORDS = {"if", "then", "else", "elif", "do", "while", "until", "!", "{", "}", "time"}
# From the environment of the hook. The shell of the command has the same ones.
KNOWN = ("HOME", "TMPDIR", "PWD", "CLAUDE_PROJECT_DIR")


class Shell:
    """`commands` has every simple command, with those inside $(...), `...`, and `sh -c`."""

    def __init__(self, source, folder):
        self.commands, self.folder, self.known = [], folder, {k: os.environ[k] for k in KNOWN if k in os.environ}
        self.written, self.jumps = {}, {}
        self._list(source, 0, None)

    def path(self, folder, path):
        path = os.path.expanduser(path)
        if not os.path.isabs(path) and folder is None:
            raise Unreadable("a file in a folder that only a run could tell")
        return os.path.normpath(os.path.join(folder or "/", path))

    def read(self, command, path):
        """The text of a file as it would be when the command runs, or False."""
        path = self.path(command.folder, path)
        if path in self.written:
            return self.written[path]
        try:
            with open(path, encoding="utf-8") as f:
                return f.read()
        except (OSError, UnicodeDecodeError):
            raise Unreadable("a file that is not there yet or is not a text") from None

    def _list(self, s, i, close):
        """Reads commands up to `close`, and returns where it is and what the last one prints."""
        command, last = Command(self.folder), None

        def end(pipe=False):
            nonlocal command, last
            done, command = command, Command(self.folder)
            if done.words or done.sets or done.stdin is not None:
                self._done(done)
                last = done
                command.folder = self.folder
                if pipe:
                    command.stdin = self._output(done)

        while i < len(s):
            c = s[i]
            if close and c == close:
                break
            if c in " \t":
                i += 1
            elif s.startswith("\\\n", i):
                i += 2
            elif c == "#":
                end_of_line = s.find("\n", i)
                i = len(s) if end_of_line < 0 else end_of_line
            elif c == "\n":
                # Past the here-documents that began on this line.
                i = self.jumps.get((id(s), i), i + 1)
                end()
            elif s.startswith("<<<", i):
                word, i = self._word(s, self._skip(s, i + 3))
                command.stdin = False if word.unknown else word.text
            elif s.startswith("<<", i):
                dash = s.startswith("<<-", i)
                word, i = self._word(s, self._skip(s, i + 2 + dash))
                command.stdin = self._here(s, i, word, dash)
            elif re.match(r"\d*[<>]|&>", s[i:]) and s[i] != "&" or s.startswith("&>", i):
                mark = re.match(r"\d*(&>>|&>|<&|>&|>>|>\||<>|<|>)", s[i:])
                i = self._skip(s, i + mark.end())
                if s.startswith("(", i):
                    i, _ = self._list(s, i + 1, ")")
                    i += 1
                    # A file whose text only a run could tell.
                    word = Word()
                    word.unknown = True
                    command.words.append(word)
                    continue
                word, i = self._word(s, i)
                if mark[1] == "<":
                    command.stdin = False if word.unknown else self._maybe(command, word.text)
                elif mark[1] not in ("<&", ">&"):
                    command.writes.append((word, mark[1] == ">>"))
            elif c in ";&|()":
                pipe = c == "|" and not s.startswith("||", i)
                if c == "(":
                    end()
                    i, _ = self._list(s, i + 1, ")")
                    i += 1
                    continue
                end(pipe)
                i += 2 if s[i:i + 2] in ("&&", "||", ";;", "|&") else 1
            else:
                word, i = self._word(s, i)
                name = re.match(r"([A-Za-z_]\w*)\+?=", word.text)
                if not command.words and name:
                    word.text = word.text[name.end():]
                    command.sets[name[1]] = word
                elif not (not command.words and word.text in KEYWORDS and not word.quoted):
                    command.words.append(word)
        if close and i >= len(s):
            raise Unreadable("a bracket without an end")
        end()
        return i, last

    def _here(self, s, i, mark, dash):
        """The body of a here-document, which starts on the next line."""
        line_end = s.find("\n", i)
        at = self.jumps.get((id(s), line_end), line_end + 1) if line_end >= 0 else len(s)
        lines = []
        while True:
            if at >= len(s):
                raise Unreadable("a here-document without an end")
            stop = s.find("\n", at)
            stop = len(s) if stop < 0 else stop
            line, at = s[at:stop], stop + 1
            if (line.lstrip("\t") if dash else line) == mark.text:
                break
            lines.append(line)
        self.jumps[(id(s), line_end)] = at
        body = "\n".join(lines)
        return body if mark.quoted or not re.search(r"[$`]", body) else False

    def _skip(self, s, i):
        while i < len(s) and s[i] in " \t":
            i += 1
        return i

    def _maybe(self, command, path):
        try:
            return self.read(command, path)
        except Unreadable:
            return False

    def _output(self, command):
        try:
            return command.output(self.read)
        except Unreadable:
            return False

    def _done(self, command):
        self.commands.append(command)
        if not command.words:
            for name, word in command.sets.items():
                self.known[name] = None if word.unknown else word.text
        names = {"export", "declare", "local", "readonly", "typeset"}
        if command.name in names:
            for word in command.words[1:]:
                name, sign, value = word.text.partition("=")
                if sign:
                    self.known[name] = None if word.unknown else value
        for word, more in command.writes:
            if not word.unknown and self.folder is not None or os.path.isabs(word.text):
                path = self.path(self.folder, word.text)
                text = self._output(command)
                before = self.written.get(path, "") if more else ""
                self.written[path] = False if text is False or before is False or (more and path not in self.written) else before + text
        if command.name == "cd":
            to = command.words[1] if len(command.words) == 2 else None
            self.folder = None if to is None or to.unknown or to.text == "-" else self.path(self.folder, to.text) if self.folder or os.path.isabs(to.text) else None
        elif command.name in ("tee", "cp", "mv", "sed", "perl", "install"):
            for word in command.words[1:] if command.name in ("tee", "sed", "perl") else command.words[-1:]:
                if not word.unknown and not word.text.startswith("-") and (self.folder or os.path.isabs(word.text)):
                    self.written[self.path(self.folder, word.text)] = False

    def _dollar(self, s, i, word):
        """What starts with a $ at `i`."""
        if s.startswith("$((", i):
            end = s.find("))", i)
            if end < 0:
                raise Unreadable("a bracket without an end")
            word.unknown = True
            return end + 2
        if s.startswith("$(", i):
            folder = self.folder
            end, last = self._list(s, i + 2, ")")
            self.folder = folder
            text = False if last is None else last.stdin if not last.words else self._output(last)
            # More than one command may print, so only a single one is known.
            single = last is not None and self.commands[-1] is last and not re.search(r"[;&|]", re.sub(r"(?s)<<.*", "", s[i + 2:end]))
            if single and isinstance(text, str):
                word.text += text
            else:
                word.unknown = True
            return end + 1
        name = re.match(r"\$(?:\{([A-Za-z_]\w*)\}|([A-Za-z_]\w*))", s[i:])
        if name:
            value = self.known.get(name[1] or name[2])
            if value is None:
                word.unknown = True
            word.text += value or ""
            return i + name.end()
        if s.startswith("${", i):
            end = s.find("}", i)
            if end < 0:
                raise Unreadable("a bracket without an end")
            word.unknown = True
            return end + 1
        if re.match(r"\$[\d@*#?$!-]", s[i:]):
            word.unknown = True
            return i + 2
        word.text += "$"
        return i + 1

    def _tick(self, s, i, word):
        end = re.compile(r"(?:[^`\\]|\\.)*`", re.S).match(s, i + 1)
        if not end:
            raise Unreadable("a ` without an end")
        self._list(re.sub(r"\\([`$\\])", r"\1", s[i + 1:end.end() - 1]), 0, None)
        word.unknown = True
        return end.end()

    def _word(self, s, i):
        word = Word()
        while i < len(s) and s[i] not in " \t\n;&|()<>":
            c = s[i]
            if c == "'":
                end = s.find("'", i + 1)
                if end < 0:
                    raise Unreadable("a quote without an end")
                word.text, word.quoted, i = word.text + s[i + 1:end], True, end + 1
            elif s.startswith("$'", i):
                end = re.compile(r"(?:[^'\\]|\\.)*'", re.S).match(s, i + 2)
                if not end:
                    raise Unreadable("a quote without an end")
                # The check reads escapes itself (text.py).
                word.text, word.quoted, i = word.text + re.sub(r"\\(['\"\\])", r"\1", s[i + 2:end.end() - 1]), True, end.end()
            elif c == '"' or s.startswith('$"', i):
                i, word.quoted = i + (1 if c == '"' else 2), True
                while True:
                    if i >= len(s):
                        raise Unreadable("a quote without an end")
                    if s[i] == '"':
                        break
                    if s[i] == "\\" and i + 1 < len(s) and s[i + 1] in '"$`\\\n':
                        word.text, i = word.text + ("" if s[i + 1] == "\n" else s[i + 1]), i + 2
                    elif s[i] == "$":
                        i = self._dollar(s, i, word)
                    elif s[i] == "`":
                        i = self._tick(s, i, word)
                    else:
                        word.text, i = word.text + s[i], i + 1
                i += 1
            elif c == "\\":
                word.text, i = word.text + ("" if s[i + 1:i + 2] == "\n" else s[i + 1:i + 2]), i + 2
            elif c == "$":
                i = self._dollar(s, i, word)
            elif c == "`":
                i = self._tick(s, i, word)
            else:
                word.text, i = word.text + c, i + 1
        return word, i
