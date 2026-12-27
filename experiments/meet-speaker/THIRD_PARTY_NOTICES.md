# Third-party notices

`upstream-map.json`, the generated `Packages/MeetingSpeakers/Sources/MeetModel/UpstreamMarkers.swift`, and the test fixtures in `upstream/fixtures/` hold values copied from the two projects below. The fixtures are unmodified copies of the upstream files at the commit in each `SHA` file, kept so the watch script can be tested offline.

## Vexa

- Source: https://github.com/Vexa-ai/vexa
- Files: `in-call.ts`, `admission.ts`, and `lobby.ts` in `meetings/bot/modules/join/src/googlemeet/selectors/`, and `speakers.ts` and `chat/selectors.ts` in `meetings/bot/modules/gmeet-capture/src/`
- Copied: Google Meet class names, CSS selectors, and button labels (speaking and silence classes, leave, microphone, and people buttons, name and participant selectors, chat selectors and labels)
- License: Apache License 2.0. Copyright 2025-2026 Vexa.ai Inc. and the Vexa contributors. The license text is `upstream/fixtures/vexa/LICENSE` and Vexa's NOTICE file is `upstream/fixtures/vexa/NOTICE`.
- The idea behind `BoundSpeaker.bind` (name a speaker only when exactly one tile is lit) comes from Vexa's `pickBoundName`. No code was copied.

## Anarlog

- Source: https://github.com/fastrepl/anarlog
- File: `tools/meeting-capture/Sources/MeetingAccessibility/MeetingAdapter.swift`
- Copied: macOS accessibility roles, labels, and identifiers for Google Meet in Chromium browsers, Zoom, and Microsoft Teams
- License: MIT. Copyright (c) 2023-present Fastrepl, Inc. The license text is `upstream/fixtures/anarlog/LICENSE`.
- Anarlog's `enterprise/` directory is under a commercial license. Nothing here is read or copied from it.
