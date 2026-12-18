#!/usr/bin/env python3
"""confusion.py <truth.rttm> <voices.rttm>: how well separated voices fit who really spoke.

Counts 10 ms frames, overlaps included and without a tolerance around changes. Each voice stands
for at most one person, matched so that they agree for as long as possible. "confusion" is speech
given to the wrong voice, the part that can lead to a wrong name.
"""
import itertools
import sys


def read(path):
    rows = [line.split() for line in open(path) if line.startswith("SPEAKER")]
    return [(float(row[3]), float(row[3]) + float(row[4]), row[7]) for row in rows]


def frames(turns, count):
    result = [set() for _ in range(count)]
    for start, end, who in turns:
        for i in range(int(start * 100), int(end * 100)):
            result[i].add(who)
    return result


truth, voices = read(sys.argv[1]), read(sys.argv[2])
count = int(max(end for _, end, _ in truth + voices) * 100) + 1
spoken, heard = frames(truth, count), frames(voices, count)
people, ids = sorted({t[2] for t in truth}), sorted({v[2] for v in voices})

shared = {}
for a, b in zip(spoken, heard):
    for pair in itertools.product(a, b):
        shared[pair] = shared.get(pair, 0) + 1
largest = sorted(ids, key=lambda v: -sum(shared.get((p, v), 0) for p in people))[:7]
candidates = largest + [None] * len(people)
best = max(set(itertools.permutations(candidates[:8], len(people))),
           key=lambda order: sum(shared.get(pair, 0) for pair in zip(people, order)))
person = dict(zip(best, people))

miss = extra = confusion = 0
for a, b in zip(spoken, heard):
    miss += max(0, len(a) - len(b))
    extra += max(0, len(b) - len(a))
    confusion += min(len(a), len(b)) - len(a & {person.get(v) for v in b})
total = sum(map(len, spoken)) / 100
print(f"people {len(people)}  voices {len(ids)}  missed {miss / total:.1f}%  extra {extra / total:.1f}%  confusion {confusion / total:.1f}%")
