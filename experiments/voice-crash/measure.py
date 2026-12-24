#!/usr/bin/env python3
"""Counts how often VoiceCrash dies (README.md).

    measure.py <binary> <models> <track> <minutes> <processes> <busy> <variant>...

Gives each variant its minutes in turns, with that many processes at once and `busy` others that only
compute. A process that dies is started again. Prints the passes that ended, the crashes, and where they were.
"""
import collections, importlib.util, re, statistics, subprocess, sys, threading, time
from pathlib import Path

binary, models, track = sys.argv[1:4]
minutes, processes, busy = float(sys.argv[4]), int(sys.argv[5]), int(sys.argv[6])
variants, TURNS, PASSES = sys.argv[7:], 3, 40
spec = importlib.util.spec_from_file_location("r", Path(__file__).resolve().parents[2] / "scripts/run-tests.py")
r = importlib.util.module_from_spec(spec)
spec.loader.exec_module(r)
found = {v: {"runs": 0, "crashes": 0, "started": 0, "places": collections.Counter(), "took": [], "answers": collections.Counter(), "errors": collections.Counter()} for v in variants}


def keep(variant, until, lock):
    mine = found[variant]
    while time.monotonic() < until:
        process = subprocess.Popen([binary, variant, models, track, str(PASSES)], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        stop = threading.Timer(max(0, until - time.monotonic()), process.terminate)
        stop.start()
        lines = process.communicate()[0].split("\n")
        stop.cancel()
        runs = [line.split() for line in lines if line.startswith("run ")]
        place = r.crash(process.pid) if process.returncode < 0 and process.returncode != -15 else ""
        with lock:
            mine["started"] += 1
            mine["runs"] += len(runs)
            mine["took"] += [float(run[1]) for run in runs]
            mine["answers"].update(" ".join(run[2:]) for run in runs)
            if process.returncode < 0 and process.returncode != -15:
                mine["crashes"] += 1
                places = re.findall(r"^  \S+  ([^(]*)", place, re.M)
                mine["places"][f"signal {-process.returncode} in {places[0] if places else '?'}"] += 1
                if mine["crashes"] == 1:
                    print(f"--- first crash of {variant}, after {len(runs)} passes\n{place}", flush=True)
            elif process.returncode > 0:
                mine["errors"][lines[-2][:200] if len(lines) > 1 else str(process.returncode)] += 1
                time.sleep(1)


others = [subprocess.Popen(["yes"], stdout=subprocess.DEVNULL) for _ in range(busy)]
try:
    for turn in range(TURNS):
        for variant in variants:
            until, lock = time.monotonic() + minutes * 60 / TURNS, threading.Lock()
            threads = [threading.Thread(target=keep, args=(variant, until, lock)) for _ in range(processes)]
            [t.start() for t in threads]
            [t.join() for t in threads]
            mine = found[variant]
            print(f"turn {turn + 1} {variant}: {mine['crashes']} crashes, {mine['runs']} passes, {mine['started']} processes", flush=True)
finally:
    [other.kill() for other in others]
print("\nvariant | crashes | passes | median s | answers | places")
for variant, mine in found.items():
    print(f"{variant} | {mine['crashes']} | {mine['runs']} | {statistics.median(mine['took'] or [0]):.2f} | {mine['answers'].most_common(3)} ({len(mine['answers'])}) | {dict(mine['places'])} {dict(mine['errors']) or ''}")
