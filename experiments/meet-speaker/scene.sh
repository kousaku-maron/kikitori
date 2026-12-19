#!/bin/sh
# Makes a scene out of a recording of `record-scene`, with everything the replay needs:
#   ./scene.sh out/raw-turns turns
# It sends the synthetic lines (never a microphone) to Groq through build.noindex/kikitori Dev.app, which holds
# the key, and sets the limits from how the app does today. See Packages/MeetingSpeakers/Scenes/README.md.
# The scene reaches the repository only after scripts/check-names.py found no real name in it.
set -eu
[ $# -eq 2 ] || { echo "usage: scene.sh RECORDING NAME" >&2; exit 1; }
raw="$(cd "$1" && pwd)"
cd "$(dirname "$0")"
root="$(cd ../.. && pwd)"
scene="$root/Packages/MeetingSpeakers/Scenes/$2"
made="$raw/scene"
[ -d "$root/build.noindex/kikitori Dev.app" ] || { echo "run scripts/build-app.sh first" >&2; exit 1; }

"$root/scripts/check-names.py" files "$raw"
rm -rf "$made"
build.noindex/MeetSpeaker.app/Contents/MacOS/MeetSpeaker make-scene "$raw" "$made"
if [ ! -f "$raw/groq.json" ]; then
    open -W -n "$root/build.noindex/kikitori Dev.app" --args --groq-replies "$raw/other.wav" "$raw/groq.json"
    [ -f "$raw/groq.json" ] || { echo "Groq did not answer. Is the API key set in kikitori Dev?" >&2; exit 1; }
fi
cp "$raw/groq.json" "$made/groq.json"
afconvert -f m4af -d aac -b 32000 "$raw/other.wav" "$made/other.m4a"
"$root/scripts/check-names.py" files "$made"
mkdir -p "$scene"
cp "$made"/* "$scene/"
echo "made $scene"
[ -n "${KIKITORI_SCENES_ONLY:-}" ] || "$root/scripts/scene-limits.sh" "$2"
echo "texts that are new to Packages/MeetingSpeakers/Scenes/allowed-texts.txt (add only what names nobody):"
cd "$root"
KIKITORI_SHOW_TEXTS=1 swift test --filter TestDataTests/testTestDataHoldsOnlyAllowedTexts 2>&1 | sed -n 's/.*failed - /  /p'
