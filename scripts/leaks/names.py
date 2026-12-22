"""The names and addresses of the list that is outside the repository."""
import bisect
import re
import unicodedata

from leaks.repo import Stop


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
            raise Stop("the list of names is empty")
        if len(patterns) < len(entries):
            raise Stop(f"{len(entries) - len(patterns)} lines of the list have fewer than 2 characters")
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
