#!/usr/bin/env python3
"""Makes recordings with places the model may leave out, and counts what listening again adds.

  sounds.py make <ESC-50 folder> <FLEURS ja_jp folder> <music folder> <out> [--seed 1]
  sounds.py score <out>

Needs numpy, soundfile, and ffmpeg. `say` writes to files, so nothing is heard. README.md says where the
sounds come from.
"""
import csv
import glob
import hashlib
import json
import os
import random
import subprocess
import sys
import unicodedata

RATE = 16000
SHORT = [
    "資料の共有ありがとうございます", "はい、大丈夫です", "ここは一つ減らしてもいいかなと", "で、画面を戻していただいて", "誰か会議室を使ってますか",
    "すみません、聞こえていませんでした", "受付は三人で足りると思います", "展示会の話ですよね", "昨日の夜に直しておきました", "いったん持ち帰ります",
    "議事録は私が書きますね", "名札は明日届くそうです", "昼ご飯を先に食べませんか", "机を二つ動かしてください", "全部で四十個ありました",
    "印刷は木曜日にします", "去年と同じ場所ですか", "雨なら中止にしましょう", "椅子が三つ足りません", "案内の紙は箱に入れました",
    "その色のほうが見やすいです", "電池を替えたら動きました", "駅から歩いて十分です", "看板は入口に置きます", "先週より人が増えました",
]
FILLERS = [
    "えーと、えーと", "えーっと、あのー", "あのー、そのー", "うーん、えーと", "まあ、そのー、えー", "えーとですね", "あー、えーっと、うーん",
    "なんか、あのー、えーと", "んー、まあ、あのー", "えー、えーっと、そのー",
]
VOICES = ["Kyoko"] + [f"{name} (Japanese (Japan))" for name in ("Eddy", "Flo", "Reed", "Sandy", "Shelley", "Grandma", "Grandpa")]


def make(esc, fleurs, music, out, seed):
    import numpy as np
    import soundfile

    rnd = random.Random(seed)
    os.makedirs(out, exist_ok=True)

    def read(path):
        raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-ac", "1", "-ar", str(RATE), "-f", "f32le", "-"], capture_output=True, check=True).stdout
        return np.frombuffer(raw, np.float32)

    def powers(sound):
        return (sound[: len(sound) // 320 * 320].reshape(-1, 320) ** 2).mean(1)

    def at_level(sound, decibels):
        """The louder half of it, compared with the read sentences."""
        loud = np.sort(powers(sound))[-max(1, len(sound) // 640):].mean()
        return sound * 0.07 / np.sqrt(loud + 1e-12) * 10 ** (decibels / 20)

    def trimmed(sound):
        heard = np.where(powers(sound) > powers(sound).max() * 1e-3)[0]
        return sound[heard[0] * 320 : (heard[-1] + 1) * 320]

    def say(text, voice):
        path = os.path.join(out, "say-" + hashlib.sha256(f"{voice}\n{text}".encode()).hexdigest()[:16] + ".wav")
        if not os.path.exists(path):
            subprocess.run(["say", "-v", voice, "-o", path, "--file-format=WAVE", "--data-format=LEI16@16000", text], check=True, timeout=60)
        return trimmed(read(path))

    def loudest(sound, seconds):
        length = int(seconds * RATE)
        if len(sound) <= length:
            return sound
        total = np.concatenate([[0], np.cumsum(sound.astype(np.float64) ** 2)])
        start = int((total[length:] - total[:-length]).argmax())
        return sound[start : start + length]

    with open(os.path.join(fleurs, "test.tsv"), encoding="utf-8") as f:
        sentences = [(os.path.join(fleurs, "test", row[1]), row[2]) for row in (line.split("\t") for line in f)]
    rnd.shuffle(sentences)
    with open(os.path.join(esc, "meta/esc50.csv")) as f:
        noises = [(row["category"], os.path.join(esc, "audio", row["filename"])) for row in csv.DictReader(f)]
    # People in a room make most of the noise of a call.
    people = {"laughing", "breathing", "coughing", "sneezing", "clapping", "drinking_sipping", "keyboard_typing", "mouse_click"}
    noises = [n for n in noises if n[0] in people] + rnd.sample([n for n in noises if n[0] not in people], 160)
    noises += [("music", rnd.choice(sorted(glob.glob(os.path.join(music, "*.mp3"))))) for _ in range(40)]
    rnd.shuffle(noises)
    songs = {path: read(path) for kind, path in noises if kind == "music"}

    def noise(kind, path):
        seconds = rnd.uniform(1.5, 4.5)
        if kind == "music":
            start = rnd.randrange(len(songs[path]) - int(seconds * RATE))
            return at_level(songs[path][start : start + int(seconds * RATE)], rnd.uniform(-12, 0))
        return at_level(loudest(read(path), seconds), rnd.uniform(-12, 0))

    between = {
        "noise": [(kind, "", lambda kind=kind, path=path: noise(kind, path)) for kind, path in noises],
        "quiet": [("quiet", text, lambda t=text, v=voice: at_level(say(t, v), rnd.uniform(-26, -8))) for text in SHORT for voice in rnd.sample(VOICES, 6)],
        "filler": [("filler", text, lambda t=text, v=voice: at_level(say(t, v), rnd.uniform(-14, 0))) for text in FILLERS for voice in VOICES],
    }
    for name, places in between.items():
        rnd.shuffle(places)
        for number, begin in enumerate(range(0, len(places), 40)):
            parts, labels, length = [], [], 0

            def add(sound):
                nonlocal length
                parts.append(sound.astype(np.float32))
                length += len(sound)

            for kind, text, sound in places[begin : begin + 40]:
                path, sentence = sentences.pop()
                sentences.insert(0, (path, sentence))
                add(at_level(trimmed(read(path)), 0))
                start = length
                add(np.zeros(int(rnd.uniform(0.1, 0.7) * RATE)))
                add(sound())
                add(np.zeros(int(rnd.uniform(0.1, 0.7) * RATE)))
                labels.append({"kind": kind, "text": text, "start": start / RATE, "end": length / RATE, "before": sentence, "after": sentences[-1][1]})
            track = np.concatenate(parts)
            track += np.random.default_rng(seed + number).normal(0, 3e-4, len(track)).astype(np.float32)
            soundfile.write(os.path.join(out, f"{name}-{number}.wav"), np.clip(track, -1, 1), RATE)
            with open(os.path.join(out, f"{name}-{number}.labels.json"), "w", encoding="utf-8") as f:
                json.dump(labels, f, ensure_ascii=False)


def letters(text):
    return [c for c in text.lower() if unicodedata.category(c)[0] in "LN"]


def common(a, b):
    row = [0] * (len(b) + 1)
    for x in a:
        following = [0]
        for j, y in enumerate(b, 1):
            following.append(row[j - 1] + 1 if x == y else max(row[j], following[-1]))
        row = following
    return row[-1]


def score(out):
    for name in ("noise", "quiet", "filler"):
        places = missed = right = heard = 0
        others = []
        for path in sorted(glob.glob(os.path.join(out, f"{name}-*.labels.json"))):
            labels = json.load(open(path, encoding="utf-8"))
            result = json.load(open(path.replace(".labels.", ".pieces."), encoding="utf-8"))
            places, heard = places + len(labels), heard + result["heardAgain"]
            left = result["added"][:]
            for label in labels:
                def inside(piece):
                    return label["start"] - 0.3 < (piece["start"] + piece["end"]) / 2 < label["end"] + 0.3
                said = letters(label["text"])
                first = letters("".join(p["text"] for p in result["first"] if inside(p)))
                is_missed = name == "quiet" and common(said, first) < len(said) / 2
                missed += is_missed
                for new in [n for n in left if any(inside(p) for p in n)]:
                    left.remove(new)
                    text = "".join(p["text"] for p in new)
                    found = letters(text)
                    if is_missed and common(said, found) >= 0.6 * max(len(said), len(found)):
                        right += 1
                        continue
                    beside = max(common(found, letters(label["before"])[-len(found) - 12 :]), common(found, letters(label["after"])[: len(found) + 12]))
                    others.append((label["kind"], text, "said beside it" if beside >= 0.75 * len(found) else "wrong"))
            others += [("elsewhere", "".join(p["text"] for p in new), "?") for new in left]
        print(f"{name}: {places} places, {heard} listenings again" + (f", {missed} missed at first, {right} of them right now" if name == "quiet" else ""))
        for kind, text, verdict in others:
            print(f"  {verdict}: {text} ({kind})")


if __name__ == "__main__":
    if len(sys.argv) >= 6 and sys.argv[1] == "make":
        make(*sys.argv[2:6], int(sys.argv[7]) if len(sys.argv) > 7 else 1)
    elif len(sys.argv) == 3 and sys.argv[1] == "score":
        score(sys.argv[2])
    else:
        sys.exit(__doc__)
