#!/bin/sh
# Makes a scene out of a recording of `record-scene`, with everything the replay needs:
#   ./scene.sh out/raw-turns turns
# It sends the synthetic lines (never a microphone) to Groq through build/kikitori.app, which holds
# the key, and sets the limits from how the app does today. See Packages/MeetingSpeakers/Scenes/README.md.
set -eu
[ $# -eq 2 ] || { echo "usage: scene.sh RECORDING NAME" >&2; exit 1; }
raw="$(cd "$1" && pwd)"
cd "$(dirname "$0")"
root="$(cd ../.. && pwd)"
scene="$root/Packages/MeetingSpeakers/Scenes/$2"
[ -d "$root/build/kikitori.app" ] || { echo "run scripts/build-app.sh first" >&2; exit 1; }

build/MeetSpeaker.app/Contents/MacOS/MeetSpeaker make-scene "$raw" "$scene"
if [ ! -f "$raw/groq.json" ]; then
    open -W -n "$root/build/kikitori.app" --args --groq-replies "$raw/other.wav" "$raw/groq.json"
    [ -f "$raw/groq.json" ] || { echo "Groq did not answer. Is kikitori's API key set?" >&2; exit 1; }
fi
cp "$raw/groq.json" "$scene/groq.json"
afconvert -f m4af -d aac -b 32000 "$raw/other.wav" "$scene/other.m4a"
echo "made $scene"
[ -n "${KIKITORI_SCENES_ONLY:-}" ] || "$root/scripts/scene-limits.sh" "$2"
echo "read $raw/texts.txt before you commit: it holds every text of the pages"
