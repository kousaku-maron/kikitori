# kikitori Agent Rules

This repository is `kikitori`, a SwiftUI meeting transcription app for Apple silicon Macs with macOS 15 or later. It transcribes on the Mac, with Haas-ja-v1.5. It records two tracks, the microphone as "me" and the other apps' audio from a Core Audio process tap as "them". It builds with SwiftPM, not an Xcode project. `README.md` describes how to build, run, and test the app. `docs/meeting-folder.md` is the contract for the files that a recording writes. `Packages/MeetingSpeakers` is a local package with the logic that names speakers, tested on Linux too. `Packages/MeetingSpeakers/Scenes/` holds recorded calls that the tests play back through the app; a change to how speakers are named must keep them passing. `experiments/` holds standalone measurement packages that the app does not depend on. Develop with standard `pstack` workflows.

## Commands

| Step | Command |
|------|---------|
| Build and sign the development app | `./scripts/build-app.sh` (first run needs `brew install meson ninja`) |
| Unit tests | `swift test` |
| Tests of the leak checks | `python3 scripts/test-check-leaks.py && python3 scripts/test-check-names.py` |
| Speaker logic tests | `swift test --package-path Packages/MeetingSpeakers` |
| Make the files of a release | `./scripts/release.sh <version>` (publishes nothing; a `v*` tag does, see `docs/release.md`) |
| Run the app | `open "build.noindex/kikitori Dev.app"` (never the bare binary, or the permissions attach to the terminal) |

Before you call a change done, run `./scripts/build-app.sh`, `swift test`, and, when `Packages/` changed, its tests too. All must pass. The app also has command line test modes (`--record-seconds`, `--replay`, `--fake-transcriber`, `--export`, `--retranscribe`), described in `README.md`. Prefer `--replay` and `--fake-transcriber`, which need no microphone, speaker, or network.

The development app is `kikitori Dev` (`app.kikitori.dev`): its meetings are in `~/Library/Application Support/kikitori-dev/`, and it needs its own permissions and its own copy of the model (`README.md`, 開発版と本番のアプリ). Never give a development build the identifier `app.kikitori`, and never test with the installed `kikitori`: its meetings are the owner's real ones. Take every path, keychain, and identifier name from `Sources/Kikitori/AppEdition.swift`.

Make every development `.app` inside a folder whose name ends in `.noindex`, such as `build.noindex/`, so that Spotlight shows only the installed app.

CI runs the same build and tests on macOS (`.github/workflows/check.yml`), a gitleaks scan of the whole history with `.gitleaks.toml`, a scan of the whole history for the names of the `PII_DENYLIST` secret and for files that `scripts/allowed-files.txt` does not list, and a zizmor audit of the workflows (`.github/workflows/security.yml`). Pin every action to a full commit SHA with its version in a comment, and give each job only the permissions it needs. Keep job names stable, because the branch ruleset will require them.

## Non-Negotiables

1. **The repository is public. Never commit personal or secret data.** This covers recordings (`*.caf`, `*.m4a`, `*.wav`, and other audio), meeting folders, exported zips, transcription results (`transcript.json`, `transcript.md`), home paths (`/Users/<name>/`), API keys, and code signing certificate names, team IDs, or SHA-1 hashes. The same holds for PR titles, descriptions, and comments. The replayed calls in `Packages/MeetingSpeakers/Scenes/` are the one exception: only synthetic speech and letters for names, made by `experiments/meet-speaker/scene.sh`. `.gitignore` covers the file types. Every text in scenes and fixtures must be in `Packages/MeetingSpeakers/Scenes/allowed-texts.txt` (`TestDataTests`); add one only when it names nobody, with the reason in a comment. The hooks in `.githooks` and `.claude/settings.json` run `scripts/check-leaks.py`, which stops quotes, titles, and names of the meetings on this Mac, files of the wrong kind, and numbers measured on real meetings (`docs/leak-checks.md`). When it stops you, look at the place it names and rewrite the commit or the post. Never go around it (`--no-verify`, `git add -f`, `core.hooksPath`), and never print or copy the list of names outside the repository. It cannot see a summary or a translation of a meeting, so check `git diff --cached` for those before you commit. Publish numbers only from synthetic speech or public recordings, and say which.
2. **Keep secrets out of logs and chat.** The R2 keys live in the keychain, and the owner types them into the settings screen. Never ask for them in chat, print them, or log them. Pick the signing identity at build time, never hard-code it.
3. **Do not play sound or record on the owner's Mac without the owner's consent.** Get it before any test that uses the speaker or microphone. Never send a recording to a service.
4. **`AGENTS.md` is the single source of truth, and `CLAUDE.md` is exactly `@AGENTS.md`.**
5. **Leave `pstack-models.md` to `pstack-claude`'s `/setup-pstack`.** The one sheet this repository ships is `./.claude/pstack-models.md` (`session hook: on`).
6. **Write PR titles, descriptions, and comments in Japanese.** Use no `feat(scope):`-style title prefix. Keep headings such as `## Why`, and commit messages, in English.
7. **A change to the meeting folder format updates `docs/meeting-folder.md` in the same PR.**
