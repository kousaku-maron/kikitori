#!/usr/bin/env python3
"""Gives every file of git a time that comes from its contents, so that a build restored in CI
(.github/workflows/mac-tests.yml) compiles again what changed since, and nothing else. A checkout
gives every file the time of now, and SwiftPM would build everything again."""

import os
import subprocess

for line in subprocess.run(["git", "ls-files", "-sz"], check=True, stdout=subprocess.PIPE, text=True).stdout.split("\0"):
    if line:
        about, path = line.split("\t", 1)
        # Nanoseconds, from 2017 to 2025.
        time = 1_500_000_000_000_000_000 + int(about.split()[1][:15], 16) % 250_000_000_000_000_000
        os.utime(path, ns=(time, time), follow_symlinks=False)
