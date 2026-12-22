"""Numbers measured on a real meeting: they tell about the meeting, even without its words.

A number belongs to the label nearest before it: a real meeting, or where public or made-up sound
comes from. A label holds for its sentence, the next one, and what stands under it when it is in a
heading, the head of a table, or the paragraph above a list or a table.
"""
import bisect
import re

REAL = re.compile(
    r"(?:本物|実際|本番|オーナー)の(?:日本語の|英語の)?(?:Google |Meet の|Google Meet の)?(?:会議|通話|打ち合わせ|録音|会話)|実(?:会議|通話)"
    # 会議1, but not 会議1つ or 1会議1フォルダ.
    r"|(?<![0-9一-鿿ァ-ヺー])会議 ?[1-9１-９①-⑨](?![0-9０-９.]|\s*(?:つ|件|回|人|本|個|時間|分|秒|[ァ-ヺ一-鿿A-Za-z]))"
    r"|\b(?:real|actual|live|production)(?:[- ]world)? (?:Japanese |English |Google |Meet )*(?:meeting|call|conversation|recording)s?\b", re.I)
SOURCE = re.compile(
    r"合成|作り物|架空|台本|見本|公開(?:の|され|データ)|テスト(?:用|データ)|\bAMI\b|\bVoxC|LibriSpeech|\bcorpus\b|コーパス|synthe|made[- ]?up|\bfake|\bpublic\b|`say`|\bscripted\b", re.I)
UNIT = (r"%|％|パーセント|ポイント|割|倍|ミリ秒|秒|分|時間|文字|字|語|単語|行|件|回|か所|箇所|ヶ所|区間|人|名|話者|個|つ|本|dB|[MGK]i?B\b|ms\b|"
        r"(?:s|x|h)\b|(?:percent|points?|seconds?|minutes?|hours?|words?|characters?|lines?|times?|people|persons?|speakers?|stretches|segments?|meetings?|calls?)\b")
NUMBER = re.compile(
    rf"(?<![\w.#/:-])(?:[0-9０-９][0-9０-９,]*(?:[.．][0-9０-９]+)?|[一二三四五六七八九十百]+)(?:\s*[〜~～–-]\s*[0-9０-９.]+)?\s*(?:{UNIT})"
    r"|(?<![\w.#/:-])[0-9]+\.[0-9]+(?![\w.])", re.I)
# Dates, and words that only look like a count.
NOT_MEASURED = re.compile(r"[0-9]{1,2} ?月 ?[0-9]{1,2} ?日|[0-9]+(?:\.[0-9]+)* ?(?:以降|版)|(?:1|１|一)(?:人|つ|回|件|本|個|行)(?:だけ|ずつ|で|の|が|と|を|に|も|目)|一(?:部|時|番|覧|人|つ|回|度|方|般|緒|致|行|気)|二度|[一二三四五六七八九十百]+(?:つ|人|本|分|名|回)?(?=[一-鿿])")
SENTENCE = re.compile(r"[^。！？!?\n]*(?:[。！？!?]|\n|$)|\n")
HEADING = re.compile(r"^#{1,6} ")
ITEM = re.compile(r"^\s*(?:[-*+]|\d+\.) ")
COMMENT = re.compile(r"^\s*(?://+!?|#+|\*|--|/\*\*?)(?= |$)")


def labels(text):
    """(place, whether it is a real meeting) of each label, where one that says its source next to it is not real."""
    found = [(m.start(), m.end(), False) for m in SOURCE.finditer(text)]
    for real in REAL.finditer(text):
        after = re.match(r"[^、,。；;|]*?(?:[（(][^）)]*)?", text[real.end():])[0]
        inside = re.match(r"[^（(、,。；;|]*[（(][^）)]*", text[real.end():])
        near = after + (inside[0] if inside else "")
        before = re.split(r"[、,。；;|（(]", text[:real.start()])[-1]
        found.append((real.start(), real.end(), not (SOURCE.search(near) or SOURCE.search(before))))
    return sorted(found)


def measured(text):
    dates = [m.span() for m in NOT_MEASURED.finditer(text)]
    return [m for m in NUMBER.finditer(text) if not any(a <= m.start() < b for a, b in dates)]


def in_sentence(text, inherited):
    """(places of numbers of real meetings, the label at the end) of a sentence or a row of a table."""
    marks, hits = labels(text), []
    for number in measured(text):
        before = [mark for mark in marks if mark[1] <= number.start()]
        after = [mark for mark in marks if mark[0] >= number.end()]
        if before:
            real = before[-1][2]
        elif after and not re.search(r"[、,。；;|]", text[number.end():after[0][0]]):
            real = after[0][2]
        else:
            real = inherited
        if real:
            hits.append(number.start())
    return hits, (marks[-1][2] if marks else None)


def places(text):
    """The offsets in `text` of numbers that a real meeting gave."""
    if not REAL.search(text):
        return []
    found, at = [], 0
    heading, above, leads = False, None, False
    lines, rows = text.split("\n"), []
    for line in lines:
        rows.append((at, line))
        at += len(line) + 1
    i = 0
    while i < len(rows):
        at, line = rows[i]
        if not line.strip():
            i += 1
            continue
        if HEADING.match(line) and not line.startswith("#!"):
            hits, label = in_sentence(line, False)
            found += [at + hit for hit in hits]
            # A section that says where its sound is from speaks for its heading.
            end = next((k for k in range(i + 1, len(rows)) if HEADING.match(rows[k][1])), len(rows))
            heading = bool(label) and not any(SOURCE.search(row) for _, row in rows[i + 1:end])
            above, i = None, i + 1
            continue
        if line.lstrip().startswith("|"):
            table = in_sentence(line, False)[1]
            while i < len(rows) and rows[i][1].lstrip().startswith("|"):
                at, line = rows[i]
                hits, label = in_sentence(line, next((v for v in (table, above) if v is not None), heading))
                found += [at + hit for hit in hits]
                i += 1
            continue
        # A paragraph: to the next empty line, item, heading, or table. A comment may go over lines.
        end = i + 1
        while end < len(rows) and rows[end][1].strip() and not (HEADING.match(rows[end][1]) or ITEM.match(rows[end][1]) or rows[end][1].lstrip().startswith("|")):
            if bool(COMMENT.match(rows[end][1])) != bool(COMMENT.match(line)):
                break
            end += 1
        offsets, joined = [], ""
        for start, row in rows[i:end]:
            mark = COMMENT.match(row)
            skip = mark.end() if mark else 0
            offsets.append((len(joined), start + skip))
            joined += row[skip:] + " "
        item = bool(ITEM.match(line))
        last = above if item and leads and above is not None else heading
        label = None
        for sentence in re.finditer(r"(?:[^。！？!?.]|\.(?!\s))+[。！？!?.]*\s*", joined):
            hits, label = in_sentence(sentence[0], last)
            for hit in hits:
                k = bisect.bisect_right([o for o, _ in offsets], sentence.start() + hit) - 1
                found.append(offsets[k][1] + sentence.start() + hit - offsets[k][0])
            # The label goes on to the next sentence only.
            last = heading if label is None else label
        if not item:
            # 「実際の会議で測りました。」 above a list or a table.
            said = [mark[2] for mark in labels(joined)]
            above = said[-1] if said else None
            leads = bool(re.search(r"[:：]\s*$|次の|以下", joined))
        i = end
    return found


def lines(text):
    return sorted({text.count("\n", 0, at) + 1 for at in places(text)})
