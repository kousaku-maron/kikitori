#!/bin/sh
# Writes how well the app does today into the limits of a replayed call, or of all of them:
#   scripts/scene-limits.sh NAME | all
# The tests then fail when a change makes it worse. Read the diff of scene.json before you commit:
# a lower limit means that the app got worse. See Packages/MeetingSpeakers/Scenes/README.md.
set -eu
cd "$(dirname "$0")/.."
export KIKITORI_SCENE_LIMITS="${1:?usage: scene-limits.sh NAME | all}"
export KIKITORI_SCENE_LINES=1
swift test --package-path Packages/MeetingSpeakers --filter SceneTests/testScenesAreNamedFromThePage 2>&1 | grep -E "^scene|error:" || true
swift test --filter SceneReplayTests 2>&1 | grep -E "^scene|^  |error:" || true
