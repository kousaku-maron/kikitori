"""Recordings, pictures, archives, and the files of a meeting folder: by name and by content."""
import hashlib
import json
import os
import re

from leaks import repo

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# `SHA-256  path` lines. The second one is of the test data, and TestDataTests reads it too.
LISTS = (os.path.join(HERE, "allowed-files.txt"), os.path.join(HERE, "..", "Packages/MeetingSpeakers/Scenes/allowed-texts.txt"))

SUFFIXES = {
    "a recording": "caf wav m4a m4b aif aiff aifc flac mp3 ogg oga opus aac amr wma",
    "a video": "mp4 m4v mov avi mkv webm mpg mpeg wmv 3gp",
    "a picture": "png jpg jpeg gif heic heif webp tif tiff bmp ico icns svg psd avif jxl",
    "an archive": "zip gz tgz bz2 xz zst 7z rar tar dmg pkg jar xip aar lz4",
    "a document": "pdf doc docx xls xlsx ppt pptx key pages numbers rtf eml mbox",
    "a database": "sqlite sqlite3 db",
}
KIND_OF = {"." + suffix: kind for kind, suffixes in SUFFIXES.items() for suffix in suffixes.split()}
# (where, the bytes there, what it is)
HEADS = [
    (0, b"caff", "a recording"), (0, b"fLaC", "a recording"), (0, b"OggS", "a recording"), (0, b"ID3", "a recording"), (8, b"WAVE", "a recording"),
    (8, b"AIFF", "a recording"), (8, b"AIFC", "a recording"), (0, b"#!AMR", "a recording"), (4, b"ftyp", "a recording or a video"),
    (0, b"\x1aE\xdf\xa3", "a video"), (8, b"AVI ", "a video"), (0, b"\x89PNG", "a picture"), (0, b"\xff\xd8\xff", "a picture"), (0, b"GIF8", "a picture"),
    (8, b"WEBP", "a picture"), (0, b"icns", "a picture"), (0, b"II*\0", "a picture"), (0, b"MM\0*", "a picture"), (0, b"PK\x03\x04", "an archive"),
    (0, b"\x1f\x8b", "an archive"), (0, b"BZh", "an archive"), (0, b"\xfd7zXZ", "an archive"), (0, b"7z\xbc\xaf", "an archive"), (0, b"(\xb5/\xfd", "an archive"),
    (0, b"Rar!", "an archive"), (257, b"ustar", "an archive"), (0, b"%PDF", "a document"), (0, b"{\\rtf", "a document"), (0, b"SQLite format 3", "a database"),
]
# docs/meeting-folder.md
MEETING_FILES = {"meeting.json", "transcript.json", "transcript.md", "speakers.jsonl", "mic-state.jsonl", "participants.json", "folders.json", "final-passes.json", "folders.json.broken"}
MEETING_FOLDER = re.compile(r"\d{8}-\d{6}(-\d+)?(\.\w+)?")
EMBEDDED = re.compile(rb"data:(?:audio|video|image)/[\w.+-]+;base64,[A-Za-z0-9+/=]{64}")
# A paragraph of transcript.md begins with who spoke, and when.
WRITTEN_OUT = re.compile(r"^\*\*[^*\n]+\*\* +\[?\(?\d{1,2}:\d{2}", re.M)


def allowed():
    found = set()
    for path in LISTS:
        with open(path, encoding="utf-8") as f:
            found |= {tuple(m) for m in re.findall(r"^([0-9a-f]{64})  (.+)$", f.read(), re.M)}
    return found


def json_kind(value):
    """What a JSON value of a meeting folder is, whatever its file is called."""
    if isinstance(value, dict):
        lines = value.get("segments")
        if isinstance(lines, list) and any(isinstance(line, dict) and "text" in line for line in lines):
            return "a transcript"
        if {"startedAt", "state"} <= value.keys():
            return "the state of a meeting"
        if {"folders", "meetings"} <= value.keys():
            return "the folders of meetings"
        if {"start", "end", "source"} <= value.keys():
            return "who spoke in a meeting"
        if set(value) == {"start", "state"}:
            return "the microphone of a meeting"
    if isinstance(value, list) and value and all(isinstance(line, dict) and "text" in line and ("start" in line or "speaker" in line) for line in value):
        return "a transcript"
    return None


def kind(path, data):
    """What `path` is when it needs a line in allowed-files.txt, or None."""
    folders = [part.lower() for part in path.split("/")]
    name = folders[-1]
    for part in name.split(".")[1:]:
        if "." + part in KIND_OF:
            return KIND_OF["." + part]
    for at, head, what in HEADS:
        if data[at:at + len(head)] == head:
            return what
    if repo.is_binary(data):
        return "a binary file"
    if name in MEETING_FILES or any(MEETING_FOLDER.fullmatch(part) for part in folders):
        return "a file of a meeting folder"
    if EMBEDDED.search(data):
        return "a recording or a picture inside a text"
    text = data.decode("utf-8").lstrip("\ufeff \t\r\n")
    if text[:1] in ("{", "["):
        try:
            return json_kind(json.loads(text))
        except ValueError:
            # One value on each line, and the last one may be cut off.
            try:
                return json_kind(json.loads(text.split("\n", 1)[0]))
            except ValueError:
                return None
    if len(WRITTEN_OUT.findall(text)) >= 3:
        return "a transcript"
    return None


class Files:
    def __init__(self):
        self.allowed = allowed()

    def problem(self, path, data):
        what = kind(path, data)
        if what and (hashlib.sha256(data).hexdigest(), path) not in self.allowed:
            return f"{what} that scripts/allowed-files.txt does not list"
        return None
