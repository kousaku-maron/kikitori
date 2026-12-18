#!/usr/bin/env python3
"""make-conversations.py <folder>: writes made-up Japanese conversations between `say` voices.

Each <name>.wav (16 kHz mono) gets a <name>.rttm that says who speaks when. `say -o` only writes
files, so nothing is played. "alike" uses voices built by the same synthesizer, the hardest case.
"""
import array
import random
import subprocess
import sys
import wave
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

RATE = 16_000
LINES = [
    "本日はお時間をいただきありがとうございます。まず先週の進捗について共有させてください。",
    "新しい機能のリリースは、予定どおり来週の水曜日に行う見込みです。",
    "テストの結果、大きな問題は見つかっていませんが、いくつか細かい不具合が残っています。それらは今週中に直す予定です。",
    "次に、来月の計画についてご相談したいことがあります。予算の配分と、採用の進め方について、ご意見をいただけますか。",
    "はい、その点については私も同じ意見です。",
    "ただ、スケジュールが少しきついので、優先順位を決めてから進めたほうがいいと思います。",
    "まずは顧客からの要望が多い機能を先にやりましょう。",
    "補足させてください。先月のデータを見ると、利用者の半分以上が週に三回以上アプリを開いています。",
    "この傾向が続けば、来年の目標は十分に達成できる見込みです。",
    "なるほど、わかりました。",
    "そうですね。",
    "リリースの日程は問題ありません。予算については、まず開発の人員を優先したいと考えています。",
    "採用は来月から始めて、三か月で二人を目標にしましょう。",
    "資料は今日の夕方までに共有しますので、確認をお願いします。",
]
# name: (voices, seconds, seed)
CONVERSATIONS = {
    "two": (["Kyoko", "Rocko"], 300, 1),
    "three": (["Kyoko", "Rocko", "Flo"], 300, 2),
    "four": (["Kyoko", "Rocko", "Sandy", "Grandpa"], 300, 3),
    "alike": (["Reed", "Eddy", "Flo", "Shelley"], 300, 4),
    "hour": (["Kyoko", "Rocko", "Flo", "Grandpa"], 3600, 6),
}


def clip(folder: Path, voice: str, line: int) -> array.array:
    """One line, without the silence around it, at the same peak level for every voice."""
    file = folder / f"{voice}-{line}.wav"
    if not file.exists():
        part = file.with_suffix(".part")
        command = ["say", "-v", f"{voice} (Japanese (Japan))", "-o", str(part),
                   "--file-format=WAVE", f"--data-format=LEI16@{RATE}", LINES[line]]
        for attempt in range(3):  # `say` sometimes hangs when several run at once
            try:
                subprocess.run(command, check=True, timeout=30)
                break
            except subprocess.TimeoutExpired:
                if attempt == 2:
                    raise
        part.rename(file)
    with wave.open(str(file)) as audio:
        samples = array.array("h", audio.readframes(audio.getnframes()))
    loud = [i for i, sample in enumerate(samples) if abs(sample) > 150]
    samples = samples[loud[0]:loud[-1]]
    peak = max(map(abs, samples))
    return array.array("h", [sample * 9000 // peak for sample in samples])


def converse(folder: Path, name: str, clips: dict, voices: list, seconds: int, seed: int) -> None:
    """Turns of one to three lines with pauses between them. One change in ten is an interruption."""
    pick = random.Random(seed)
    track = array.array("h", bytes(2 * (seconds + 60) * RATE))
    turns, now, voice = [], 1.0, None
    while now < seconds:
        voice = pick.choice([other for other in voices if other != voice])
        for _ in range(pick.choice([1, 1, 2, 3])):
            samples, start = clips[voice, pick.randrange(len(LINES))], int(now * RATE)
            for i, sample in enumerate(samples):
                track[start + i] += sample
            turns.append((start / RATE, len(samples) / RATE, voice))
            now = (start + len(samples)) / RATE + pick.uniform(0.2, 0.5)
        now += -pick.uniform(0.5, 1.2) if pick.random() < 0.1 else pick.uniform(0, 0.7)
    with wave.open(str(folder / f"{name}.wav"), "wb") as audio:
        audio.setparams((1, 2, RATE, 0, "NONE", ""))
        audio.writeframes(track[:int((now + 1) * RATE)].tobytes())
    (folder / f"{name}.rttm").write_text("".join(
        f"SPEAKER {name} 1 {start:.3f} {length:.3f} <NA> <NA> {who} <NA> <NA>\n" for start, length, who in turns))


def main() -> None:
    folder = Path(sys.argv[1])
    (folder / "clips").mkdir(parents=True, exist_ok=True)
    keys = [(voice, line) for voice in sorted({v for c in CONVERSATIONS.values() for v in c[0]}) for line in range(len(LINES))]
    with ThreadPoolExecutor(4) as pool:
        clips = dict(zip(keys, pool.map(lambda key: clip(folder / "clips", *key), keys)))
    for name, (voices, seconds, seed) in CONVERSATIONS.items():
        converse(folder, name, clips, voices, seconds, seed)


main()
