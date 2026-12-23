"""The meetings on this Mac, read each time, and where a text repeats one of them.

What this reads never leaves the process: findings say where and what kind, and nothing else.
"""
import datetime
import json
import os
import re

from leaks import repo
from leaks.text import Text, weight

# Packages/MeetingCore/Sources/MeetingCore/AppEdition.swift
EDITIONS = ("Library/Application Support/kikitori", "Library/Application Support/kikitori-dev")
ALLOWED_TEXTS = "Packages/MeetingSpeakers/Scenes/allowed-texts.txt"

# So many letters in a row are a quote (docs/leak-checks.md says how this was chosen).
QUOTE = 12
# Only every STEP-th place of a meeting is looked at. Any QUOTE letters contain one of those with SAMPLE letters after it.
STEP = 4
SAMPLE = QUOTE - STEP + 1

# Everybody says these, so they are not a part of any quote.
STOCK = re.compile("(?:どうも)?ありがとうござい(?:ます|ました)|(?:どうぞ|今後とも)?(?:よろしく|宜しく)?お願い(?:いた|致)?し(?:ます|ました)|お疲れ(?:様|さま)(?:です|でした)?"
                   "|(?:おはよう|おめでとう)ございます|(?:申し訳|すみません|すいません)(?:ありません|ございません|でした)?|(?:分か|わか|かしこま)りました|了解(?:です|しました)|承知(?:です|しました|いたしました)")

HONORIFIC = "(?:さん|さま|様|氏|君|くん|ちゃん|先生)"
SCRIPTS = ("[a-z0-9\u00df-\u024f]", "[ァ-ヺー]", "[ぁ-ゖ]", "[々一-鿿]")


def script(letter):
    return next((s for s in SCRIPTS if re.match(s, letter)), "[^\\W\\d_]")


def spelled(letters):
    return "[ \n]*".join(map(re.escape, letters))


def alone(letters):
    """Not a part of a longer word of the same script."""
    return f"(?<!{script(letters[0])}){spelled(letters)}(?!{script(letters[-1])})"


class Entry:
    """A name, a title, or an id. `ordinary` ones do not count when origin/main has them already."""

    def __init__(self, kind, letters, pattern, ordinary):
        self.kind, self.letters, self.pattern, self.ordinary = kind, letters, pattern, ordinary


def title_entries(kind, title):
    letters = Text(title).letters
    if len(letters) < 2 or letters.isdigit():
        return
    size = weight(letters)
    if size < 4:
        # 「朝会」 or a cell of a table, but not a word in a sentence.
        pattern = f"(?<![^ \n]){spelled(letters)}(?![^ \n])"
    else:
        pattern = alone(letters) if size < 6 else spelled(letters)
    yield Entry(kind, letters, pattern, True)


def name_entries(name):
    """The full name in either order, and each part of it."""
    parts = Text(name).words.split()
    if len(parts) == 1:
        # Without a space: another script begins the given name, or else a family name most likely has two letters.
        parts = re.findall("[々一-鿿]+|[ァ-ヺー]+|[ぁ-ゖ]+|[^々一-鿿ァ-ヺーぁ-ゖ]+", parts[0])
        if len(parts) == 1 and len(parts[0]) >= 4 and script(parts[0][0]) == SCRIPTS[3]:
            parts = [parts[0][:2], parts[0][2:]]
    for letters in {"".join(parts), "".join(reversed(parts))} if len(parts) > 1 else parts:
        if weight(letters) >= 3:
            yield Entry("the name of a person in a meeting", letters, alone(letters) if weight(letters) < 5 else spelled(letters), len(parts) == 1)
    for part in parts:
        kind = script(part[0])
        if part.isdigit() or (kind == SCRIPTS[0] and len(part) < 3):
            continue
        if (kind == SCRIPTS[3] and len(part) == 1) or (kind == SCRIPTS[2] and len(part) <= 3) or (kind == SCRIPTS[1] and len(part) == 1):
            pattern = f"(?<!{kind}){spelled(part)}[ \n]*{HONORIFIC}"
        elif kind == SCRIPTS[3]:
            pattern = spelled(part)
        else:
            pattern = alone(part)
        yield Entry("a part of the name of a person in a meeting", part, pattern, True)


def moment_entries(id):
    """The name of the folder, and the title that the app shows when the meeting has none."""
    try:
        start = datetime.datetime.strptime(id[:15], "%Y%m%d-%H%M%S")
    except ValueError:
        return
    day, time = start.strftime("%Y%m%d"), start.strftime("%H%M%S")
    yield Entry("the folder name of a meeting", day, rf"(?<!\d){spelled(day)}[ \nt]*{spelled(time)}(?!\d)", True)
    shown = f"{start.month}月{start.day}日{'月火水木金土日'[start.weekday()]}{start.hour}{start.minute:02}の会議"
    yield Entry("the date and time of a meeting", shown, spelled(shown), True)


def read_json(path, lines=False):
    """The value of a file, or None when there is no file. Anything else that goes wrong stops the check."""
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read()
    except FileNotFoundError:
        return None
    if not lines:
        return json.loads(text)
    found, rows = [], text.split("\n")
    for i, row in enumerate(rows):
        try:
            found += [json.loads(row)] if row.strip() else []
        except ValueError:
            # The app adds lines while it records, so the last one may be half written.
            if i != len(rows) - 1:
                raise
    return found


class Meetings:
    def __init__(self, folders):
        self.speech, self.quotes, entries = [], set(), {}
        # Each of these is one failure for the reader: a file that is there and cannot be understood.
        try:
            for folder in folders:
                for entry in self._read(folder):
                    entries.setdefault((entry.kind, entry.pattern), entry)
        except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
            raise repo.Stop(f"a meeting on this Mac cannot be read ({type(error).__name__})") from None
        published = repo.published(ALLOWED_TEXTS)
        known = [line for line in (published or b"").decode().splitlines() if not line.startswith("#")]
        self.made_up = {Text(line).letters for line in known}
        self.entries = [e for e in entries.values() if e.letters not in self.made_up and not re.fullmatch("participant[a-z]", e.letters)]
        self._main = None

    def _read(self, folder):
        shelves = read_json(os.path.join(folder, "folders.json"))
        for shelf in (shelves or {}).get("folders", []):
            yield from title_entries("the name of a folder of meetings", shelf["name"])
        root = os.path.join(folder, "meetings")
        for id in sorted(os.listdir(root)) if os.path.lexists(root) else []:
            meeting = os.path.join(root, id)
            if id.startswith(".") or not os.path.isdir(meeting):
                continue
            os.listdir(meeting)  # Fails when the folder may not be read; the files would only look missing.
            yield from moment_entries(id)
            state = read_json(os.path.join(meeting, "meeting.json")) or {}
            transcript = read_json(os.path.join(meeting, "transcript.json")) or {}
            # With those who said nothing.
            there = read_json(os.path.join(meeting, "participants.json")) or {}
            if state.get("version", 1) != 1 or transcript.get("version", 1) != 1 or there.get("version", 1) != 1:
                raise ValueError("a newer format")
            if state.get("title"):
                yield from title_entries("the title of a meeting", state["title"])
            # The stock phrases for silence, in transcripts of versions up to 0.7, were said by nobody.
            segments = [s for s in transcript.get("segments", []) if s.get("dropped") not in ("hallucination", "no_speech")]
            self.speech.append(STOCK.sub("\0", Text("\n".join(s["text"] for s in segments)).letters))
            cues = read_json(os.path.join(meeting, "speakers.jsonl"), lines=True) or []
            for name in {*there.get("names", []), *(line["name"] for line in [*segments, *cues] if line.get("name"))}:
                yield from name_entries(name)

    @classmethod
    def on_this_mac(cls):
        """None when no app keeps meetings here."""
        there = [folder for folder in (os.path.join(repo.home(), edition) for edition in EDITIONS) if os.path.lexists(folder)]
        return cls(there) if there else None

    def look(self, texts):
        """Goes through the meetings once for all of `texts`, whose quotes `find` then knows."""
        windows = set()
        for text in texts:
            windows.update(self._windows(text.letters))
        samples = {window[i:i + SAMPLE] for window in windows for i in range(STEP)}
        for speech in self.speech if windows else []:
            for at in range(0, len(speech) - SAMPLE + 1, STEP):
                if speech[at:at + SAMPLE] in samples:
                    self.quotes |= windows & {speech[start:start + QUOTE] for start in range(max(0, at - STEP + 1), at + 1)}
        self.quotes -= {text[i:i + QUOTE] for text in self.made_up for i in range(len(text) - QUOTE + 1)}

    def _windows(self, letters):
        """Every QUOTE letters in a row and where they begin, without the stock phrases."""
        places, letters = {}, STOCK.sub(lambda m: "\0" * len(m[0]), letters)
        for i in range(len(letters) - QUOTE + 1):
            window = letters[i:i + QUOTE]
            if "\0" not in window:
                places.setdefault(window, []).append(i)
        return places

    def find(self, text):
        """(line, kind) of everything in `text`, one of those of `look`, that a meeting on this Mac holds."""
        found, run = set(), []
        for at in [*sorted(i for window, places in self._windows(text.letters).items() if window in self.quotes for i in places), None]:
            if run and at != run[-1] + 1:
                if weight(text.letters[run[0]:run[-1] + QUOTE]) >= QUOTE:
                    found.add((text.line_of_letter(run[0]), "words said in a meeting"))
                run = []
            run.append(at)
        for entry in self.entries:
            if entry.letters in text.letters:
                hits = [m.start() for m in re.finditer(entry.pattern, text.words)]
                if hits and not (entry.ordinary and re.search(entry.pattern, self._published())):
                    found |= {(text.line_of_word(at), entry.kind) for at in hits}
        return sorted(found)

    def _published(self):
        """Every text of origin/main. A short name or a title that is in it is an ordinary word here."""
        if self._main is None:
            self._main = "\n".join(Text(text).words for text in repo.published_texts())
        return self._main
