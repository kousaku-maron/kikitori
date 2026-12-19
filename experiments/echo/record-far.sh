#!/bin/sh
# Records one echo-only session: kikitori records while far-end speech plays through the
# speakers at the given output volume. Stay silent; nothing else should play audio.
#   ./record-far.sh <volume 0-100> [stimuli dir]
# Far-end timeline: 4-38 s far1, 38-46 s gap (near-end is mixed in here), 46-98 s far2/far3/far2.
set -eu
VOLUME="$1"
STIM="${2:-stimuli}"
APP="$(cd "$(dirname "$0")/../.." && pwd)/build.noindex/kikitori Dev.app"
before="$(osascript -e 'output volume of (get volume settings)')"
osascript -e "set volume output volume $VOLUME"
open "$APP" --args --record-seconds 105
sleep 4
afplay "$STIM/far1.aiff"; sleep 8
afplay "$STIM/far2.aiff"; sleep 3
afplay "$STIM/far3.aiff"; sleep 2
afplay "$STIM/far2.aiff"
while pgrep -qx kikitori-dev; do sleep 1; done
osascript -e "set volume output volume $before"
ls -td "$HOME/Library/Application Support/kikitori-dev/meetings"/* | head -n 1
