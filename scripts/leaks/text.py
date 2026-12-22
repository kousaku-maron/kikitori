"""One way to write each text, so that spaces, punctuation, width, and escapes make no difference."""
import re
import unicodedata
import urllib.parse


def _escaped(match):
    found = match[0]
    if found[0] == "%":
        return urllib.parse.unquote(found, errors="replace")
    if found[0] == "&":
        return chr(int(match["hex"], 16) if match["hex"] else int(match["dec"]))
    if found[1] != "u":
        return " "
    units = re.findall(r"[0-9a-fA-F]+", found)
    return b"".join(int(unit, 16).to_bytes(2 if len(unit) < 5 else 4, "big") for unit in units if len(unit) < 5).decode("utf-16-be", "replace") \
        + "".join(chr(int(unit, 16)) for unit in units if 4 < len(unit) < 7 and int(unit, 16) < 0x110000)


# JSON and Swift may write any character as \uXXXX or \u{XXXX}, a URL as %XX, and HTML as &#N;.
_ESCAPES = re.compile(r"(?:\\u\{?[0-9a-fA-F]{4,6}\}?)+|\\[nrt]|(?:%[0-9a-fA-F]{2})+|&#(?:x(?P<hex>[0-9a-fA-F]{1,5})|(?P<dec>[0-9]{1,6}));")


class Text:
    """`words` has one space for whatever is not a letter or a digit, and keeps the lines. `letters` has neither."""

    def __init__(self, text):
        text = _ESCAPES.sub(_escaped, text)
        text = unicodedata.normalize("NFKC", text).casefold()
        text = re.sub("[\u00ad\u200b-\u200f\u2060-\u2064\ufe00-\ufe0f\ufeff]", "", text)
        self.words = re.sub(r"(?:[^\w\n]|_)+", " ", text)
        self.letters = re.sub(r"[ \n]", "", self.words)

    def line_of_word(self, at):
        return self.words.count("\n", 0, at) + 1

    def line_of_letter(self, at):
        """The line of the letter number `at`."""
        for i, line in enumerate(self.words.split("\n"), 1):
            at -= len(line) - line.count(" ")
            if at < 0:
                return i
        return i


def weight(letters):
    """How much `letters` says. A Latin letter or a digit says about half of what a Japanese one does."""
    return sum(0.5 if c.isascii() else 1 for c in letters)
